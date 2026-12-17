#!/usr/bin/env perl
# Entry point of the Wasm lab: discovers experiments and drives CMake builds, executions and native-vs-comparisons.

use v5.36;
use FindBin;
use lib "$FindBin::RealBin/tools/lib";
use File::Path   qw(remove_tree);
use Getopt::Long qw(GetOptionsFromArray);

use WasmLab::Build;
use WasmLab::Compare;
use WasmLab::Config;
use WasmLab::Check;
use WasmLab::Experiment;
use WasmLab::Runner;
use WasmLab::Server;
use WasmLab::Util
  qw(first_line tail_lines heading say_ok say_fail say_warn say_skip say_info);

my %COMMANDS = (
    check   => \&command_check,
    list    => \&command_list,
    build   => \&command_build,
    run     => \&command_run,
    compare => \&command_compare,
    serve   => \&command_serve,
    clean   => \&command_clean,
);

exit main(@ARGS);

# ---------------------------------------------------------------- helper

sub usage ($status) {
    my $text = <<'USAGE';
Usage: ./run.pl <command> [options] [experiment ...]

Commands:
  check [--probe]    Check the environment (--probe: C++ library feature matrix)
  list               List discovered experiments
  build              Configure and build experiments
  run                Build, then run (WebAssembly runs through Node)
  compare            Build, run and compare outputs across toolchains
  serve              Serve Emscripten builds to the browser
  clean              Remove build output (everything when no experiment is given)

Experiments: a name, a path (Basic/Sample_01), a category (Basic) or "all" (default).

Options:
  -t, --toolchain NAME   gcc, clang or emscripten (repeat or comma separate)
      --build-type TYPE  CMake build type (default: Release)
      --std N            C++ standard (default: 23)
  -v, --verbose          Show tool output while building
      --no-build         (run, compare) reuse existing artifacts
      --host H --port P  (serve) listen address (default: 127.0.0.1:8080)
USAGE
    print { $status ? \*STDERR : \*STDOUT } $text;
    return $status;
}

# ---------------------------------------------------------------- main

sub main(@args) {

    my $name = shift(@args) // 'help';
    return usage(0) if $name =~ /^(?:help|-h|--help)$/;

    my $handler = $COMMANDS{$name};
    if ( !$handler ) {
        warn "unknown command '$name'\n";
        return usage(2);
    }

    my %option;
    GetOptionsFromArray(
        \@args,   \%option,    'toolchain|t=@', 'build-type=s',
        'std=i',  'verbose|v', 'no-build',      'probe',
        'host=s', 'port=i'
    ) or return 2;

    my $config = WasmLab::Config->new(
        root         => $FindBin::RealBin,
        cxx_standard => $option{std},
        build_type   => $option{'build-type'}
    );

    my $status = eval { $handler->( $config, \%option, @args ) };
    if ($@) {
        print STDERR "error: $@";
        return 2;
    }

    return $status;
}

