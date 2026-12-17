# Configures and builds one experiment with one toolchain. Each (experiment,
# toolchain) pair owns a CMake build tree: build/<toolchain>/<experiment>.

package WasmLab::Build;

use v5.36;
use File::Path qw(make_path);
use File::Spec;
use Time::HiRes   qw(time);
use WasmLab::Util qw(which run_command tail_lines say_ok say_fail say_info);

sub build_dir ( $config, $experiment, $toolchain ) {
    return File::Spec->catdir( $config->build_root, $toolchain,
        $experiment->name );
}

# Executables land in <build_dir>/bin (see tools/cmake/WasmLab.cmake).
sub artifact_path ( $config, $experiment, $toolchain ) {
    my $suffix =
      $config->toolchain($toolchain)->{target} eq 'wasm' ? '.js' : '';
    return File::Spec->catfile(
        build_dir( $config, $experiment, $toolchain ),
        'bin', $experiment->executable . $suffix,
    );
}

# Returns 1 on success, 0 on failure.
sub build ( $config, $experiment, $toolchain, %option ) {
    my $directory = build_dir( $config, $experiment, $toolchain );
    make_path($directory);

    my %environment;
    if ( $config->toolchain($toolchain)->{target} eq 'wasm' ) {

       # Read by tools/cmake/emscripten.cmake (env vars also reach try_compile).
        $environment{WASM_LAB_EMSCRIPTEN_ROOT} = $config->find_emscripten_root
          // '';
    }

    my $standard  = $experiment->cxx_standard // $config->cxx_standard;
    my @configure = (
        'cmake',
        '-S',
        $experiment->dir,
        '-B',
        $directory,
        '-DCMAKE_BUILD_TYPE=' . $config->build_type,
        '-DCMAKE_TOOLCHAIN_FILE=' . $config->toolchain_file($toolchain),
        '-DCMAKE_EXPORT_COMPILE_COMMANDS=ON',
        '-DWASM_LAB_TOOLS_DIR=' . $config->tools_dir,
        '-DWASM_LAB_TOOLCHAIN=' . $toolchain,
        '-DWASM_LAB_CXX_STANDARD=' . $standard,
    );

    # The generator can only be chosen when the tree is first created.
    push @configure, '-G', 'Ninja'
      if !-f "$directory/CMakeCache.txt" && defined which('ninja');
    my @compile = ( 'cmake', '--build', $directory, '--parallel' );

    my $label   = sprintf '%s [%s]', $experiment->name, $toolchain;
    my $started = time;
    for my $step ( [ configure => \@configure ], [ build => \@compile ] ) {
        my ( $step_name, $command ) = @$step;
        my $result = run_command(
            $command,
            env => \%environment,
            tee => $option{verbose}
        );
        next if $result->{exit_code} == 0;

        say_fail("$label $step_name failed (exit $result->{exit_code})");
        if ( !$option{verbose} ) {
            say_info($_)
              for tail_lines( $result->{stdout} . $result->{stderr}, 25 );
        }
        return 0;
    }
    say_ok( sprintf '%s built (%.1fs)', $label, time - $started );
    return 1;
}

1;
