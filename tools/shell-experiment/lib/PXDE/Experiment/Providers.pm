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
    $interval //= 300;
    $timeout //= 15;
    die "Invalid provider name\n" unless defined $name && !ref($name)
        && $name =~ /\A[a-z][a-z0-9_]*\z/ && !exists $self->{entries}{$name};
    die "Too many providers\n" if keys(%{$self->{entries}}) >= 16;
    die "Command must be an argument array\n" unless ref($command) eq 'ARRAY'
        && @$command && !grep { !defined($_) || ref($_) || /\0/ } @$command;
    die "Empty executable\n" unless length $command->[0];
    for my $value ($interval, $timeout) {
        die "Invalid provider time\n" unless !ref($value)
            && $value =~ /\A\d+(?:\.\d+)?\z/ && $value >= 0.1 && $value <= 86400;
    }
    $self->{entries}{$name} = {
        command => [@$command], interval => 0+$interval, timeout => 0+$timeout,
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
    delete @$entry{qw(child output deadline failure)};
    $entry->{state} = defined $error ? 'error' : 'ready';
    $entry->{error} = $error;
    $entry->{due} = now() + $entry->{interval};
}

sub _start ($self, $entry) {
    require Linux::Event::Kernel::Process;
    $entry->{output} = '';
    $entry->{state} = 'running';
    $entry->{deadline} = now() + $entry->{timeout};
    my $weak = $self;
    weaken($weak);
    my $ok = eval {
        $entry->{child} = Linux::Event::Kernel::Process->spawn(
            loop => $self->{loop}, command => $entry->{command},
            stdin => 'null', stdout => 'pipe', stderr => 'null',
            unblock_signals => [SIGINT, SIGTERM],
            on_stdout => sub ($child, $bytes) {
                return unless $weak && !defined $entry->{failure};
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
                    my ($value, $encoded);
                    my $valid = eval {
                        $value = $weak->{json}->decode($entry->{output});
                        die "Expected a JSON object\n" unless ref($value) eq 'HASH';
                        $encoded = $weak->{json}->encode($value);
                        1;
                    };
                    if (!$valid) {
                        $error = 'invalid JSON object';
                    } elsif (!defined($entry->{data}) || $entry->{data} ne $encoded) {
                        $entry->{data} = $encoded;
                        ++$entry->{revision};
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
            $self->_kill($entry, 'timeout') if $time >= $entry->{deadline};
        } elsif (!$self->{stopped} && $time >= $entry->{due}) {
            $self->_start($entry);
        }
    }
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
