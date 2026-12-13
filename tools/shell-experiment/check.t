use v5.36;
use Test::More;
use FindBin qw($Bin);
use lib "$Bin/lib";
use PXDE::Experiment::Theme;
use PXDE::Experiment::Layout;
use PXDE::Experiment::Widgets;
use PXDE::Experiment::System;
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
my $theme = PXDE::Experiment::Theme->new($dir);
write_file('common.rcss', 'body { color: red; }');
write_file('styled.rml', '<rml><head><link type="text/rcss" href="common.rcss"/></head><body>Test</body></rml>');
my ($first, $url1) = $theme->source('styled.rml');
like($first, qr/<style type="text\/rcss">body \{ color: red; \}<\/style>/, 'local stylesheet inlined');
write_file('common.rcss', 'body { color: blue; }');
my ($second, $url2) = $theme->source('styled.rml');
like($second, qr/color: blue/, 'changed stylesheet read fresh');
isnt($url1, $url2, 'fresh source URL');
write_file('styled.rml', '<rml><body>Incomplete');
ok(!eval { $theme->source('styled.rml'); 1 }, 'incomplete RML rejected');
write_file('styled.rml', '<rml><head><link type="text/rcss" href="../common.rcss"/></head><body>Test</body></rml>');
ok(!eval { $theme->source('styled.rml'); 1 }, 'stylesheet traversal rejected');
write_file('styled.rml', '<rml><head><link type="text/rcss" href="missing.rcss"/></head><body>Test</body></rml>');
ok(!eval { $theme->source('styled.rml'); 1 }, 'missing stylesheet rejected');
write_file('styled.rml', '<rml><head><link type="text/rcss" href="common.rcss"/></head><body>Test</body></rml>');
write_file('common.rcss', '</style><body>Bad</body>');
ok(!eval { $theme->source('styled.rml'); 1 }, 'closing style tag rejected');
is(system($^X, $script, '--theme', "$Bin/themes/default", '--check', '--no-watch'), 0, 'watch opt-out accepted');
my $base = {name=>'panel', type=>'dock', document=>'test.rml',
    width=>800, height=>48, x=>30, y=>540, edge=>'bottom', reserve=>1, visible=>1};
my $layout = 'PXDE::Experiment::Layout';
my $plan = $layout->plan([$base], [{%$base, height=>64, x=>50}]);
is(scalar @$plan, 1, 'one preview surface changed');
ok($plan->[0]{size} && $plan->[0]{position}, 'preview geometry planned');
is(scalar @{$layout->plan([$base], [{%$base}])}, 0, 'unchanged layout is a no-op');
$plan = $layout->plan([$base], [{%$base, edge=>'top', reserve=>0}], 1);
ok($plan->[0]{dock}, 'real dock strut changes planned');
ok(!eval { $layout->plan([$base], [{%$base, x=>50}], 1); 1 }, 'real dock cannot float');
ok(!eval { $layout->plan([$base], [{%$base, visible=>0}]); 1 }, 'visibility edits need restart');
ok(!eval { $layout->plan([$base], [{%$base, name=>'other'}]); 1 }, 'rename needs restart');
ok(!eval { $layout->plan([$base], [$base, {%$base, name=>'extra'}]); 1 }, 'new surface needs restart');
ok(!eval { $layout->plan([$base], [{%$base, document=>'other.rml'}]); 1 }, 'document change needs restart');
my $root = {%$base, type=>'desktop'};
ok(!eval { $layout->plan([$root], [{%$root, width=>1000}], 1); 1 }, 'real desktop geometry is root-owned');
is($base->{height}, 48, 'planning does not mutate active config');
my $extra = {%$base, name=>'extra', type=>'popup'};
my $topology = $layout->topology([$base], [$base, $extra]);
is_deeply($topology->{add}, [$extra], 'new surface staged');
is_deeply($topology->{keep}, [$base], 'existing surface retained');
is_deeply($topology->{remove}, [], 'nothing removed on addition');
$topology = $layout->topology([$base, $extra], [$extra]);
is_deeply($topology->{remove}, [$base], 'first surface can be removed');
is_deeply($topology->{keep}, [$extra], 'remaining surface retained');
ok(!defined($layout->topology([$base], [{%$base, height=>64}])), 'geometry-only edit stays on old path');
ok(!eval { $layout->topology([$base], [{%$base, height=>64}, $extra]); 1 }, 'mixed geometry and topology rejected');
ok(!eval { $layout->topology([$base], [{%$base, document=>'other.rml'}, $extra]); 1 }, 'mixed document and topology rejected');
my $renamed_root = {%$root, name=>'new-root'};
ok(!eval { $layout->topology([$root], [$renamed_root], 1); 1 }, 'real desktop replacement needs separate edits');
$topology = $layout->topology([$base], [$extra]);
is_deeply($topology->{add}, [$extra], 'replacement staged before removal');
is_deeply($topology->{remove}, [$base], 'replacement removes old surface after staging');
{
    package TestWidget;
    sub get_attribute ($self, $name) { $name eq "data-format" ? $self->{format} : $self->{attributes}{$name} }
    sub set_attribute ($self, $name, $value) { $self->{attributes}{$name} = $value }
    sub set_property ($self, $name, $value) { $self->{properties}{$name} = $value; ++$self->{updates}; 1 }
    sub set_inner_rml ($self, $rml) { $self->{value} = $rml; ++$self->{updates} }
    package TestWidgetDoc;
    sub get_element_by_id ($self, $id) { $self->{$id} }
}
my $widgets = 'PXDE::Experiment::Widgets';
my $ids = $widgets->ids('<rml><body><div id="clock"/><span id="pxde-clock-short"/><div id="pxde-date"/><!-- <div id="pxde-date-hidden"/> --></body></rml>');
is_deeply($ids, ['clock','pxde-clock-short','pxde-date'], 'discover reusable widgets and legacy clock');
ok(!eval { $widgets->ids('<div id="clock"/><div id="clock"/>'); 1 }, 'duplicate widget IDs rejected');
my $doc = bless {
    clock => bless({}, 'TestWidget'),
    'pxde-clock-short' => bless({format=>'%H:%M'}, 'TestWidget'),
    'pxde-date' => bless({}, 'TestWidget'),
}, 'TestWidgetDoc';
my $bindings = $widgets->bind($doc, $ids);
my @sample = (5, 4, 3, 13, 11, 126, 0, 346, 0);
is($widgets->update($bindings, \@sample), 3, 'initial values written');
is($doc->{clock}{value}, '03:04:05', 'legacy clock format');
is($doc->{'pxde-clock-short'}{value}, '03:04', 'custom format');
is($doc->{'pxde-date'}{value}, '2026-12-13', 'default date format');
is($widgets->update($bindings, \@sample), 0, 'unchanged values do not redraw');
++$sample[0];
is($widgets->update($bindings, \@sample), 1, 'only second clock changes');
$doc->{'pxde-clock-short'}{format} = '<&> %% %H';
$bindings = $widgets->bind($doc, ['pxde-clock-short']);
$widgets->update($bindings, \@sample);
is($doc->{'pxde-clock-short'}{value}, '&lt;&amp;&gt; % 03', 'format output is escaped');
$doc->{'pxde-clock-short'}{format} = '%n';
ok(!eval { $widgets->bind($doc, ['pxde-clock-short']); 1 }, 'unsupported format rejected');
ok(!eval { $widgets->bind($doc, ['pxde-date-missing']); 1 }, 'missing widget rejected');
my $system = 'PXDE::Experiment::System';
my $before = $system->cpu_counters("cpu 100 20 30 400 10 5 5 0 3 1\n");
my $after = $system->cpu_counters("cpu 120 20 40 460 20 5 5 0 3 1\n");
is_deeply($before, [570, 410], 'aggregate CPU excludes duplicate guest counters');
is($system->cpu_percent($before, $after), 30, 'CPU usage from counter differences');
ok(!defined $system->cpu_percent(undef, $after), 'first CPU sample unavailable');
ok(!defined $system->cpu_percent($after, $before), 'reset CPU counters rejected');
is($system->memory_percent("MemTotal: 1000 kB\nMemAvailable: 750 kB\n"), 25, 'memory usage from available memory');
ok(!defined $system->memory_percent("MemTotal: 1000 kB\n"), 'missing memory counter unavailable');
my $sysdoc = bless {
    'pxde-cpu' => bless({}, 'TestWidget'),
    'pxde-memory' => bless({}, 'TestWidget'),
}, 'TestWidgetDoc';
my $sysids = $widgets->ids('<div id="pxde-cpu"/><div id="pxde-memory"/>');
is_deeply($sysids, ['pxde-cpu','pxde-memory'], 'system widgets discovered');
my $sysbindings = $widgets->bind($sysdoc, $sysids);
is($widgets->update($sysbindings, \@sample, {cpu=>12.4,memory=>25}), 2, 'system values displayed');
is($sysdoc->{'pxde-cpu'}{value}, '12%', 'CPU rounded by default');
is($sysdoc->{'pxde-memory'}{value}, '25%', 'memory percent displayed');
is($widgets->update($sysbindings, \@sample, {cpu=>12.3,memory=>25}), 0, 'same displayed system values do not redraw');
is($widgets->update($sysbindings, \@sample, {}), 2, 'unavailable values update widgets');
is($sysdoc->{'pxde-cpu'}{value}, '--', 'unavailable CPU shown as placeholder');
my $meterdoc = bless {
    'pxde-cpu-meter' => bless({attributes=>{'data-display'=>'bar'}}, 'TestWidget'),
    'pxde-memory-meter' => bless({attributes=>{'data-display'=>'vertical-bar','data-precision'=>1}}, 'TestWidget'),
}, 'TestWidgetDoc';
my $meterids = $widgets->ids('<div id="pxde-cpu-meter"/><div id="pxde-memory-meter"/>');
my $meterbindings = $widgets->bind($meterdoc, $meterids);
is($widgets->update($meterbindings, \@sample, {cpu=>37.2,memory=>64.3}), 2, 'both meter dimensions updated');
is($meterdoc->{'pxde-cpu-meter'}{properties}{width}, '37%', 'horizontal width');
is($meterdoc->{'pxde-memory-meter'}{properties}{height}, '64.3%', 'vertical height with precision');
is($meterdoc->{'pxde-cpu-meter'}{attributes}{'data-available'}, '1', 'available meter marked');
is($widgets->update($meterbindings, \@sample, {cpu=>37.4,memory=>64.3}), 0, 'unchanged meter dimensions skip update');
is($widgets->update($meterbindings, \@sample, {cpu=>0,memory=>100}), 2, 'meter endpoints update');
is($meterdoc->{'pxde-cpu-meter'}{properties}{width}, '0%', 'zero percent width');
is($meterdoc->{'pxde-memory-meter'}{properties}{height}, '100.0%', 'full height');
is($widgets->update($meterbindings, \@sample, {}), 2, 'missing metric clears meter');
is($meterdoc->{'pxde-memory-meter'}{properties}{height}, '0%', 'missing data clears height');
is($meterdoc->{'pxde-cpu-meter'}{attributes}{'data-available'}, '0', 'unavailable distinct from zero');
$meterdoc->{'pxde-cpu-meter'}{attributes}{'data-display'} = 'unknown';
ok(!eval { $widgets->bind($meterdoc, ['pxde-cpu-meter']); 1 }, 'invalid meter display rejected');
my $external_doc = bless {
    'pxde-value-demo' => bless({attributes=>{'data-source'=>'weather.temperature'}}, 'TestWidget'),
    'pxde-value-label' => bless({attributes=>{'data-source'=>'weather.conditions'}}, 'TestWidget'),
}, 'TestWidgetDoc';
my $external_ids = $widgets->ids('<span id="pxde-value-demo"/><span id="pxde-value-label"/>');
is_deeply($external_ids, ['pxde-value-demo','pxde-value-label'], 'external value IDs discovered');
my $external = $widgets->bind($external_doc, $external_ids);
is($widgets->update($external, \@sample), 2, 'unavailable values initialized');
is($external_doc->{'pxde-value-demo'}{value}, '--', 'missing provider placeholder');
my $external_data = {weather=>{temperature=>0, conditions=>'<sunny>&'}};
is($widgets->update($external, \@sample, {}, $external_data), 2, 'external fields updated');
is($external_doc->{'pxde-value-demo'}{value}, '0', 'numeric zero preserved');
is($external_doc->{'pxde-value-label'}{value}, '&lt;sunny&gt;&amp;', 'external strings escaped');
is($widgets->update($external, \@sample, {}, $external_data), 0, 'unchanged external data skips update');
$external_data->{weather}{conditions} = [];
is($widgets->update($external, \@sample, {}, $external_data), 1, 'structured value replaced with placeholder');
is($external_doc->{'pxde-value-label'}{value}, '--', 'arrays are not rendered as text');
$external_doc->{'pxde-value-demo'}{attributes}{'data-source'} = 'weather;command';
ok(!eval { $widgets->bind($external_doc, ['pxde-value-demo']); 1 }, 'invalid source rejected');
done_testing;
