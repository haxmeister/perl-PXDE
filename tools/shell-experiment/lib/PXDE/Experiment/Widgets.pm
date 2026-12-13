package PXDE::Experiment::Widgets;
use v5.36;
use POSIX qw(strftime);

# This is a small, explicit markup convention, not a general RML parser.
# Only known IDs are selected; the live document resolves each element.
sub ids ($class, $rml) {
    $rml =~ s/<!--.*?-->//gs;
    $rml =~ s{<style\b[^>]*>.*?</style\s*>}{}gis;
    my %seen;
    my @ids;
    while ($rml =~ /\s+id\s*=\s*(["'])(clock|pxde-(?:clock|date|cpu|memory)(?:-[A-Za-z0-9_-]+)?)\1/g) {
        die "Duplicate widget ID: $2\n" if $seen{$2}++;
        push @ids, $2;
    }
    return \@ids;
}

sub bind ($class, $doc, $ids) {
    my @widgets;
    for my $id (@$ids) {
        my $element = $doc->get_element_by_id($id)
            or die "Cannot find widget $id\n";
        if ($id =~ /\Apxde-(cpu|memory)(?:-|\z)/) {
            my $kind = $1;
            my $precision = $element->get_attribute('data-precision') // 0;
            die "Invalid data-precision on $id (use 0, 1 or 2)\n"
                unless $precision =~ /\A[012]\z/;
            push @widgets, { element => $element, kind => $kind, precision => $precision };
            next;
        }
        my $date = $id =~ /\Apxde-date(?:-|\z)/;
        my $format = $element->get_attribute('data-format');
        $format //= $date ? '%Y-%m-%d' : '%H:%M:%S';
        my $check = $format;
        $check =~ s/%[HMSIpYmdabAB%]//g;
        die "Invalid data-format on $id\n" if length($format) > 128
            || $format =~ /[\x00-\x1f\x7f]/ || $check =~ /%/;
        push @widgets, { element => $element, format => $format };
    }
    return \@widgets;
}

# A single time snapshot can serve all widgets in all windows.
# Escape text before passing it into RmlUi's markup API.
sub update ($class, $widgets, $snapshot, $system = {}) {
    my $changed = 0;
    for my $widget (@$widgets) {
        my $value;
        if (my $kind = $widget->{kind}) {
            $value = defined $system->{$kind}
                ? sprintf('%.*f%%', $widget->{precision}, $system->{$kind}) : '--';
        } else {
            $value = strftime($widget->{format}, @$snapshot);
        }
        next if defined $widget->{last} && $widget->{last} eq $value;
        my $text = $value;
        $text =~ s/&/&amp;/g;
        $text =~ s/</&lt;/g;
        $text =~ s/>/&gt;/g;
        $widget->{element}->set_inner_rml($text);
        $widget->{last} = $value;
        ++$changed;
    }
    return $changed;
}
1;
