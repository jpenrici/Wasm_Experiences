package WasmLab::Check;

# Environment checks, plus probing of C++ library features per toolchain.
#
# A feature counts as supported when a small program that uses it compiles and
# links with the toolchain. Results are cached in build/.probe/cache.json (keyed
# by toolchain, C++ standard and compiler version) and drive the "requires" key
# of experiment manifests. "check --probe" refreshes the cache.
use v5.36;
use File::Path qw(make_path);
use File::Spec;
use JSON::PP      ();
use WasmLab::Util qw(
  which run_command first_line read_file write_file
  heading say_ok say_fail say_warn say_info
);

# Probe status: 0 = unsupported, 1 = supported, 2 = supported but the
# feature-test macro is not defined (code guarded by #if takes its fallback).
my @FEATURE_ORDER = qw(format print ranges expected generator);

# Bump when a probe snippet changes: cached results from older snippets are ignored.
my $PROBE_REVISION = 2;

my %MACRO = (
    format    => '__cpp_lib_format',
    print     => '__cpp_lib_print',
    ranges    => '__cpp_lib_ranges',
    expected  => '__cpp_lib_expected',
    generator => '__cpp_lib_generator',
);

my %SNIPPET;
$SNIPPET{format} = <<'CPP';
#include <format>
#include <string>
int main() {
    std::string text = std::format("{} {}", 1, "x");
    return text.empty();
}
CPP
$SNIPPET{print} = <<'CPP';
#include <print>
int main() {
    std::println("{}", 1);
}
CPP
$SNIPPET{ranges} = <<'CPP';
#include <ranges>
#include <vector>
int main() {
    std::vector<int> values{1, 2, 3};
    auto view = values | std::views::transform([](int v) { return v * 2; })
                       | std::views::filter([](int v) { return v > 2; });
    int sum = 0;
    for (int v : view) sum += v;
    return sum == 0;
}
CPP
$SNIPPET{expected} = <<'CPP';
#include <expected>
int main() {
    std::expected<int, int> result{1};
    // and_then is one of the C++23 monadic operations (libstdc++ 13+, libc++ 17+).
    auto chained = result.and_then([](int value) { return std::expected<int, int>{value + 1}; });
    return chained.value_or(0) == 0;
}
CPP
$SNIPPET{generator} = <<'CPP';
#include <generator>
std::generator<int> numbers() { co_yield 1; }
int main() {
    for (int value : numbers()) (void)value;
}
CPP

my $CACHE;
my %ANNOUNCED;
my %VERSION_LINE;
my %STANDARD_LIBRARY;

sub known_features ()        { return @FEATURE_ORDER }
sub is_known_feature ($name) { return exists $MACRO{$name} }

sub tool_version ( $executable, $flag = '--version' ) {
    my $path = which($executable);
    return unless defined $path;
    my $result = run_command( [ $path, $flag ] );
    my $line =
      first_line( $result->{stdout} ) || first_line( $result->{stderr} );
    return ( $path, substr( $line, 0, 90 ) );
}

sub toolchain_version_line ( $config, $toolchain ) {
    return $VERSION_LINE{$toolchain} //= do {
        my ( undef, $line ) =
          tool_version( $config->toolchain($toolchain)->{version_tool} );
        $line // 'unknown';
    };
}

# ------------------------------------------------------------ standard library

# Extracts the library identity from preprocessor macro definitions ("-dM -E").
# Returns { name, major, version } or undef when no known library is found.
sub parse_standard_library ($macros) {
    if ( $macros =~ /^#define _LIBCPP_VERSION (\d+)/m ) {

        # libc++ encodes the version as MMmmpp (e.g. 190107 is 19.1.7).
        my $raw = $1;
        my ( $major, $minor, $patch ) =
          ( int( $raw / 10000 ), int( $raw / 100 ) % 100, $raw % 100 );
        return {
            name    => 'libc++',
            major   => $major,
            version => "$major.$minor.$patch"
        };
    }
    if ( $macros =~ /^#define _GLIBCXX_RELEASE (\d+)/m ) {
        return { name => 'libstdc++', major => $1 + 0, version => "$1" };
    }
    return undef;
}

# The C++ standard library a toolchain really uses (it may differ from the
# compiler's own version, e.g. Clang picks up whatever libc++ is installed).
sub standard_library ( $config, $toolchain ) {
    return $STANDARD_LIBRARY{$toolchain}
      if exists $STANDARD_LIBRARY{$toolchain};

    my $spec = $config->toolchain($toolchain);
    make_path( $config->probe_dir );
    my $source =
      File::Spec->catfile( $config->probe_dir, "$toolchain-stdlib.cpp" );
    write_file( $source, "#include <version>\n" );
    my $result = run_command(
        [
            $spec->{version_tool},
            '-std=c++' . $config->cxx_standard,
            @{ $spec->{probe_flags} // [] },
            '-dM', '-E', $source,
        ]
    );
    my $library =
      $result->{exit_code} == 0
      ? parse_standard_library( $result->{stdout} )
      : undef;
    return $STANDARD_LIBRARY{$toolchain} = $library;
}

sub standard_library_label ($library) {
    return $library ? "$library->{name} $library->{version}" : 'unknown';
}

# Warning text when the library does not match the compiler, otherwise ''.
# libc++ is only supported with the Clang release it ships with (and the next
# few), so a mismatch such as libc++ 22 with clang 19 is worth flagging.
sub standard_library_warning ( $toolchain, $compiler_line, $library ) {
    return ''
      unless $toolchain eq 'clang-libcxx'
      && $library
      && $library->{name} eq 'libc++';
    my ($clang_major) = $compiler_line =~ /clang version (\d+)/;
    return '' if !defined $clang_major || $clang_major == $library->{major};
    return
      sprintf
      'libc++ %d does not match clang %d; install the matching packages '
      . '(Debian: libc++-%d-dev libc++abi-%d-dev)',
      $library->{major}, $clang_major, $clang_major, $clang_major;
}

# ------------------------------------------------------------ probing

sub cache_path ($config) {
    return File::Spec->catfile( $config->probe_dir, 'cache.json' );
}

sub load_cache ($config) {
    return $CACHE if defined $CACHE;
    my $path = cache_path($config);
    my $data =
      -f $path ? eval { JSON::PP->new->decode( read_file($path) ) } : undef;
    return $CACHE = ( ref $data eq 'HASH' ) ? $data : {};
}

sub save_cache ($config) {
    make_path( $config->probe_dir );
    write_file( cache_path($config),
        JSON::PP->new->canonical->pretty->encode($CACHE) );
}

sub run_probe ( $config, $toolchain, $feature ) {
    my $spec = $config->toolchain($toolchain);
    make_path( $config->probe_dir );
    my $stem = File::Spec->catfile( $config->probe_dir, "$toolchain-$feature" );
    my $output   = $stem . ( $spec->{target} eq 'wasm' ? '.js' : '.bin' );
    my $compiler = $spec->{version_tool};
    my @flags =
      ( '-std=c++' . $config->cxx_standard, @{ $spec->{probe_flags} // [] } );

    # The very first Emscripten run may build its system libraries: allow time.
    write_file( "$stem.cpp", $SNIPPET{$feature} );
    my $built =
      run_command( [ $compiler, @flags, '-O0', "$stem.cpp", '-o', $output ],
        timeout => 900 );
    unlink grep { -e } $output, "$stem.wasm";
    return 0 if $built->{exit_code} != 0;

    write_file( "$stem.macro.cpp",
"#include <version>\n#ifndef $MACRO{$feature}\n#error missing\n#endif\nint main() {}\n"
    );
    my $macro =
      run_command( [ $compiler, @flags, '-fsyntax-only', "$stem.macro.cpp" ],
        timeout => 300 );
    return $macro->{exit_code} == 0 ? 1 : 2;
}

# Returns the (cached) probe status; option refresh => 1 probes again.
sub feature_status ( $config, $toolchain, $feature, %option ) {
    my $cache = load_cache($config);

# The library is part of the key: reinstalling libc++ must invalidate the results.
    my $key = join '|', "probe-r$PROBE_REVISION", $toolchain,
      $config->cxx_standard,
      toolchain_version_line( $config, $toolchain ),
      standard_library_label( standard_library( $config, $toolchain ) );
    my $entry = $cache->{$key} //= {};

    if ( $option{refresh} || !defined $entry->{$feature} ) {
        say_info(
            "probing C++ library features of $toolchain (results are cached)..."
        ) unless $ANNOUNCED{$toolchain}++;
        $entry->{$feature} = run_probe( $config, $toolchain, $feature );
        save_cache($config);
    }
    return $entry->{$feature};
}

# Names of the given features that the toolchain cannot use.
sub missing_features ( $config, $toolchain, @features ) {
    return grep { !feature_status( $config, $toolchain, $_ ) } @features;
}

sub print_feature_matrix ( $config, @toolchains ) {

 # Probe first (this may take a while and prints progress), then show the table.
    my %status;
    for my $feature (@FEATURE_ORDER) {
        $status{$feature}{$_} =
          feature_status( $config, $_, $feature, refresh => 1 )
          for @toolchains;
    }

    heading( 'C++' . $config->cxx_standard . ' library features' );
    my $width = 4;
    for my $name (@toolchains) {
        $width = length $name if length $name > $width;
    }
    my $row = sub ( $label, @cells ) {
        my $line = sprintf '%-10s %s', $label, join ' ',
          map { sprintf "%-${width}s", $_ } @cells;
        $line =~ s/\s+$//;
        return $line;
    };

    say_info( $row->( '', @toolchains ) );
    for my $feature (@FEATURE_ORDER) {
        my @cells =
          map { (qw(no yes yes*))[ $status{$feature}{$_} ] } @toolchains;
        say_info( $row->( $feature, @cells ) );
    }
    say_info('');
    say_info('yes  = a program using the feature compiles and links');
    say_info('yes* = same, but the feature-test macro is not defined');
}

# ------------------------------------------------------------ checks

sub check_cmake () {
    my ( $path, $line ) = tool_version('cmake');
    if ( !defined $path ) {
        say_fail( sprintf '%-13s not found (required)', 'cmake' );
        return 1;
    }
    my ( $major, $minor ) = ( $line // '' ) =~ /(\d+)\.(\d+)/;
    if ( !defined $major || $major * 100 + $minor < 320 ) {
        say_fail( sprintf '%-13s needs >= 3.20 (found: %s)', 'cmake', $line );
        return 1;
    }
    say_ok( sprintf '%-13s %s', 'cmake', $line );
    return 0;
}

sub check_optional ( $executable, $reason ) {
    my ( $path, $line ) = tool_version($executable);
    if ( defined $path ) {
        say_ok( sprintf '%-13s %s', $executable, $line );
    }
    else {
        say_warn( sprintf '%-13s not found (%s)', $executable, $reason );
    }
}

# Returns the number of blocking problems found.
sub run ( $config, %option ) {
    my $failures = 0;

    heading('Core tools');
    say_ok( sprintf '%-13s %s', 'perl', "$^V" );
    $failures += check_cmake();
    check_optional( 'ninja',
        'optional: faster builds; Makefiles are used otherwise' );
    check_optional( 'node', 'needed to run WebAssembly from the command line' );

    heading('Toolchains');
    my @available;
    for my $name ( $config->toolchain_names ) {
        my @problems = $config->toolchain_problems($name);
        if (@problems) {
            say_warn( sprintf '%-13s unavailable: %s',
                $name, join( '; ', @problems ) );
            next;
        }
        my $version = toolchain_version_line( $config, $name );
        my $library = standard_library( $config, $name );
        say_ok( sprintf '%-13s %s', $name, $version );
        say_info( 'standard library: ' . standard_library_label($library) );
        say_info( 'root: ' . $config->find_emscripten_root )
          if $name eq 'emscripten';
        if ( my $warning =
            standard_library_warning( $name, $version, $library ) )
        {
            say_warn("$name: $warning");
        }
        push @available, $name;
    }
    if ( !@available ) {
        say_fail('no toolchain available');
        $failures++;
    }

    print_feature_matrix( $config, @available ) if $option{probe} && @available;
    return $failures;
}

1;
