# Compares program output across toolchains. Lines starting with the
# experiment's env_prefix describe the environment and are ignored.

package WasmLab::Compare;

use v5.36;
use Exporter 'import';

our @EXPORT_OK = qw(normalize_output compare_outputs);

sub normalize_output ( $text, $env_prefix ) {
    my @lines;
    for my $line ( split /\n/, $text ) {
        $line =~ s/\r$//;
        $line =~ s/\s+$//;
        next if length $env_prefix && index( $line, $env_prefix ) == 0;
        push @lines, $line;
    }
    return \@lines;
}

# Returns { equal, lines, differences => [ { line, expected, actual } ... ] }.
sub compare_outputs ( $reference_text, $candidate_text, $env_prefix ) {
    my $expected = normalize_output( $reference_text, $env_prefix );
    my $actual   = normalize_output( $candidate_text, $env_prefix );
    my $total    = @$expected > @$actual ? scalar @$expected : scalar @$actual;

    my @differences;
    for my $index ( 0 .. $total - 1 ) {
        my ( $want, $got ) = ( $expected->[$index], $actual->[$index] );
        next if defined $want && defined $got && $want eq $got;
        push @differences,
          { line => $index + 1, expected => $want, actual => $got };
    }
    return {
        equal       => !@differences,
        lines       => scalar @$expected,
        differences => \@differences
    };
}

1;
