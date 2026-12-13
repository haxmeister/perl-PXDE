package PXDE::Experiment::Providers;
use v5.36;
use JSON::PP;
use POSIX qw(SIGINT SIGTERM SIGKILL);
use Scalar::Util qw(weaken);
use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC);

sub now () { clock_gettime(CLOCK_MONOTONIC) }

sub new ($class, %opt) {
    die "A loop is required\n" unless $opt{loop};
    return bless {
        loop => $opt{loop}, entries => {},
        json => JSON::PP->new->utf8->canonical->max_depth(16)->max_size(65536),
        stopped => 0,
    }, $class;
}

# Only trusted application configuration may call add(), never RML.
sub add ($self, %opt) {
    die "Provider manager is stopped\n" if $self->{stopped};
    my ($name, $command, $interval, $timeout) =
        @opt{qw(name command interval timeout)};
    my $mode = $opt{mode} // 'scheduled';
    die "Invalid provider mode\n" unless !ref($mode)
        && $mode =~ /\A(?:scheduled|persistent)\z/;
    my $actions = $opt{actions} // [];
    die "Actions must be an array of names\n" unless ref($actions) eq 'ARRAY' && @$actions <= 32;
    die "Actions require persistent mode\n" if @$actions && $mode ne 'persistent';
    my %actions;
    for my $action (@$actions) {
        die "Invalid or duplicate action name\n" unless defined $action && !ref($action)
            && $action =~ /\A[a-z][a-z0-9_]{0,63}\z/ && !$actions{$action}++;
    }
    my $restart_delay = $opt{restart_delay};
    if ($mode eq 'persistent') {
        die "Persistent providers use restart_delay, not interval\n"
            if defined $interval;
        $restart_delay //= 5;
    } else {
        die "restart_delay is only for persistent providers\n" if defined $restart_delay;
        $interval //= 300;
        $timeout //= 15;
    }
    die "Invalid provider name\n" unless defined $name && !ref($name)
        && $name =~ /\A[a-z][a-z0-9_]*\z/ && !exists $self->{entries}{$name};
    die "Too many providers\n" if keys(%{$self->{entries}}) >= 16;
    die "Command must be an argument array\n" unless ref($command) eq 'ARRAY'
        && @$command && !grep { !defined($_) || ref($_) || /\0/ } @$command;
    die "Empty executable\n" unless length $command->[0];
    for my $value (grep { defined } ($interval, $timeout, $restart_delay)) {
        die "Invalid provider time\n" unless !ref($value)
            && $value =~ /\A\d+(?:\.\d+)?\z/ && $value >= 0.1 && $value <= 86400;
    }
    die "Restart delay must be at least one second\n"
        if defined $restart_delay && $restart_delay < 1;
    $self->{entries}{$name} = {
        command => [@$command], mode => $mode, actions => \%actions,
        interval => $interval, timeout => $timeout, restart_delay => $restart_delay,
        due => now(), state => 'waiting', revision => 0,
    };
    return;
}

sub _kill ($self, $entry, $reason) {
    return if defined $entry->{failure};
    $entry->{failure} = $reason;
    $entry->{state} = 'stopping';
    if (my $child = $entry->{child}) {
        eval { $child->signal(SIGKILL); 1 } or warn "Provider signal failed: $@";
    }
}

sub _finish ($self, $entry, $error) {
    delete @$entry{qw(child output deadline failure rate_start rate_count action_start action_count input_failed)};
    $entry->{state} = defined $error ? 'error' : 'ready';
    $entry->{error} = $error;
    $entry->{due} = now() + ($entry->{restart_delay} // $entry->{interval});
}

# A complete object replaces the previous snapshot; no partial patches.
sub _publish ($self, $entry, $bytes) {
    my $encoded;
    my $valid = eval {
        my $value = $self->{json}->decode($bytes);
        die "Expected a JSON object\n" unless ref($value) eq 'HASH';
        $encoded = $self->{json}->encode($value);
        die "Encoded object exceeds limit\n" if length($encoded) > 65536;
        1;
    };
    return 'invalid JSON object' unless $valid;
    if (!defined($entry->{data}) || $entry->{data} ne $encoded) {
        $entry->{data} = $encoded;
        ++$entry->{revision};
    }
    return undef;
}

# stdout is a byte stream, so preserve an unfinished line across reads.
# Limit both frame size and parse rate, including unchanged frames.
sub _stream_bytes ($self, $entry, $bytes) {
    $entry->{output} .= $bytes;
    while ((my $end = index($entry->{output}, "\n")) >= 0) {
        if ($end > 65536) {
            $self->_kill($entry, 'output limit');
            return;
        }
        my $time = now();
        if ($time - $entry->{rate_start} >= 1) {
            $entry->{rate_start} = $time;
            $entry->{rate_count} = 0;
        }
        if (++$entry->{rate_count} > 100) {
            $self->_kill($entry, 'update rate limit');
            return;
        }
        my $line = substr($entry->{output}, 0, $end + 1, '');
        chop $line;
        my $error = $self->_publish($entry, $line);
        if (defined $error) {
            $self->_kill($entry, $error);
            return;
        }
        $entry->{error} = undef;
        $entry->{deadline} = $time + $entry->{timeout} if defined $entry->{timeout};
    }
    $self->_kill($entry, 'output limit') if length($entry->{output}) > 65536;
}

sub _start ($self, $entry) {
    require Linux::Event::Kernel::Process;
    $entry->{output} = '';
    $entry->{state} = 'running';
    $entry->{deadline} = now() + $entry->{timeout} if defined $entry->{timeout};
    $entry->{rate_start} = now();
    $entry->{rate_count} = 0;
    my $weak = $self;
    weaken($weak);
    my $ok = eval {
        $entry->{child} = Linux::Event::Kernel::Process->spawn(
            loop => $self->{loop}, command => $entry->{command},
            stdin => keys(%{$entry->{actions}}) ? 'pipe' : 'null',
            stdout => 'pipe', stderr => 'null',
            on_error => sub ($child, $error) {
                # A closed input pipe must not abort the UI loop.
                $entry->{input_failed} = 1;
                warn "Provider I/O error: $error\n";
            },
            unblock_signals => [SIGINT, SIGTERM],
            on_stdout => sub ($child, $bytes) {
                return unless $weak && !defined $entry->{failure};
                if ($entry->{mode} eq 'persistent') {
                    $weak->_stream_bytes($entry, $bytes);
                    return;
                }
                if (length($entry->{output}) + length($bytes) > 65536) {
                    $weak->_kill($entry, 'output limit');
                    return;
                }
                $entry->{output} .= $bytes;
            },
            on_exit => sub ($child) {
                return unless $weak;
                my $error = $entry->{failure};
                if (!defined $error && ($child->exit_code // -1) != 0) {
                    $error = 'unsuccessful exit';
                }
                unless (defined $error) {
                    if ($entry->{mode} eq 'persistent') {
                        $error = length($entry->{output})
                            ? 'incomplete JSON line' : 'persistent provider exited';
                    } else {
                        $error = $weak->_publish($entry, $entry->{output});
                    }
                }
                $weak->_finish($entry, $error);
            },
        );
        1;
    };
    $self->_finish($entry, 'spawn failed') unless $ok;
}

# Call outside native UI callbacks, before each bounded loop wait.
# A provider runs again only after the previous child has exited.
sub tick ($self) {
    my $time = now();
    for my $name (sort keys %{$self->{entries}}) {
        my $entry = $self->{entries}{$name};
        if ($entry->{child}) {
            $self->_kill($entry, 'timeout') if defined $entry->{deadline} && $time >= $entry->{deadline};
        } elsif (!$self->{stopped} && $time >= $entry->{due}) {
            $self->_start($entry);
        }
    }
}

# Only the trusted configuration defines action names. Never queue
# actions across child restarts. A true return means accepted, not completed.
sub action_targets ($self) {
    return [map {
        my $name = $_;
        map { [$name, $_] } sort keys %{$self->{entries}{$name}{actions}}
    } sort keys %{$self->{entries}}];
}

sub send_action ($self, $name, $action) {
    return 0 if $self->{stopped};
    my $entry = $self->{entries}{$name} or return 0;
    return 0 unless $entry->{actions}{$action}
        && $entry->{state} eq 'running' && $entry->{child}
        && !$entry->{input_failed};
    my $time = now();
    if (!defined($entry->{action_start}) || $time - $entry->{action_start} >= 1) {
        $entry->{action_start} = $time;
        $entry->{action_count} = 0;
    }
    return 0 if $entry->{action_count} >= 20;
    my $line = $self->{json}->encode({ action => $action }) . "\n";
    my $child = $entry->{child};
    return 0 if $child->pending_stdin_bytes + length($line) > 4096;
    ++$entry->{action_count};
    my $accepted = eval { $child->write_stdin($line) };
    return defined($accepted) ? 1 : 0;
}

sub revision ($self, $name) {
    my $entry = $self->{entries}{$name} or die "Unknown provider\n";
    return $entry->{revision};
}

sub snapshot ($self, $name) {
    my $entry = $self->{entries}{$name} or die "Unknown provider\n";
    # Return a new copy, not a reference into internal storage.
    return {
        state => $entry->{state}, error => $entry->{error},
        revision => $entry->{revision},
        data => defined($entry->{data}) ? $self->{json}->decode($entry->{data}) : undef,
    };
}

sub stop ($self) {
    $self->{stopped} = 1;
    for my $entry (values %{$self->{entries}}) {
        $self->_kill($entry, 'stopped') if $entry->{child};
    }
}

sub busy ($self) {
    return scalar grep { $_->{child} } values %{$self->{entries}};
}
1;
