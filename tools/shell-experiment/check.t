use v5.36;
use Test::More;
use FindBin qw($Bin);
use File::Temp qw(tempdir);
use JSON::PP qw(encode_json);
my $script = "$Bin/shell.pl";
my $dir = tempdir(CLEANUP => 1);
sub write_file ($name, $data) {
    open my $fh, '>:raw', "$dir/$name" or die $!;
    print {$fh} $data;
    close $fh or die $!;
}
sub check ($config) {
    write_file('shell.json', encode_json($config));
    return system($^X, $script, '--theme', $dir, '--check');
}
local $ENV{DISPLAY};
is(system($^X, '-c', $script), 0, 'script compiles without graphics modules');
is(system($^X, $script, '--theme', "$Bin/themes/default", '--check'), 0, 'bundled theme passes');
write_file('test.rml', '<rml><body>Test</body></rml>');
my $surface = {name => 'test', type => 'dock', document => 'test.rml'};
is(check({surfaces => [$surface]}), 0, 'panel-only theme works');
is(check({surfaces => [{%$surface, type=>'desktop'}]}), 0, 'panel-free theme works');
is(check({surfaces => [$surface, {%$surface, name=>'second'}]}), 0, 'multiple docks allowed');
isnt(check({surfaces => [$surface, $surface]}), 0, 'duplicate names rejected');
isnt(check({surfaces => [{%$surface, document=>'../test.rml'}]}), 0, 'path traversal rejected');
isnt(check({surfaces => [{%$surface, document=>'missing.rml'}]}), 0, 'missing document rejected');
isnt(check({surfaces => [{%$surface, height=>0}]}), 0, 'bad dimensions rejected');
isnt(check({surfaces => [{%$surface, visible=>0}]}), 0, 'all hidden rejected');
isnt(check({surfaces => [{%$surface, type=>'unknown'}]}), 0, 'unknown type rejected');
is(system('sh', '-n', "$Bin/nested.sh"), 0, 'nested helper shell syntax');
isnt(system($^X, $script, '--check', '--poll-ms', '0'), 0, 'zero poll interval rejected');
is(system($^X, $script, '--theme', "$Bin/themes/default", '--check', '--poll-ms', '50'), 0, 'custom poll interval accepted');
done_testing;
