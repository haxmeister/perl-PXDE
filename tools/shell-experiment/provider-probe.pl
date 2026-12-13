#!/usr/bin/env perl
use v5.36;
use FindBin qw($Bin);
use Getopt::Long qw(GetOptions);
use JSON::PP;
use POSIX qw(SIGINT SIGTERM SIGKILL);
use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC);
use Linux::Event::Loop;
use Linux::Event::Kernel::Process;
use Linux::Event::Kernel::Signal;

my $timeout = 8;
GetOptions('timeout=f' => \$timeout) or die "Invalid options\n";
die "Timeout must be between 0.1 and 60 seconds\n"
    unless $timeout >= 0.1 && $timeout <= 60;
die "Unexpected arguments\n" if @ARGV;
my $loop = Linux::Event::Loop->new;
my $json = JSON::PP->new->utf8->canonical->max_depth(16)->max_size(65536);
my ($child, $done, $failure, $result, $stop_at);
my $output = '';
sub now () { clock_gettime(CLOCK_MONOTONIC) }
sub stop_child ($reason) {
    return if $done || defined $failure;
    $failure = $reason;
    $stop_at = now();
    # Exit can race the timeout or the final stdout drain.
    if ($child) {
        eval { $child->signal(SIGKILL); 1 } or warn "Signal request failed: $@";
    }
}
my $signals = Linux::Event::Kernel::Signal->new(
    loop => $loop, signals => [SIGINT, SIGTERM],
    on_signal => sub { stop_child('Interrupted') },
);
my $start = now();
my $next_beat = $start + 1;
$child = Linux::Event::Kernel::Process->spawn(
    loop => $loop,
    command => [$^X, "$Bin/providers/slow-weather.pl"],
    stdin => 'null', stdout => 'pipe', stderr => 'null',
    unblock_signals => [SIGINT, SIGTERM],
    on_stdout => sub ($self, $bytes) {
        return if defined $failure;
        if (length($output) + length($bytes) > 65536) {
            stop_child('Provider output exceeded 64 KiB');
            return;
        }
        $output .= $bytes;
    },
    on_exit => sub ($self) {
        $done = 1;
        return if defined $failure;
        if (($self->exit_code // -1) != 0) {
            $failure = 'Provider exited unsuccessfully';
            return;
        }
        my $ok = eval {
            $result = $json->decode($output);
            die "Expected a JSON object\n" unless ref($result) eq 'HASH';
            1;
        };
        $failure = 'Provider returned invalid JSON object' unless $ok;
    },
);
say 'Provider started; the parent loop will continue ticking.';
while (!$done) {
    my $time = now();
    if ($time >= $next_beat) {
        printf "Parent heartbeat at %.1fs\n", $time - $start;
        $next_beat = $time + 1;
    }
    stop_child('Provider timed out') if $time - $start >= $timeout;
    die "Provider did not exit after SIGKILL\n"
        if defined $stop_at && $time - $stop_at > 5;
    $loop->run_once(50);
}
$signals->cancel;
if (defined $failure) {
    say "$failure; parent loop remained active.";
    exit 1;
}
printf "Provider returned at %.1fs: %s\n", now() - $start, $json->encode($result);
