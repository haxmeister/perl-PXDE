package PXDE::Experiment::Theme;
use v5.36;
use File::Spec;
use Encode qw(decode FB_CROAK);

sub new ($class, $dir) {
    bless { dir => $dir, generation => 0 }, $class;
}

sub _read ($path) {
    die "Not a regular theme file: $path\n" unless -f $path;
    open my $fh, '<:raw', $path or die "Cannot open $path: $!\n";
    my $bytes = '';
    while (1) {
        my $n = read($fh, my $part, 65536);
        die "Cannot read $path: $!\n" unless defined $n;
        last unless $n;
        $bytes .= $part;
        die "Theme file exceeds 1 MiB: $path\n" if length($bytes) > 1048576;
    }
    close $fh or die "Cannot close $path: $!\n";
    return decode('UTF-8', $bytes, FB_CROAK);
}

sub _style ($self, $name) {
    die "Stylesheet must be a local .rcss filename\n"
        unless $name =~ /\A[A-Za-z0-9_-][A-Za-z0-9_.-]*\.rcss\z/;
    my $css = _read(File::Spec->catfile($self->{dir}, $name));
    die "RCSS must not contain a closing style tag\n" if $css =~ m{</style}i;
    return qq{<style type="text/rcss">$css</style>};
}

sub source ($self, $name) {
    die "Document must be a local .rml filename\n"
        unless $name =~ /\A[A-Za-z0-9_-][A-Za-z0-9_.-]*\.rml\z/;
    my $rml = _read(File::Spec->catfile($self->{dir}, $name));
    # Catch incomplete saves; RmlUi itself may recover from other syntax errors.
    die "Expected a complete RML document: $name\n"
        unless $rml =~ m{\A\s*<rml(?:\s[^>]*)?>.*</rml>\s*\z}is
            && $rml =~ m{<body(?:\s[^>]*)?>.*</body>}is;
    # Inline local sheets to avoid RmlUi's cache of external stylesheets.
    $rml =~ s{<link\s+type\s*=\s*["']text/rcss["']\s+href\s*=\s*["']([^"']+)["']\s*/\s*>}{$self->_style($1)}egi;
    die "Use <link type=\"text/rcss\" href=\"name.rcss\"/> in $name\n"
        if $rml =~ /<link\b/i;
    my $url = File::Spec->catfile($self->{dir},
        '.pxde-reload-' . ++$self->{generation} . '.rml');
    return ($rml, $url);
}
1;
