package WasmLab::Experiment;

# An experiment is any directory under the lab root holding an "experiment.conf"
# manifest: "key = value" lines, with "#" comment lines.
#
# Keys:
#   name          (required) unique id; also the CMake target and output name
#   description   one-line summary shown by "list"
#   targets       native, wasm                 (default: both)
#   skip          toolchains to skip, e.g. "clang"
#   driver        JS module (relative path) exporting run(module, log); needed by
#                 EMBIND builds, which have no main(). Run by tools/node/host.mjs
#                 under Node and by tools/web/index.html in the browser
#   requires      C++ library features the code needs, e.g. "format, print";
#                 toolchains that cannot compile them are skipped automatically
#                 (known features: see WasmLab::Check)
#   cxx_standard  overrides the lab-wide C++ standard
#   executable    output file name             (default: name)
#   compare       yes|no                       (default: yes)
#   env_prefix    lines starting with it are ignored when comparing (default: [env])
#   timeout       seconds allowed per run      (default: 30)
use v5.36;
use File::Basename qw(dirname);
use File::Find     ();
use File::Spec;
use WasmLab::Check;
use WasmLab::Util qw(read_file);

my %KNOWN_KEYS = map { $_ => 1 }
  qw(name description targets skip requires driver cxx_standard executable compare env_prefix timeout);
my %KNOWN_TARGETS = ( native => 1, wasm => 1 );

for my $field (
    qw(name dir relpath description targets skip requires driver cxx_standard executable env_prefix timeout compare)
  )
{
    no strict 'refs';
    *{$field} = sub ($self) { return $self->{$field} };
}

sub parse_manifest ($path) {
    my %data;
    my $line_number = 0;
    for my $line ( split /\n/, read_file($path) ) {
        $line_number++;
        $line         =~ s/\r$//;
        next if $line =~ /^\s*(?:#.*)?$/;
        $line         =~ /^\s*([A-Za-z_][\w-]*)\s*=\s*(.*?)\s*$/
          or die "$path:$line_number: expected 'key = value'\n";
        my ( $key, $value ) = ( lc $1, $2 );
        die "$path:$line_number: unknown key '$key'\n" unless $KNOWN_KEYS{$key};
        $data{$key} = $value;
    }
    return %data;
}

sub split_list ($value) {
    return grep { length } split /\s*,\s*/, ( $value // '' );
}

sub from_manifest ( $class, $manifest_path, $lab_root ) {
    my %data = parse_manifest($manifest_path);
    my $name = $data{name}
      // die "$manifest_path: missing required key 'name'\n";
    die
"$manifest_path: invalid name '$name' (use letters, digits, '_', '.', '-')\n"
      unless $name =~ /^[A-Za-z0-9_.-]+$/;

    my @targets = split_list( $data{targets} // 'native, wasm' );
    for my $target (@targets) {
        die "$manifest_path: unknown target '$target'\n"
          unless $KNOWN_TARGETS{$target};
    }

    my @requires = map { lc } split_list( $data{requires} );
    for my $feature (@requires) {
        next if WasmLab::Check::is_known_feature($feature);
        die "$manifest_path: unknown feature '$feature' in 'requires' (known: "
          . join( ', ', WasmLab::Check::known_features() ) . ")\n";
    }

    my $directory = dirname($manifest_path);
    die "$manifest_path: driver '$data{driver}' not found\n"
      if defined $data{driver}
      && !-f File::Spec->catfile( $directory, $data{driver} );
    return bless {
        name         => $name,
        dir          => $directory,
        relpath      => File::Spec->abs2rel( $directory, $lab_root ),
        description  => $data{description} // '',
        targets      => \@targets,
        skip         => [ split_list( $data{skip} ) ],
        requires     => \@requires,
        driver       => $data{driver},
        cxx_standard => $data{cxx_standard},
        executable   => $data{executable} // $name,
        env_prefix   => $data{env_prefix} // '[env]',
        timeout      => $data{timeout}    // 30,
        compare      =>
          ( ( $data{compare} // 'yes' ) =~ /^(?:yes|true|1)$/i ? 1 : 0 ),
    }, $class;
}

# Finds every experiment below the lab root (build/ and tools/ are skipped).
sub discover ( $class, $lab_root ) {
    my @manifests;
    File::Find::find(
        {
            preprocess => sub {
                return grep {
                    $_ ne '.git'
                      && !( $File::Find::dir eq $lab_root
                        && /^(?:build|tools)$/ )
                } @_;
            },
            wanted => sub {
                push @manifests, $File::Find::name if $_ eq 'experiment.conf';
            },
        },
        $lab_root
    );

    my ( @experiments, %seen );
    for my $manifest ( sort @manifests ) {
        my $experiment = $class->from_manifest( $manifest, $lab_root );
        die "duplicate experiment name '"
          . $experiment->name
          . "' ($manifest)\n"
          if $seen{ lc $experiment->name }++;
        push @experiments, $experiment;
    }
    return sort { $a->relpath cmp $b->relpath } @experiments;
}

# Selectors: "all", an experiment name, a relative path, or a category (directory).
sub select_experiments ( $class, $all, @selectors ) {
    return @$all if !@selectors || grep { lc($_) eq 'all' } @selectors;

    my ( @picked, %seen );
    for my $selector (@selectors) {
        ( my $path = lc $selector ) =~ s{/+$}{};
        my @hits = grep {
                 lc( $_->name ) eq lc($selector)
              || lc( $_->relpath ) eq $path
              || index( lc( $_->relpath ), "$path/" ) == 0
        } @$all;

        # Fallback: an unambiguous name prefix, e.g. "Sample_01".
        @hits = grep { index( lc( $_->name ), lc($selector) ) == 0 } @$all
          unless @hits;
        die "no experiment matches '$selector' (try: ./run.pl list)\n"
          unless @hits;
        for my $hit (@hits) {
            push @picked, $hit unless $seen{ $hit->name }++;
        }
    }
    return @picked;
}

sub driver_path ($self) {
    return
      defined $self->{driver}
      ? File::Spec->catfile( $self->{dir}, $self->{driver} )
      : undef;
}

# Toolchains that make sense for this experiment (by target, minus "skip").
sub applicable_toolchains ( $self, $config ) {
    my %wanted  = map { $_ => 1 } @{ $self->{targets} };
    my %skipped = map { $_ => 1 } @{ $self->{skip} };
    return
      grep { $wanted{ $config->toolchain($_)->{target} } && !$skipped{$_} }
      $config->toolchain_names;
}

1;
