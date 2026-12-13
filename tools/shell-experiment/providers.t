use v5.36;
use Test::More;
use FindBin qw($Bin);
use lib "$Bin/lib";
use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC);
use File::Temp qw(tempdir);

BEGIN {
    eval {
        require Linux::Event;
        Linux::Event->VERSION('0.122');
        require Linux::Event::Loop;
        require Linux::Event::Kernel::Process;
        1;
    } or plan skip_all => 'Linux::Event 0.122 required';
}
use PXDE::Experiment::Providers;

my $loop = Linux::Event::Loop->new;
my $manager = PXDE::Experiment::Providers->new(loop => $loop);
my $dir = tempdir(CLEANUP => 1);
sub now () { clock_gettime(CLOCK_MONOTONIC) }
sub drive_until ($condition, $seconds = 5) {
    my $end = now() + $seconds;
    while (now() < $end) {
        $manager->tick;
        $loop->run_once(20);
        return 1 if $condition->();
    }
    return 0;
}
sub provider_state ($name) { $manager->snapshot($name)->{state} }
sub add ($name, $code, %opt) {
    $manager->add(name => $name, command => [$^X, '-e', $code],
        interval => 60, timeout => 2, %opt);
}
add('fast', 'print qq({"value":42})');
add('slow', 'sleep 10', timeout => 0.4);
add('invalid', 'print "not JSON"');
add('large', 'print "x" x 70000');
add('failed', 'print qq({"value":99}); exit 1');
ok(drive_until(sub { provider_state('fast') eq 'ready' }), 'fast provider returns');
is_deeply($manager->snapshot('fast')->{data}, {value=>42}, 'JSON data available');
is($manager->snapshot('fast')->{revision}, 1, 'initial revision');
ok(provider_state('slow') ne 'ready', 'slow provider does not prevent fast result');
ok(drive_until(sub { !$manager->busy }), 'all initial children reaped');
is($manager->snapshot('slow')->{error}, 'timeout', 'slow provider terminated');
is($manager->snapshot('invalid')->{error}, 'invalid JSON object', 'invalid data rejected');
is($manager->snapshot('large')->{error}, 'output limit', 'large output rejected');
is($manager->snapshot('failed')->{error}, 'unsuccessful exit', 'nonzero exit rejected');
ok(!defined $manager->snapshot('failed')->{data}, 'failed output not published');

my $file = "$dir/marker";
add('repeat', '', command => [$^X, '-e', q{
    my $file = shift;
    if (-e $file) { print "invalid"; exit 0 }
    open my $fh, '>', $file or die $!;
    close $fh;
    print qq({"value":7});
}, $file], interval => 0.2);
ok(drive_until(sub { provider_state('repeat') eq 'error' }), 'scheduled retry ran');
is_deeply($manager->snapshot('repeat')->{data}, {value=>7}, 'last successful data retained');
is($manager->snapshot('repeat')->{revision}, 1, 'failed retry does not change revision');
my $copy = $manager->snapshot('repeat');
$copy->{data}{value} = 999;
is($manager->snapshot('repeat')->{data}{value}, 7, 'snapshot is independent');
add('same', 'print qq({"value":1})', interval => 0.2);
ok(drive_until(sub { provider_state('same') eq 'ready' }), 'repeating provider ready');
my $end = now() + 0.7;
while (now() < $end) { $manager->tick; $loop->run_once(20) }
is($manager->snapshot('same')->{revision}, 1, 'unchanged results do not increment revision');
add('shutdown', 'sleep 10', timeout => 60);
$manager->tick;
$manager->stop;
ok(drive_until(sub { !$manager->busy }), 'shutdown terminates and reaps children');
# Use a fresh manager after the scheduled-provider shutdown test.
$manager = PXDE::Experiment::Providers->new(loop => $loop);
sub persistent ($name, $code, %opt) {
    $manager->add(name => $name, command => [$^X, '-e', $code],
        mode => 'persistent', %opt);
}
persistent('stream', q{
    $| = 1;
    print '{"value":';
    select undef, undef, undef, 0.1;
    print "1}\n{\"value\":2}\n{\"value\":2}\n";
    sleep 30;
});
persistent('broken', q{
    $| = 1;
    print "{\"value\":9}\ninvalid\n";
    sleep 30;
});
persistent('partial', q{ print '{"value":3}' });
persistent('huge', q{ $| = 1; print "x" x 70000; sleep 30 });
persistent('silent', q{ sleep 30 }, timeout => 0.4);
persistent('flood', q{ $| = 1; print "{}\n" x 101; sleep 30 });
my $restart_file = "$dir/restart";
persistent('restart', '', command => [$^X, '-e', q{
    my $file = shift;
    my $n = 0;
    if (open my $in, '<', $file) { $n = <$in>; close $in }
    ++$n;
    open my $out, '>', $file or die $!;
    print {$out} $n;
    close $out;
    print "{\"count\":$n}\n";
}, $restart_file], restart_delay => 1);
ok(drive_until(sub { $manager->revision('stream') >= 2 }), 'split and combined stream messages received');
is($manager->snapshot('stream')->{data}{value}, 2, 'latest full snapshot visible before exit');
is($manager->revision('stream'), 2, 'duplicate stream update ignored');
is(provider_state('stream'), 'running', 'stream remains alive without default timeout');
ok(drive_until(sub {
    !grep { provider_state($_) ne 'error' } qw(broken partial huge silent flood)
}), 'bad streams stopped independently');
is($manager->snapshot('broken')->{error}, 'invalid JSON object', 'malformed line rejected');
is($manager->snapshot('broken')->{data}{value}, 9, 'last good stream value retained');
is($manager->snapshot('partial')->{error}, 'incomplete JSON line', 'unterminated line rejected');
is($manager->snapshot('huge')->{error}, 'output limit', 'oversized stream frame rejected');
is($manager->snapshot('silent')->{error}, 'timeout', 'optional stream idle timeout');
is($manager->snapshot('flood')->{error}, 'update rate limit', 'stream flood limited');
ok(drive_until(sub { $manager->revision('restart') >= 2 }), 'exited persistent provider restarted');
cmp_ok($manager->snapshot('restart')->{data}{count}, '>=', 2, 'new child published data');
is(provider_state('stream'), 'running', 'other provider survives restarts and errors');
$manager->stop;
ok(drive_until(sub { !$manager->busy }), 'persistent shutdown reaps active children');
$manager = PXDE::Experiment::Providers->new(loop => $loop);
persistent('control', q{
    use v5.36;
    use JSON::PP;
    $| = 1;
    my $n = 0;
    say encode_json({count => $n});
    while (<STDIN>) {
        my $msg = decode_json($_);
        ++$n if $msg->{action} eq 'increment';
        $n = 0 if $msg->{action} eq 'reset';
        say encode_json({count => $n});
    }
}, actions => ['increment', 'reset']);
persistent('closed', q{ close STDIN; $|=1; print "{}\n"; sleep 30 },
    actions => ['increment']);
is_deeply($manager->action_targets,
    [['closed','increment'],['control','increment'],['control','reset']],
    'only configured actions exposed');
ok(!$manager->send_action('control','increment'), 'action before start rejected');
ok(!eval { add('bad', 'exit 0', actions => ['reset']); 1 }, 'scheduled actions rejected');
ok(!eval { persistent('bad', 'exit 0', actions => ['bad-action']); 1 }, 'invalid action rejected');
ok(drive_until(sub { $manager->revision('control') && $manager->revision('closed') }),
    'interactive workers started') or diag explain {
        control => $manager->snapshot('control'), closed => $manager->snapshot('closed'),
    };
ok(!$manager->send_action('missing','reset'), 'unknown provider rejected');
ok(!$manager->send_action('control','delete'), 'unapproved action rejected');
ok($manager->send_action('control','increment'), 'approved action accepted');
ok(drive_until(sub { ($manager->snapshot('control')->{data}{count} // -1) == 1 }),
    'action result published');
ok($manager->send_action('control','reset'), 'reset accepted');
ok(drive_until(sub { ($manager->snapshot('control')->{data}{count} // -1) == 0 }),
    'reset result published');
ok(!$manager->send_action('closed','increment'), 'closed input rejected without aborting manager');
my $accepted = 0;
$accepted += $manager->send_action('control','increment') for 1..30;
cmp_ok($accepted, '<=', 20, 'action burst limited');
$manager->stop;
ok(!$manager->send_action('control','reset'), 'action during shutdown rejected');
ok(drive_until(sub { !$manager->busy }), 'interactive children reaped');
done_testing;
