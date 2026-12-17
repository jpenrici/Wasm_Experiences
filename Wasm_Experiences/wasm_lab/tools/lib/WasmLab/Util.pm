# Small shared helpers: process execution, PATH lookup, file I/O, console output.

package WasmLab::Util;

use v5.36;
use Exporter 'import';
use Cwd qw(getcwd);
use File::Spec;
use IO::Select;
use IPC::Open3;
use Symbol      qw(gensym);
use Time::HiRes qw(time);

our @EXPORT_OK = qw(
  which run_command first_line tail_lines read_file write_file
  colorize heading say_ok say_fail say_warn say_skip say_info
);

my $USE_COLOR = ( -t STDOUT ) && !defined $ENV{NO_COLOR};
my %ANSI =
  ( red => 31, green => 32, yellow => 33, cyan => 36, bold => 1, dim => 2 );

sub colorize ( $color, $text ) {
    return $text unless $USE_COLOR;
    return "\e[$ANSI{$color}m$text\e[0m";
}

sub heading  ($text) { say ''; say colorize( 'bold', "== $text ==" ); }
sub say_ok   ($text) { say colorize( 'green',  '[ OK ] ' ) . $text; }
sub say_fail ($text) { say colorize( 'red',    '[FAIL] ' ) . $text; }
sub say_warn ($text) { say colorize( 'yellow', '[WARN] ' ) . $text; }
sub say_skip ($text) { say colorize( 'dim',    '[SKIP] ' ) . $text; }
sub say_info ($text) { say '       ' . $text; }

# Returns the full path of an executable found in PATH, or undef.
sub which ($program) {
    if ( $program =~ m{/} ) {
        return ( -f $program && -x _ ) ? $program : undef;
    }
    for my $directory ( File::Spec->path ) {
        my $candidate = File::Spec->catfile( $directory, $program );
        return $candidate if -f $candidate && -x _;
    }
    return undef;
}

sub first_line ($text) {
    return '' unless defined $text;
    my ($line) = split /\r?\n/, $text, 2;
    return $line // '';
}

sub tail_lines ( $text, $count ) {
    my @lines = split /\n/, $text;
    @lines = @lines[ -$count .. -1 ] if @lines > $count;
    return @lines;
}

sub read_file ($path) {
    open my $handle, '<:raw', $path or die "cannot read $path: $!\n";
    local $/;
    my $content = <$handle>;
    close $handle;
    return $content;
}

sub write_file ( $path, $content ) {
    open my $handle, '>:raw', $path or die "cannot write $path: $!\n";
    print {$handle} $content;
    close $handle or die "cannot close $path: $!\n";
}

# Runs a command (array ref) and captures stdout/stderr separately.
# Options: cwd, env (hash ref), timeout (seconds), tee (echo output live).
# Returns { exit_code, stdout, stderr, seconds, timed_out }.
sub run_command ( $command, %option ) {
    my $started      = time;
    my $previous_cwd = getcwd();
    if ( defined $option{cwd} ) {
        chdir $option{cwd} or die "cannot chdir to $option{cwd}: $!\n";
    }

    my @argv = @$command;

    # A lone argument would be word-split by exec; "env" avoids that.
    unshift @argv, '/usr/bin/env' if @argv == 1;

    my $environment = $option{env} // {};
    local @ENV{ keys %$environment } = values %$environment;

    my ( $child_in, $child_out );
    my $child_err = gensym;
    my $pid       = eval { open3( $child_in, $child_out, $child_err, @argv ) };
    my $spawn_error = $@;
    chdir $previous_cwd;
    if ( !$pid ) {
        return {
            exit_code => 127,
            stdout    => '',
            timed_out => 0,
            seconds   => 0,
            stderr    => "cannot execute $command->[0]: $spawn_error",
        };
    }

    close $child_in;
    my $selector = IO::Select->new( $child_out, $child_err );
    my %stream_name =
      ( fileno($child_out) => 'stdout', fileno($child_err) => 'stderr' );
    my %captured = ( stdout => '', stderr => '' );
    my $deadline =
      defined $option{timeout} ? $started + $option{timeout} : undef;
    my $timed_out = 0;

    while ( $selector->count ) {
        if ( defined $deadline && time > $deadline ) {
            kill 'KILL', $pid;
            $timed_out = 1;
            last;
        }
        for my $handle ( $selector->can_read(0.25) ) {
            my $name  = $stream_name{ fileno $handle };
            my $bytes = sysread( $handle, my $chunk, 65536 );
            if ( !$bytes ) {
                $selector->remove($handle);
                next;
            }
            $captured{$name} .= $chunk;
            if ( $option{tee} ) {
                my $target = $name eq 'stdout' ? \*STDOUT : \*STDERR;
                print {$target} $chunk;
            }
        }
    }
    waitpid( $pid, 0 );
    my $status    = $?;
    my $exit_code = ( $status & 127 ) ? 128 + ( $status & 127 ) : $status >> 8;

    return {
        exit_code => $exit_code,
        stdout    => $captured{stdout},
        stderr    => $captured{stderr},
        seconds   => time - $started,
        timed_out => $timed_out,
    };
}

1;
