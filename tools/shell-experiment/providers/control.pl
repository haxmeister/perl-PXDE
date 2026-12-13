#!/usr/bin/env perl
use v5.36;
use JSON::PP qw(encode_json decode_json);

$| = 1;
my $count = 0;
sub publish () { say encode_json({ count => $count, pid => $$ }) }

publish();
while (my $line = <STDIN>) {
    my $message = decode_json($line);
    my $action = $message->{action} // '';
    if ($action eq 'increment') { ++$count }
    elsif ($action eq 'decrement') { --$count }
    elsif ($action eq 'reset') { $count = 0 }
    else { next }
    publish();
}
