#!/usr/bin/env perl
# Entry point of the Wasm lab: discovers experiments and drives CMake builds,
# executions and native-vs-Wasm comparisons.
use v5.36;
$| = 1;   # keep stdout and stderr in order when both go to the same stream
use FindBin;
use lib "$FindBin::RealBin/tools/lib";
use File::Path qw(remove_tree);
use Getopt::Long qw(GetOptionsFromArray);

use WasmLab::Build;
use WasmLab::Check;
use WasmLab::Compare;
use WasmLab::Config;
use WasmLab::Experiment;
use WasmLab::Runner;
use WasmLab::Server;
use WasmLab::Util qw(first_line tail_lines heading say_ok say_fail say_warn say_skip say_info);

my %COMMANDS = (
    check   => \&command_check,
    list    => \&command_list,
    build   => \&command_build,
    run     => \&command_run,
    compare => \&command_compare,
    serve   => \&command_serve,
    clean   => \&command_clean,
);

exit main(@ARGV);

sub usage ($status) {
    my $text = <<'USAGE';
Usage: ./run.pl <command> [options] [experiment ...]

Commands:
  check [--probe]    Check the environment (--probe: re-probe C++ library features)
  list               List discovered experiments
  build              Configure and build experiments
  run                Build, then run (WebAssembly runs through Node)
  compare            Build, run and compare outputs across toolchains
  serve              Serve Emscripten builds to the browser
  clean              Remove build output (everything when no experiment is given)

Experiments: a name, a path (Basic/Sample_01), a category (Basic) or "all" (default).

Options:
  -t, --toolchain NAME   gcc, clang, clang-libcxx or emscripten (repeat or comma separated)
      --build-type TYPE  CMake build type (default: Release)
      --std N            C++ standard (default: 23)
  -v, --verbose          Show tool output while building
      --no-build         (run, compare) reuse existing artifacts
      --host H --port P  (serve) listen address (default: 127.0.0.1:8080)
USAGE
    print { $status ? \*STDERR : \*STDOUT } $text;
    return $status;
}

sub main (@arguments) {
    my $name = shift(@arguments) // 'help';
    return usage(0) if $name =~ /^(?:help|-h|--help)$/;
    my $handler = $COMMANDS{$name};
    if (!$handler) {
        warn "unknown command '$name'\n";
        return usage(2);
    }

    my %option;
    GetOptionsFromArray(
        \@arguments, \%option,
        'toolchain|t=s@', 'build-type=s', 'std=i', 'verbose|v', 'no-build', 'probe', 'host=s', 'port=i',
    ) or return 2;

    my $config = WasmLab::Config->new(
        root => $FindBin::RealBin, cxx_standard => $option{std}, build_type => $option{'build-type'},
    );
    my $status = eval { $handler->($config, \%option, @arguments) };
    if ($@) {
        print STDERR "error: $@";
        return 2;
    }
    return $status;
}

# ---------------------------------------------------------------- planning

sub load_experiments ($config, @selectors) {
    my @all = WasmLab::Experiment->discover($config->root);
    die "no experiments found under " . $config->root . "\n" unless @all;
    return WasmLab::Experiment->select_experiments(\@all, @selectors);
}

# Explicit -t values must be usable; without -t every available toolchain is used.
sub resolve_toolchains ($config, $option) {
    my @requested = map { split /,/ } @{ $option->{toolchain} // [] };
    my @known     = $config->toolchain_names;
    if (@requested) {
        for my $name (@requested) {
            die "unknown toolchain '$name' (known: @known)\n" unless grep { $_ eq $name } @known;
            my @problems = $config->toolchain_problems($name);
            die "toolchain '$name' is not available: " . join('; ', @problems) . "\n" if @problems;
        }
        return @requested;
    }
    return grep { $config->is_toolchain_available($_) } @known;
}

# One entry per experiment: { experiment, toolchains => [ ... ] }.
sub plan_jobs ($config, $option, @selectors) {
    my @experiments = load_experiments($config, @selectors);
    my %active      = map { $_ => 1 } resolve_toolchains($config, $option);
    my @plan;
    for my $experiment (@experiments) {
        my @toolchains;
        for my $toolchain (grep { $active{$_} } $experiment->applicable_toolchains($config)) {
            # "requires" in the manifest: skip toolchains that lack a needed feature.
            my @missing = WasmLab::Check::missing_features($config, $toolchain, @{ $experiment->requires });
            if (@missing) {
                say_skip(sprintf '%s [%s]: unsupported feature(s): %s',
                    $experiment->name, $toolchain, join(', ', @missing));
                next;
            }
            push @toolchains, $toolchain;
        }
        push @plan, { experiment => $experiment, toolchains => \@toolchains } if @toolchains;
    }
    warn "nothing to do: no matching experiment/toolchain combination\n" unless @plan;
    return @plan;
}

sub ensure_built ($config, $option, $experiment, $toolchain) {
    return 1 if $option->{'no-build'};
    return WasmLab::Build::build($config, $experiment, $toolchain, verbose => $option->{verbose});
}

# ---------------------------------------------------------------- commands

sub command_check ($config, $option, @unused) {
    my $failures = WasmLab::Check::run($config, probe => $option->{probe});
    return $failures ? 1 : 0;
}

sub command_list ($config, $option, @selectors) {
    my @rows = map {
        [
            $_->name,
            join(',', $_->applicable_toolchains($config)) || '-',
            join(',', @{ $_->requires }) || '-',
            $_->relpath,
            $_->description,
        ]
    } load_experiments($config, @selectors);
    unshift @rows, [ 'NAME', 'TOOLCHAINS', 'REQUIRES', 'PATH', 'DESCRIPTION' ];

    my @width = (0) x 4;
    for my $row (@rows) {
        for my $column (0 .. 3) {
            $width[$column] = length $row->[$column] if length $row->[$column] > $width[$column];
        }
    }
    say sprintf("%-$width[0]s  %-$width[1]s  %-$width[2]s  %-$width[3]s  %s", @$_) for @rows;
    return 0;
}

sub command_build ($config, $option, @selectors) {
    my @plan = plan_jobs($config, $option, @selectors) or return 1;
    heading(sprintf 'Build (%s, C++%s)', $config->build_type, $config->cxx_standard);
    my $failures = 0;
    for my $item (@plan) {
        for my $toolchain (@{ $item->{toolchains} }) {
            $failures++ unless ensure_built($config, { verbose => $option->{verbose} }, $item->{experiment}, $toolchain);
        }
    }
    return $failures ? 1 : 0;
}

sub command_run ($config, $option, @selectors) {
    my @plan = plan_jobs($config, $option, @selectors) or return 1;
    my $failures = 0;
    for my $item (@plan) {
        my $experiment = $item->{experiment};
        for my $toolchain (@{ $item->{toolchains} }) {
            heading($experiment->name . " [$toolchain]");
            if (!ensure_built($config, $option, $experiment, $toolchain)) {
                $failures++;
                next;
            }
            my $result = WasmLab::Runner::run_artifact($config, $experiment, $toolchain);
            print $result->{stdout};
            print STDERR $result->{stderr} if length $result->{stderr};
            if ($result->{exit_code} != 0) {
                $failures++;
                say_fail("exit $result->{exit_code}" . ($result->{timed_out} ? ' (timed out)' : ''));
            } elsif ($result->{stdout} !~ /\S/) {
                # Exit 0 with no output usually means nothing ran (missing main() or driver).
                say_warn(sprintf 'exit 0 (%.2fs) but stdout is empty: the experiment printed nothing',
                    $result->{seconds});
            } else {
                say_ok(sprintf 'exit 0 (%.2fs)', $result->{seconds});
            }
        }
    }
    return $failures ? 1 : 0;
}

sub command_compare ($config, $option, @selectors) {
    my @plan = plan_jobs($config, $option, @selectors) or return 1;
    my ($failures, $compared) = (0, 0);

    for my $item (@plan) {
        my $experiment = $item->{experiment};
        heading('Compare: ' . $experiment->name);
        if (!$experiment->compare) {
            say_skip('comparison disabled in the manifest');
            next;
        }
        my @toolchains = @{ $item->{toolchains} };
        if (@toolchains < 2) {
            say_skip('needs at least two toolchains (selected: ' . join(', ', @toolchains) . ')');
            next;
        }

        my (%result, @succeeded);
        for my $toolchain (@toolchains) {
            if (!ensure_built($config, $option, $experiment, $toolchain)) {
                $failures++;
                next;
            }
            my $run = WasmLab::Runner::run_artifact($config, $experiment, $toolchain);
            if ($run->{exit_code} != 0) {
                say_fail("$toolchain exited with code $run->{exit_code}");
                say_info($_) for tail_lines($run->{stderr}, 10);
                $failures++;
                next;
            }
            $result{$toolchain} = $run;
            push @succeeded, $toolchain;
        }
        if (@succeeded < 2) {
            say_warn('fewer than two successful runs; nothing to compare');
            next;
        }

        my $reference = shift @succeeded;
        for my $toolchain (@succeeded) {
            $compared++;
            my $outcome = WasmLab::Compare::compare_outputs(
                $result{$reference}{stdout}, $result{$toolchain}{stdout}, $experiment->env_prefix,
            );
            if ($outcome->{equal} && $outcome->{lines} == 0) {
                # Two empty outputs always "match"; that proves nothing ran.
                $failures++;
                say_fail("$reference == $toolchain, but there are 0 comparable lines "
                    . '(empty output, or only [env] lines)');
                next;
            }
            if ($outcome->{equal}) {
                say_ok("$reference == $toolchain ($outcome->{lines} comparable lines)");
                next;
            }
            $failures++;
            my @differences = @{ $outcome->{differences} };
            say_fail(sprintf '%s != %s (%d differing lines)', $reference, $toolchain, scalar @differences);
            for my $difference (@differences[ 0 .. ($#differences < 4 ? $#differences : 4) ]) {
                say_info("line $difference->{line}:");
                say_info("  $reference: " . ($difference->{expected} // '<missing>'));
                say_info("  $toolchain: " . ($difference->{actual}   // '<missing>'));
            }
        }
    }

    heading('Summary');
    if ($failures) {
        say_fail("$failures problem(s) found");
    } else {
        say_ok("$compared comparison(s) passed");
    }
    return $failures ? 1 : 0;
}

sub command_serve ($config, $option, @unused) {
    WasmLab::Server::serve($config, host => $option->{host}, port => $option->{port});
    return 0;
}

sub command_clean ($config, $option, @selectors) {
    if (!@selectors) {
        remove_tree($config->build_root);
        say_ok('removed ' . $config->build_root);
        return 0;
    }
    for my $experiment (load_experiments($config, @selectors)) {
        for my $toolchain ($config->toolchain_names) {
            my $directory = WasmLab::Build::build_dir($config, $experiment, $toolchain);
            next unless -d $directory;
            remove_tree($directory);
            say_ok("removed $directory");
        }
    }
    return 0;
}
