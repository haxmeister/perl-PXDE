package PXDE::Experiment::Widgets;
use v5.36;
use POSIX qw(strftime);
use JSON::PP ();

# This is a small, explicit markup convention, not a general RML parser.
# Only known IDs are selected; the live document resolves each element.
sub ids ($class, $rml) {
    $rml =~ s/<!--.*?-->//gs;
    $rml =~ s{<style\b[^>]*>.*?</style\s*>}{}gis;
    my %seen;
    my @ids;
    while ($rml =~ /\s+id\s*=\s*(["'])(clock|pxde-(?:clock|date|cpu|memory|value)(?:-[A-Za-z0-9_-]+)?)\1/g) {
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
        # Temporary text adapter for external providers. It does not run code.
        if ($id =~ /\Apxde-value(?:-|\z)/) {
            my $source = $element->get_attribute('data-source') // '';
            die "Invalid data-source on $id (use provider.field)\n"
                unless $source =~ /\A([a-z][a-z0-9_]*)\.([A-Za-z_][A-Za-z0-9_]*)\z/;
            push @widgets, { element => $element, source => [$1, $2] };
            next;
        }
        if ($id =~ /\Apxde-(cpu|memory)(?:-|\z)/) {
            my $kind = $1;
            my $precision = $element->get_attribute('data-precision') // 0;
            die "Invalid data-precision on $id (use 0, 1 or 2)\n"
                unless $precision =~ /\A[012]\z/;
            my $display = $element->get_attribute('data-display') // 'text';
            die "Invalid data-display on $id (use text, bar or vertical-bar)\n"
                unless $display =~ /\A(?:text|bar|vertical-bar)\z/;
            push @widgets, { element => $element, kind => $kind,
                precision => $precision, display => $display };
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
sub update ($class, $widgets, $snapshot, $system = {}, $providers = {}) {
    my $changed = 0;
    for my $widget (@$widgets) {
        my $value;
        if (my $source = $widget->{source}) {
            my ($provider, $field) = @$source;
            my $data = $providers->{$provider};
            my $raw = ref($data) eq 'HASH' ? $data->{$field} : undef;
            if (JSON::PP::is_bool($raw)) {
                $value = $raw ? 'true' : 'false';
            } elsif (defined($raw) && !ref($raw) && length($raw) <= 4096
                && $raw !~ /[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/) {
                $value = "$raw";
            } else {
                $value = '--';
            }
        } elsif (my $kind = $widget->{kind}) {
            $value = defined $system->{$kind}
                ? sprintf('%.*f%%', $widget->{precision}, $system->{$kind}) : '--';
        } else {
            $value = strftime($widget->{format}, @$snapshot);
        }
        next if defined $widget->{last} && $widget->{last} eq $value;
        my $display = $widget->{display} // 'text';
        if ($display ne 'text') {
            my $property = $display eq 'bar' ? 'width' : 'height';
            my $available = $value ne '--';
            my $size = $available ? $value : '0%';
            # The provider returns percentages in [0,100]. Only a single
            # dimension is changed; the theme owns every other style.
            $widget->{element}->set_property($property, $size)
                or die "Cannot set meter $property\n";
            $widget->{element}->set_attribute('data-available', $available ? '1' : '0');
            $widget->{last} = $value;
            ++$changed;
            next;
        }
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
