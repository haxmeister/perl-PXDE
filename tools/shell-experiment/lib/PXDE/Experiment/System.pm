package PXDE::Experiment::System;
use v5.36;

sub new ($class, %opt) {
    return bless { root => $opt{root} // '/proc' }, $class;
}

# Guest time is already included in user/nice; do not count it twice.
# Treat idle and iowait as idle for this aggregate utilization estimate.
sub cpu_counters ($class, $line) {
    return unless defined $line && $line =~ /\Acpu\s+((?:\d+\s*)+)\z/;
    my @v = split ' ', $1;
    return unless @v >= 4;
    my $total = 0;
    $total += $v[$_] // 0 for 0..7;
    return [$total, $v[3] + ($v[4] // 0)];
}

sub cpu_percent ($class, $before, $after) {
    return unless $before && $after;
    my $total = $after->[0] - $before->[0];
    my $idle = $after->[1] - $before->[1];
    return unless $total > 0 && $idle >= 0 && $idle <= $total;
    return 100 * ($total - $idle) / $total;
}

sub memory_percent ($class, $text) {
    my %values = $text =~ /^(MemTotal|MemAvailable):\s+(\d+)\s+kB\s*$/mg;
    return unless $values{MemTotal} && defined $values{MemAvailable}
        && $values{MemAvailable} <= $values{MemTotal};
    return 100 * ($values{MemTotal} - $values{MemAvailable}) / $values{MemTotal};
}

sub sample ($self, $wanted) {
    my %result;
    if ($wanted->{cpu}) {
        my $next;
        if (open my $fh, '<', "$self->{root}/stat") {
            $next = $self->cpu_counters(scalar <$fh>);
            close $fh;
        }
        $result{cpu} = $self->cpu_percent($self->{previous}, $next);
        $self->{previous} = $next;
    } else {
        delete $self->{previous};
    }
    if ($wanted->{memory}) {
        if (open my $fh, '<', "$self->{root}/meminfo") {
            local $/;
            $result{memory} = $self->memory_percent(<$fh> // '');
            close $fh;
        }
    }
    return \%result;
}
1;
