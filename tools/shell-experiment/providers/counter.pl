#!/usr/bin/env perl
use v5.36;
use JSON::PP qw(encode_json);

$| = 1; # Send each complete line immediately.
my $count = 0;
while (1) {
    say encode_json({ count => ++$count, pid => $$ });
    sleep 1;
}
