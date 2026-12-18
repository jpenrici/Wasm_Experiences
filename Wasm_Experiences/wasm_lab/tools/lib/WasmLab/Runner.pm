package WasmLab::Runner;

# Executes a built artifact: natively, or through Node for WebAssembly.
use v5.36;
use File::Basename qw(dirname);
use WasmLab::Build;
use WasmLab::Util qw(which run_command);

sub failure ($message) {
    return {
        exit_code => 127,
        stdout    => '',
        stderr    => "$message\n",
        seconds   => 0,
        timed_out => 0
    };
}

sub run_artifact ( $config, $experiment, $toolchain, %option ) {
    my $artifact =
      WasmLab::Build::artifact_path( $config, $experiment, $toolchain );
    return failure("artifact not found: $artifact (build it first)")
      unless -f $artifact;

    my @command = ($artifact);
    if ( $config->toolchain($toolchain)->{target} eq 'wasm' ) {
        my $node = which('node');
        return failure(
"'node' not found in PATH; cannot run WebAssembly from the command line"
        ) unless defined $node;
        my $driver = $experiment->driver_path;
        @command =
          defined $driver
          ? ( $node, $config->node_host, $artifact, $driver )
          : ( $node, $artifact );
    }
    push @command, @{ $option{arguments} // [] };

    return run_command(
        \@command,
        cwd     => dirname($artifact),
        timeout => $experiment->timeout
    );
}

1;
