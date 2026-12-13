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
done_testing;
