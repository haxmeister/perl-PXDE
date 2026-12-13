#!/usr/bin/env perl
use v5.36;
use FindBin qw($Bin);
use lib "$Bin/lib";
use PXDE::Experiment::Theme;
use PXDE::Experiment::Layout;
use PXDE::Experiment::Widgets;
use PXDE::Experiment::System;
use PXDE::Experiment::Providers;
use File::Spec;
use Getopt::Long qw(GetOptions);
use JSON::PP qw(decode_json);
use POSIX qw(SIGINT SIGTERM);
use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC);

my ($theme, $check, $desktop, $seconds, $help, $poll_ms, $clock_only, $watch_theme) =
    ($ENV{PXDE_THEME_DIR} // "$Bin/themes/default", 0, 0, 0, 0, 20, 0, 1);
my $provider_config;
GetOptions('providers=s' => \$provider_config, 'theme=s' => \$theme, 'check' => \$check, 'desktop' => \$desktop,
    'seconds=i' => \$seconds, 'poll-ms=i' => \$poll_ms, 'clock-only' => \$clock_only, 'watch!' => \$watch_theme, 'help' => \$help) or die "Invalid options\n";
die "Unexpected arguments\n" if @ARGV;
if ($help) {
    say 'Usage: perl tools/shell-experiment/shell.pl [--theme DIR] [--providers FILE] [--check] [--desktop] [--seconds N] [--poll-ms N] [--clock-only] [--no-watch]';
    exit;
}
die "Seconds must be nonnegative\n" if $seconds < 0;
die "--clock-only requires a timed run (--seconds N)\n" if $clock_only && !$seconds;
die "Poll interval must be 1 to 1000 ms\n" if $poll_ms < 1 || $poll_ms > 1000;
$theme = File::Spec->rel2abs($theme);
sub read_file ($path) {
    die "Not a regular file: $path\n" unless -f $path;
    open my $fh, '<:raw', $path or die "Cannot open $path: $!\n";
    my $data = '';
    while (1) {
        my $n = read($fh, my $chunk, 65536);
        die "Cannot read $path: $!\n" unless defined $n;
        last unless $n;
        $data .= $chunk;
        die "File exceeds 1 MiB: $path\n" if length($data) > 1048576;
    }
    close $fh or die "Cannot close $path: $!\n";
    return $data;
}
my $theme_source = PXDE::Experiment::Theme->new($theme);
sub read_layout () {
    my $config = decode_json(read_file("$theme/shell.json"));
    die "Expected a surfaces array\n" unless ref($config) eq 'HASH'
        && ref($config->{surfaces}) eq 'ARRAY' && @{$config->{surfaces}};
    die "Unknown shell option\n" if grep { $_ ne 'surfaces' } keys %$config;
    my (%seen, @surfaces);
    for my $s (@{$config->{surfaces}}) {
        die "Invalid surface\n" unless ref($s) eq 'HASH';
        die "Unknown surface option\n" if grep {
            !/\A(?:name|type|document|width|height|x|y|edge|reserve|visible)\z/
        } keys %$s;
        my %p = (width => 600, height => 400, x => 40, y => 40,
            edge => 'bottom', reserve => 0, visible => 1, %$s);
        die "Invalid or duplicate surface name\n" unless ($p{name}//'') =~ /\A[a-z][a-z0-9_-]*\z/
            && !$seen{$p{name}}++;
        die "Invalid surface type\n" unless ($p{type}//'') =~ /\A(?:desktop|dock|popup)\z/;
        die "Invalid document name\n" unless ($p{document}//'') =~ /\A[A-Za-z0-9_-][A-Za-z0-9_.-]*\.rml\z/;
        for my $k (qw(width height)) {
            die "Invalid $k\n" unless defined $p{$k} && $p{$k} =~ /\A[1-9][0-9]*\z/ && $p{$k} <= 16384;
        }
        for my $k (qw(x y)) {
            die "Invalid $k\n" unless defined $p{$k} && $p{$k} =~ /\A-?[0-9]+\z/ && abs($p{$k}) <= 32768;
        }
        die "Invalid dock edge\n" unless $p{edge} =~ /\A(?:top|bottom)\z/;
        for my $k (qw(reserve visible)) {
            die "Invalid $k (use 0 or 1)\n" unless defined $p{$k} && $p{$k} =~ /\A[01]\z/;
        }
        $p{path} = "$theme/$p{document}";
        my ($rml) = $theme_source->source($p{document});
        PXDE::Experiment::Widgets->ids($rml);
        push @surfaces, \%p;
    }
    die "At most one desktop surface is supported\n" if scalar(grep { $_->{type} eq 'desktop' } @surfaces) > 1;
    die "At least one surface must be visible\n" unless grep { $_->{visible} } @surfaces;
    return \@surfaces;
}
my @surfaces = @{read_layout()};
if ($check) {
    say "Theme OK: $theme (" . scalar(@surfaces) . " surfaces)";
    exit;
}

die "An X11 DISPLAY is required\n" unless $ENV{DISPLAY};
$ENV{SDL_VIDEO_DRIVER} = $ENV{SDL_VIDEODRIVER} = 'x11';
require Linux::Event;
Linux::Event->VERSION('0.122');
require Linux::Event::Loop;
require Linux::Event::Kernel::Signal;
require Linux::Event::Kernel::Inotify if $watch_theme;
require RmlUi;
RmlUi->VERSION('0.06');
my $loop = Linux::Event::Loop->new;
my ($quit, $signal, $watch, $dx, $dock, $owned, $start);
my (@live, @pending, @pending_actions);
my $system_provider = PXDE::Experiment::System->new;
my $system_snapshot = {};
my $provider_manager = PXDE::Experiment::Providers->new(loop => $loop);
my $provider_snapshot = {};
my (%provider_revision);
if (defined $provider_config) {
    # Deliberate opt-in only: the theme cannot supply executable commands.
    my $config = decode_json(read_file($provider_config));
    die "Expected a provider configuration array\n" unless ref($config) eq 'ARRAY';
    for my $entry (@$config) {
        die "Invalid provider entry\n" unless ref($entry) eq 'HASH';
        die "Unknown provider option\n" if grep { !/\A(?:name|command|interval|timeout|mode|restart_delay|actions)\z/ } keys %$entry;
        $provider_manager->add(%$entry);
        $provider_revision{$entry->{name}} = 0;
    }
}
my $window_serial = 0;
my ($inotify, $reload_at, $layout_pending, $documents_pending);
my ($layout_ok, $layout_failed, $topology_committing) = (0, 0, 0);
my ($reload_ok, $reload_failed) = (0, 0);
my ($pumps, $frames, $event_count, $empty_pumps, $fd_ready) = (0, 0, 0, 0, 0);
my ($cpu_start, $elapsed, $cpu_used, $memory);
sub cpu_time () {
    my ($user, $system) = times;
    return $user + $system;
}
sub memory_snapshot () {
    open my $fh, '<', '/proc/self/smaps_rollup' or return;
    my %kb;
    while (my $line = <$fh>) {
        $kb{$1} = $2 if $line =~ /\A(Rss|Pss|Private_Clean|Private_Dirty):\s+(\d+)\s+kB/;
    }
    close $fh;
    return \%kb;
}
sub now () { clock_gettime(CLOCK_MONOTONIC) }
sub load_doc ($s) {
    my ($rml, $url) = $theme_source->source($s->{document});
    my $doc = $s->{ctx}->load_document_from_string($rml, $url)
        or die "Cannot load $s->{document}\n";
    return ($doc, PXDE::Experiment::Widgets->ids($rml));
}
sub bind_doc ($doc, $targets, $bound) {
    for my $target (@$targets) {
        my $name = $target->{name};
        next if $bound->{$name};
        if (my $button = $doc->get_element_by_id("toggle-$name")) {
            $button->add_event_listener(click => sub { push @pending, $name });
            $bound->{$name} = 1;
        }
    }
    # Bind only action IDs authorized by the separate provider configuration.
    for my $target (@{$provider_manager->action_targets}) {
        my ($provider, $action) = @$target;
        my $id = "pxde-action-$provider-$action";
        next if $bound->{":$id"};
        if (my $button = $doc->get_element_by_id($id)) {
            $button->add_event_listener(click => sub {
                push @pending_actions, [$provider, $action] if @pending_actions < 64;
            });
            $bound->{":$id"} = 1;
        }
    }
    if (!$bound->{':quit'} && (my $button = $doc->get_element_by_id('quit-shell'))) {
        $button->add_event_listener(click => sub { $quit = 1 });
        $bound->{':quit'} = 1;
    }
    return;
}
sub reload_documents () {
    my @candidate;
    my $ok = eval {
        # Load and bind every candidate before replacing any old document.
        for my $s (@live) {
            my ($doc, $ids) = load_doc($s);
            my $entry = { surface => $s, doc => $doc };
            push @candidate, $entry;
            $entry->{bound} = {};
            bind_doc($doc, \@live, $entry->{bound});
            $entry->{widgets} = PXDE::Experiment::Widgets->bind($doc, $ids);
            PXDE::Experiment::Widgets->update($entry->{widgets}, [localtime], $system_snapshot, $provider_snapshot);
        }
        for my $c (@candidate) {
            $c->{doc}->show;
            $c->{surface}{ctx}->update or die "RmlUi update failed\n";
        }
        1;
    };
    unless ($ok) {
        my $error = $@;
        # Close only the candidates; leave old documents and actions in place.
        for my $c (reverse @candidate) {
            eval { $c->{doc}->close; 1 } or warn "Candidate cleanup failed: $@";
        }
        $_->{dirty} = 1 for @live;
        ++$reload_failed;
        warn "Theme reload failed (kept previous documents): $error";
        return;
    }
    for my $c (@candidate) {
        my $s = $c->{surface};
        $s->{doc}->close;
        $s->{doc} = $c->{doc};
        $s->{widgets} = $c->{widgets};
        $s->{bound} = $c->{bound};
        $s->{dirty} = 1;
    }
    ++$reload_ok;
    warn "Theme reloaded (" . scalar(@candidate) . " documents)\n";
    return;
}
# Only strut properties may change on an already mapped dock.
# Initial EWMH hints are left to PXDE::Panel::X11.
sub set_struts ($x, $id, $geometry, $reserve) {
    my $cardinal = $x->intern_atom('CARDINAL');
    for my $spec (['_NET_WM_STRUT_PARTIAL', 12], ['_NET_WM_STRUT', 4]) {
        my ($name, $count) = @$spec;
        my $atom = $x->intern_atom($name);
        if ($reserve) {
            $x->change_property($id, $atom, $cardinal, 32,
                pack('L*', @{$geometry->{strut}}[0..$count-1]));
        } else {
            $x->delete_property($id, $atom);
        }
    }
}
sub create_surface ($p, $dx, $dock) {
    my ($ctx, $win, $surface);
    my $already_owned = $owned;
    my $ok = eval {
        my %opt = (title => "PXDE experiment: $p->{name}", hidden => 1,
            borderless => $desktop ? 1 : 0, resizable => $desktop ? 0 : 1,
            map { $_ => $p->{$_} } qw(width height x y));
        my $g;
        if ($desktop && $p->{type} eq 'desktop') {
            $g = $dx->geometry;
            @opt{qw(width height x y)} = ($g->{width}, $g->{height}, 0, 0);
        } elsif ($desktop && $p->{type} eq 'dock') {
            $g = $dock->geometry(edge => $p->{edge}, height => $p->{height});
            @opt{qw(width height x y)} = @{$g}{qw(width height x y)};
        }
        $ctx = $owned ? RmlUi::create_window('pxde-surface-' . ++$window_serial, %opt) : RmlUi::open_window(%opt);
        $owned = 1;
        $win = $ctx->window;
        if ($desktop) {
            my $native = $win->native_handle;
            die "No X11 window ID\n" unless $native->{platform} eq 'x11' && $native->{window};
            my $id = $native->{window};
            if ($p->{type} eq 'desktop') { $dx->configure($id) }
            elsif ($p->{type} eq 'dock') { $dock->configure_dock($id, $g, $p->{reserve}) }
            else { $dock->configure_launcher($id) }
        }
        my ($doc, $ids) = load_doc({ %$p, ctx => $ctx });
        my $widgets = PXDE::Experiment::Widgets->bind($doc, $ids);
        $surface = { %$p, ctx => $ctx, win => $win, doc => $doc, dirty => 1,
            frames => 0, dirty_frames => 0, event_frames => 0, toggles => 0, bound => {}, widgets => $widgets };
    
        1;
    };
    unless ($ok) {
        my $error = $@;
        if ($already_owned && $ctx) {
            eval { $ctx->window->close; 1 } or warn "Failed surface cleanup: $@";
        }
        die $error;
    }
    return $surface;
}
sub refresh_event_watch () {
    if ($watch) { $watch->cancel; undef $watch }
    if (RmlUi->can('event_fd')) {
        my $fd = RmlUi::event_fd();
        $watch = $loop->watch(fd => $fd, read => sub { ++$fd_ready }) if defined $fd;
    }
}
sub apply_topology ($plan) {
    my (@added, $desktop_x, $panel_x);
    my @future = (@{$plan->{keep}}, @{$plan->{add}});
    die "Keep at least one visible surface\n"
        unless (grep { $_->{win}->is_visible } @{$plan->{keep}})
            || (grep { $_->{visible} } @{$plan->{add}});
    my $ok = eval {
        if ($desktop && @{$plan->{add}}) {
            $desktop_x = PXDE::Desktop::X11->new;
            $desktop_x->assert_no_desktop if grep { $_->{type} eq 'desktop' } @{$plan->{add}};
            $panel_x = PXDE::Panel::X11->new;
        }
        for my $p (@{$plan->{add}}) {
            my $s = create_surface($p, $desktop_x, $panel_x);
            push @added, $s;
            bind_doc($s->{doc}, \@future, $s->{bound});
            PXDE::Experiment::Widgets->update($s->{widgets}, [localtime], $system_snapshot, $provider_snapshot);
            $s->{doc}->show;
            $s->{ctx}->update or die "New surface update failed\n";
        }
        # Bind new target names in surviving documents without duplicating listeners.
        for my $s (@{$plan->{keep}}) {
            bind_doc($s->{doc}, \@future, $s->{bound});
        }
        $_->{win}->show for grep { $_->{visible} } @added;
        1;
    };
    my $error = $@;
    eval { $panel_x->close if $panel_x; 1 } or warn $@;
    eval { $desktop_x->close if $desktop_x; 1 } or warn $@;
    unless ($ok) {
        for my $s (reverse @added) {
            eval { $s->{win}->close; 1 } or warn "New window cleanup failed: $@";
        }
        die $error;
    }
    # Keep at least one live native window throughout the change.
    # The fd is borrowed from SDL, and the primary window can change.
    $topology_committing = 1;
    if ($watch) { $watch->cancel; undef $watch }
    for my $s (@{$plan->{remove}}) {
        # A failure here is fatal: a destroyed native window cannot be rolled back.
        $s->{win}->close;
    }
    @live = (@{$plan->{keep}}, @added);
    refresh_event_watch();
    $topology_committing = 0;
    warn "Surfaces reloaded (added " . scalar(@added) . ", removed "
        . scalar(@{$plan->{remove}}) . ")\n";
}
sub reload_layout () {
    my $next;
    my $topology;
    my $valid = eval {
        $next = read_layout();
        $topology = PXDE::Experiment::Layout->topology(\@live, $next, $desktop);
        1;
    };
    unless ($valid) { ++$layout_failed; warn "Layout reload failed: $@"; return }
    if ($topology) {
        my $ok = eval { apply_topology($topology); 1 };
        unless ($ok) {
            die $@ if $topology_committing;
            ++$layout_failed;
            warn "Surface reload failed (kept previous windows): $@";
            return;
        }
        ++$layout_ok;
        return;
    }
    my ($x, @applied, $plan);
    my $ok = eval {
        $plan = PXDE::Experiment::Layout->plan(\@live, $next, $desktop);
        if (grep { $_->{dock} } @$plan) {
            require PXDE::XCB;
            require PXDE::Panel::Geometry;
            $x = PXDE::XCB->new;
            my $root = $x->screen->{root};
            my $screen = $x->get_geometry($root);
            for my $c (grep { $_->{dock} } @$plan) {
                my $native = $c->{old}{win}->native_handle;
                die "Invalid dock window\n" unless $native->{platform} eq 'x11' && $native->{window}
                    && $x->get_geometry($native->{window})->{root} == $root;
                $c->{id} = $native->{window};
                for my $which (qw(old new)) {
                    my $p = $c->{$which};
                    $c->{"geometry_$which"} = PXDE::Panel::Geometry->calculate(
                        width => $screen->{width}, screen_height => $screen->{height},
                        height => $p->{height}, edge => $p->{edge});
                }
            }
        }
        # No native changes before every requested geometry is validated.
        for my $c (@$plan) {
            my $win = $c->{old}{win};
            my $new = $c->{dock} ? $c->{geometry_new} : $c->{new};
            $c->{previous_size} = [$win->size];
            $c->{previous_position} = [$win->position];
            push @applied, $c;
            $win->set_size(@$new{qw(width height)}) if $c->{size} || $c->{dock};
            $win->set_position(@$new{qw(x y)}) if $c->{position} || $c->{dock};
            set_struts($x, $c->{id}, $new, $c->{new}{reserve}) if $c->{dock};
        }
        1;
    };
    if (!$ok) {
        my $error = $@;
        for my $c (reverse @applied) {
            my $win = $c->{old}{win};
            eval {
                $win->set_size(@{$c->{previous_size}}) if $c->{size} || $c->{dock};
                $win->set_position(@{$c->{previous_position}}) if $c->{position} || $c->{dock};
                set_struts($x, $c->{id}, $c->{geometry_old}, $c->{old}{reserve}) if $c->{dock};
                1;
            } or warn "Geometry rollback failed: $@";
            $c->{old}{dirty} = 1;
        }
        ++$layout_failed;
        warn "Layout reload failed: $error";
    } else {
        for my $c (@$plan) {
            my $s = $c->{old};
            @$s{qw(width height x y edge reserve)} = @{$c->{new}}{qw(width height x y edge reserve)};
            $s->{dirty} = 1;
        }
        ++$layout_ok;
        warn "Layout reloaded (" . scalar(@$plan) . " surfaces changed)\n";
    }
    $x->close if $x;
}
my $ok = eval {
    $signal = Linux::Event::Kernel::Signal->new(loop => $loop,
        signals => [SIGINT, SIGTERM], on_signal => sub { $quit = 1 });
    if ($desktop) {
        require PXDE::Desktop::X11;
        require PXDE::Panel::X11;
        $dx = PXDE::Desktop::X11->new;
        $dx->assert_no_desktop;
        $dock = PXDE::Panel::X11->new;
    }
    die "RmlUi is already initialized\n" if RmlUi::is_initialized();
    push @live, create_surface($_, $dx, $dock) for @surfaces;
    for my $s (@live) {
        my $doc = $s->{doc};
        bind_doc($doc, \@live, $s->{bound});
        $doc->show;
        $s->{win}->show if $s->{visible};
    }
    $dock->close if $dock; undef $dock;
    $dx->close if $dx; undef $dx;
    refresh_event_watch();
    if ($watch_theme) {
        $inotify = Linux::Event::Kernel::Inotify->new(loop => $loop,
            on_overflow => sub { $layout_pending = $documents_pending = 1; $reload_at = now() + 0.15 });
        my $changed = sub ($event) {
            my $name = $event->name // '';
            if ($name eq 'shell.json') {
                $layout_pending = 1;
                $reload_at = now() + 0.15;
            } elsif ($name =~ /\A[A-Za-z0-9_-][A-Za-z0-9_.-]*\.(?:rml|rcss)\z/) {
                $documents_pending = 1;
                $reload_at = now() + 0.15;
            }
        };
        $inotify->watch($theme, only_dir => 1, on_close_write => $changed,
            on_moved_to => $changed, on_delete => $changed, on_moved_from => $changed);
    }
    $start = now();
    $cpu_start = cpu_time();
    my $last_second;
    while (!$quit) {
        my $events = RmlUi::pump_events(256);
        ++$pumps;
        $event_count += $events;
        ++$empty_pumps unless $events;
        for my $s (@live) {
            next unless $s->{win}->close_requested;
            if ($s->{type} eq 'popup') { $s->{win}->hide; $quit = 1; }
            else { $quit = 1 }
        }
        last if $quit;
        for my $name (splice @pending) {
            my ($s) = grep { $_->{name} eq $name } @live;
            next unless $s; # A previously bound target may have been removed.
            ++$s->{toggles};
            if ($s->{win}->is_visible) { $s->{win}->hide }
            else { $s->{win}->show; $s->{dirty} = 1 }
        }
        if (defined $reload_at && now() >= $reload_at) {
            undef $reload_at;
            if ($layout_pending) { $layout_pending = 0; reload_layout() }
            if ($documents_pending) { $documents_pending = 0; reload_documents() }
        }
        # Dispatch outside RmlUi's native event callbacks. Do not save
        # rejected actions for a later provider process.
        for my $action (splice @pending_actions) {
            warn "Provider action unavailable: $action->[0].$action->[1]\n"
                unless $provider_manager->send_action(@$action);
        }
        $provider_manager->tick;
        # Collect completed provider changes on every loop turn, not just
        # at the clock tick. Coalesce messages to the latest snapshot.
        my %changed_providers;
        for my $name (keys %provider_revision) {
            my $revision = $provider_manager->revision($name);
            next if $revision == $provider_revision{$name};
            my $result = $provider_manager->snapshot($name);
            $provider_snapshot->{$name} = $result->{data};
            $provider_revision{$name} = $revision;
            $changed_providers{$name} = 1;
        }
        my $second = time;
        my $clock_tick = !defined($last_second) || $second != $last_second;
        if ($clock_tick) {
            my %wanted;
            for my $s (@live) {
                $wanted{$_->{kind}} = 1 for grep { $_->{kind} } @{$s->{widgets}};
            }
            $system_snapshot = $system_provider->sample(\%wanted);
            $last_second = $second;
        }
        if ($clock_tick || %changed_providers) {
            my $snapshot = [localtime($second)];
            for my $s (@live) {
                my $widgets = $clock_tick ? $s->{widgets} : [
                    grep { $_->{source} && $changed_providers{$_->{source}[0]} }
                        @{$s->{widgets}}
                ];
                next unless @$widgets;
                $s->{dirty} = 1 if PXDE::Experiment::Widgets->update(
                    $widgets, $snapshot, $system_snapshot, $provider_snapshot);
            }
        }
        for my $s (@live) {
            next unless $s->{win}->is_visible && ($s->{dirty} || ($events && !$clock_only));
            ++$s->{$s->{dirty} ? 'dirty_frames' : 'event_frames'};
            $s->{ctx}->update or die "RmlUi update failed\n";
            $s->{ctx}->render or die "RmlUi render failed\n";
            $s->{dirty} = 0;
            ++$s->{frames}; ++$frames;
        }
        last if $seconds && now() - $start >= $seconds;
        # A bounded fallback pump handles SDL events even without an event fd.
        my $wait = $poll_ms;
        if (defined $reload_at) {
            my $ms = int(($reload_at - now()) * 1000 + 0.999);
            $wait = $ms > 0 ? $ms : 0 if $ms < $wait;
        }
        $loop->run_once($events >= 256 ? 0 : $wait);
    }
    $elapsed = now() - $start;
    $cpu_used = cpu_time() - $cpu_start;
    $memory = memory_snapshot();
    1;
};
my $error = $@;
my @cleanup;
for my $cb (
    sub {
        $provider_manager->stop;
        my $deadline = now() + 5;
        while ($provider_manager->busy && now() < $deadline) {
            $loop->run_once(20);
        }
        die "Provider shutdown did not finish\n" if $provider_manager->busy;
    },
    sub { $inotify->close if $inotify },
    sub { $watch->cancel if $watch },
    sub { RmlUi::shutdown() if $owned && RmlUi::is_initialized() },
    sub { $dock->close if $dock },
    sub { $dx->close if $dx },
    sub { $signal->cancel if $signal },
) { eval { $cb->(); 1 } or push @cleanup, $@ }
if (defined $start) {
    printf "Elapsed %.2fs; event pumps %d; rendered frames %d\n",
        $elapsed // (now()-$start), $pumps, $frames;
    printf "Events %d; empty pumps %d; SDL fd callbacks %d; fallback %d ms\n",
        $event_count, $empty_pumps, $fd_ready, $poll_ms;
    if (defined $cpu_used && $elapsed > 0) {
        printf "Shell CPU %.3fs (%.3f%% of one core)\n", $cpu_used, 100 * $cpu_used / $elapsed;
    }
    if ($memory && exists $memory->{Pss}) {
        printf "Shell memory RSS %.2f MiB; PSS %.2f MiB; private clean+dirty %.2f MiB\n",
            ($memory->{Rss}//0)/1024, $memory->{Pss}/1024,
            (($memory->{Private_Clean}//0)+($memory->{Private_Dirty}//0))/1024;
    } else { say 'Shell memory: unavailable' }
    say "Theme reloads: $reload_ok successful, $reload_failed failed";
    say "Layout reloads: $layout_ok successful, $layout_failed failed";
    say "Redraw mode: " . ($clock_only ? "clock/explicit changes only (diagnostic)" : "normal");
    say "$_->{name}: $_->{frames} frames (dirty $_->{dirty_frames}, event-only $_->{event_frames}, toggles $_->{toggles})" for @live;
}
die $error unless $ok;
die join('', @cleanup) if @cleanup;
