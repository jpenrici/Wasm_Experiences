package WasmLab::Config;

# Lab-wide settings, paths and the toolchain registry.
use v5.36;
use Cwd            qw(abs_path);
use File::Basename qw(dirname);
use File::Path     qw(make_path);
use File::Spec;
use WasmLab::Util qw(which run_command first_line write_file);

my @TOOLCHAIN_ORDER = qw(gcc clang clang-libcxx emscripten);

# "target" links a toolchain to the "targets" key of experiment manifests.
# "probe_flags" are extra compiler flags used when probing C++ library features.
my %TOOLCHAINS = (
    gcc => {
        target       => 'native',
        cmake_file   => 'native-gcc.cmake',
        tools        => [qw(gcc g++)],
        version_tool => 'g++',
    },
    clang => {
        target       => 'native',
        cmake_file   => 'native-clang.cmake',
        tools        => [qw(clang clang++)],
        version_tool => 'clang++',
    },
    'clang-libcxx' => {
        target       => 'native',
        cmake_file   => 'native-clang-libcxx.cmake',
        tools        => [qw(clang clang++)],
        version_tool => 'clang++',
        probe_flags  => ['-stdlib=libc++'],
    },
    emscripten => {
        target       => 'wasm',
        cmake_file   => 'emscripten.cmake',
        tools        => [qw(emcc em++)],
        version_tool => 'em++',
    },
);

sub new ( $class, %argument ) {
    my $root = abs_path( $argument{root} ) // die "invalid lab root\n";
    return bless {
        root         => $root,
        cxx_standard => $argument{cxx_standard} // 23,
        build_type   => $argument{build_type}   // 'Release',
    }, $class;
}

sub root         ($self) { return $self->{root} }
sub cxx_standard ($self) { return $self->{cxx_standard} }
sub build_type   ($self) { return $self->{build_type} }
sub tools_dir ($self) { return File::Spec->catdir( $self->{root},    'tools' ) }
sub web_dir   ($self) { return File::Spec->catdir( $self->tools_dir, 'web' ) }
sub build_root ($self) { return File::Spec->catdir( $self->{root}, 'build' ) }

sub probe_dir ($self) {
    return File::Spec->catdir( $self->build_root, '.probe' );
}

sub node_host ($self) {
    return File::Spec->catfile( $self->tools_dir, 'node', 'host.mjs' );
}

sub toolchain_names ($self) { return @TOOLCHAIN_ORDER }

sub toolchain ( $self, $name ) {
    return $TOOLCHAINS{$name} // die "unknown toolchain '$name'\n";
}

sub toolchain_file ( $self, $name ) {
    return File::Spec->catfile( $self->tools_dir, 'cmake',
        $self->toolchain($name)->{cmake_file} );
}

# Lists why a toolchain cannot be used; an empty list means it is available.
sub toolchain_problems ( $self, $name ) {
    my $spec     = $self->toolchain($name);
    my @problems = map { "'$_' not found in PATH" }
      grep { !defined which($_) } @{ $spec->{tools} };
    if ( $name eq 'emscripten' && !defined $self->find_emscripten_root ) {
        push @problems,
          'Emscripten CMake platform module not found (set EMSCRIPTEN_ROOT)';
    }
    if ( $name eq 'clang-libcxx' && !@problems && !$self->libcxx_usable ) {
        push @problems,
'libc++ is not usable with clang++ (Debian: apt install libc++-dev libc++abi-dev)';
    }
    return @problems;
}

sub is_toolchain_available ( $self, $name ) {
    return scalar( $self->toolchain_problems($name) ) == 0;
}

# True when clang++ can compile and link a trivial program against libc++.
sub libcxx_usable ($self) {
    return $self->{libcxx_usable} if exists $self->{libcxx_usable};

    make_path( $self->probe_dir );
    my $source = File::Spec->catfile( $self->probe_dir, 'libcxx.cpp' );
    my $binary = File::Spec->catfile( $self->probe_dir, 'libcxx.bin' );
    write_file( $source,
"#include <vector>\nint main() { std::vector<int> v{1}; return v.empty(); }\n"
    );
    my $result =
      run_command( [ 'clang++', '-stdlib=libc++', $source, '-o', $binary ] );
    unlink $binary;
    return $self->{libcxx_usable} = ( $result->{exit_code} == 0 );
}

# Locates the Emscripten root (the directory holding cmake/Modules/Platform).
sub find_emscripten_root ($self) {
    return $self->{emscripten_root} if exists $self->{emscripten_root};

    my @candidates;
    push @candidates, $ENV{EMSCRIPTEN_ROOT} if $ENV{EMSCRIPTEN_ROOT};
    if ( defined which('em-config') ) {
        my $result = run_command( [ 'em-config', 'EMSCRIPTEN_ROOT' ] );
        push @candidates, first_line( $result->{stdout} )
          if $result->{exit_code} == 0;
    }
    if ( defined( my $compiler = which('em++') ) ) {
        my $real = abs_path($compiler);
        push @candidates, dirname($real) if defined $real;
    }
    push @candidates, "$ENV{EMSDK}/upstream/emscripten" if $ENV{EMSDK};
    push @candidates, '/usr/share/emscripten';

    for my $candidate ( grep { defined && length } @candidates ) {
        if ( -f "$candidate/cmake/Modules/Platform/Emscripten.cmake" ) {
            return $self->{emscripten_root} = $candidate;
        }
    }
    return $self->{emscripten_root} = undef;
}

1;
