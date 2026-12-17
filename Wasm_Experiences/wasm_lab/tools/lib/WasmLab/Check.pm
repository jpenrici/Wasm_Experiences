# Environment checks: core tools, toolchains and (optionally) a probe of
# C++ standard library features per toolchain.

package WasmLab::Check;

use v5.36;
use File::Path qw(make_path);
use File::Spec;
use WasmLab::Util
  qw(which run_command first_line write_file heading say_ok say_fail say_warn say_info);

my @FEATURES = (
    [ format    => '__cpp_lib_format' ],
    [ print     => '__cpp_lib_print' ],
    [ ranges    => '__cpp_lib_ranges' ],
    [ expected  => '__cpp_lib_expected' ],
    [ generator => '__cpp_lib_generator' ],
);

sub tool_version ( $executable, $flag = '--version' ) {
    my $path = which($executable);
    return unless defined $path;
    my $result = run_command( [ $path, $flag ] );
    my $line =
      first_line( $result->{stdout} ) || first_line( $result->{stderr} );
    return ( $path, substr( $line, 0, 90 ) );
}

sub check_cmake () {
    my ( $path, $line ) = tool_version('cmake');
    if ( !defined $path ) {
        say_fail( sprintf '%-12s not found (required)', 'cmake' );
        return 1;
    }
    my ( $major, $minor ) = ( $line // '' ) =~ /(\d+)\.(\d+)/;
    if ( !defined $major || $major * 100 + $minor < 320 ) {
        say_fail( sprintf '%-12s needs >= 3.20 (found: %s)', 'cmake', $line );
        return 1;
    }
    say_ok( sprintf '%-12s %s', 'cmake', $line );
    return 0;
}

sub check_optional ( $executable, $reason ) {
    my ( $path, $line ) = tool_version($executable);
    if ( defined $path ) {
        say_ok( sprintf '%-12s %s', $executable, $line );
    }
    else {
        say_warn( sprintf '%-12s not found (%s)', $executable, $reason );
    }
}

sub probe_feature ( $config, $toolchain, $macro ) {
    my $directory = File::Spec->catdir( $config->build_root, '.probe' );
    make_path($directory);
    my $source = File::Spec->catfile( $directory, "$macro.cpp" );
    write_file( $source,
"#include <version>\n#ifndef $macro\n#error missing $macro\n#endif\nint main() {}\n"
    );
    my $compiler = $config->toolchain($toolchain)->{version_tool};
    my $result   = run_command(
        [
            $compiler,       '-std=c++' . $config->cxx_standard,
            '-fsyntax-only', $source
        ],
    );
    return $result->{exit_code} == 0;
}

sub print_feature_matrix ( $config, @toolchains ) {
    heading( 'C++' . $config->cxx_standard . ' library features' );
    say_info( sprintf '%-10s %s',
        '', join ' ', map { sprintf '%-11s', $_ } @toolchains );
    for my $feature (@FEATURES) {
        my ( $label, $macro ) = @$feature;
        my @cells = map { probe_feature( $config, $_, $macro ) ? 'yes' : 'no' }
          @toolchains;
        say_info( sprintf '%-10s %s',
            $label, join ' ', map { sprintf '%-11s', $_ } @cells );
    }
}

# Returns the number of blocking problems found.
sub run ( $config, %option ) {
    my $failures = 0;

    heading('Core tools');
    say_ok( sprintf '%-12s %s', 'perl', "$^V" );
    $failures += check_cmake();
    check_optional( 'ninja',
        'optional: faster builds; Makefiles are used otherwise' );
    check_optional( 'node', 'needed to run WebAssembly from the command line' );

    heading('Toolchains');
    my @available;
    for my $name ( $config->toolchain_names ) {
        my @problems = $config->toolchain_problems($name);
        if (@problems) {
            say_warn( sprintf '%-12s unavailable: %s',
                $name, join( '; ', @problems ) );
            next;
        }
        my ( undef, $version ) =
          tool_version( $config->toolchain($name)->{version_tool} );
        say_ok( sprintf '%-12s %s', $name, $version // 'version unknown' );
        say_info( 'root: ' . $config->find_emscripten_root )
          if $name eq 'emscripten';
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
