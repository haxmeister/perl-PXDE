#!/usr/bin/env perl
use v5.36;
use JSON::PP qw(encode_json);

# Simulate a slow HTTP request. A real provider could use HTTP::Tiny,
# read a file, run a calculation, or use another language.
sleep 5;
say encode_json({ temperature => 72, conditions => 'Sunny' });
