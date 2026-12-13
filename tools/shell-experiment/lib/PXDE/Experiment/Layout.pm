package PXDE::Experiment::Layout;
use v5.36;

# All checks finish before a caller makes native window changes.
# The running window objects may contain extra fields.
sub plan ($class, $current, $next, $desktop = 0) {
    my %next = map { $_->{name} => $_ } @$next;
    die "Adding or removing surfaces requires a restart\n" unless @$current == @$next;
    my @changes;
    for my $old (@$current) {
        my $new = $next{$old->{name}}
            or die "Adding or removing surfaces requires a restart\n";
        for my $key (qw(type document visible)) {
            die "Changing $key for $old->{name} requires a restart\n"
                if $old->{$key} ne $new->{$key};
        }
        my @keys = grep { $old->{$_} ne $new->{$_} }
            qw(width height x y edge reserve);
        next unless @keys;
        if ($desktop && $old->{type} eq 'desktop') {
            die "The real desktop fills the X11 root screen\n";
        }
        if ($desktop && $old->{type} eq 'dock') {
            die "A real dock spans its screen edge; edit height, edge or reserve\n"
                if grep { /\A(?:width|x|y)\z/ } @keys;
        } else {
            die "Only a real dock uses edge and reserve; restart to change those settings\n"
                if grep { /\A(?:edge|reserve)\z/ } @keys;
        }
        push @changes, { old => $old, new => $new,
            size => scalar(grep { /\A(?:width|height)\z/ } @keys),
            position => scalar(grep { /\A(?:x|y)\z/ } @keys),
            dock => $desktop && $old->{type} eq 'dock' ? 1 : 0 };
    }
    return \@changes;
}
1;
