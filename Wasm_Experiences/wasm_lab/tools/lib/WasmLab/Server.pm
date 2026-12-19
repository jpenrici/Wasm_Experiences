package WasmLab::Server;

# Minimal static HTTP server (core modules only) to run Emscripten builds in a
# browser. Serves tools/web/ at "/" and build outputs under "/artifacts/<name>/".
use v5.36;
use File::Basename qw(basename);
use File::Spec;
use IO::Socket::INET;
use JSON::PP ();
use POSIX    qw(_exit);
use WasmLab::Build;
use WasmLab::Experiment;
use WasmLab::Util qw(read_file say_ok say_warn);

my %MIME_TYPES = (
    html => 'text/html; charset=utf-8',
    js   => 'text/javascript; charset=utf-8',
    mjs  => 'text/javascript; charset=utf-8',
    css  => 'text/css; charset=utf-8',
    json => 'application/json',
    wasm => 'application/wasm',            # required for streaming compilation
    map  => 'application/json',
    txt  => 'text/plain; charset=utf-8',
    svg  => 'image/svg+xml',
);
my %REASONS = (
    200 => 'OK',
    400 => 'Bad Request',
    404 => 'Not Found',
    405 => 'Method Not Allowed'
);

# The server loads its Perl code once, at start-up. To notice that the files on
# disk changed afterwards (e.g. the lab was updated while "serve" kept running),
# it remembers a signature (mtime:size) of every file it has loaded.
my %START_SIGNATURE;
my $STARTED_AT;

sub watched_files ($config) {
    my $module_dir = File::Spec->catdir( $config->tools_dir, 'lib', 'WasmLab' );
    opendir( my $handle, $module_dir ) or return ();
    my @modules = map { File::Spec->catfile( $module_dir, $_ ) }
      grep { /\.pm$/ } readdir $handle;
    closedir $handle;
    return ( File::Spec->catfile( $config->root, 'run.pl' ), sort @modules );
}

sub file_signature ($path) {
    my @info = stat $path;
    return @info ? "$info[9]:$info[7]" : 'missing';
}

sub snapshot_signatures ($config) {
    return map { $_ => file_signature($_) } watched_files($config);
}

# Watched files (relative to the lab root) that differ from the start-up snapshot.
# Signatures are compared for inequality, so an older file restored over a newer
# one (as "tar x" does) is detected as well.
sub changed_files ($config) {
    my %now     = snapshot_signatures($config);
    my %paths   = ( %START_SIGNATURE, %now );
    my @changed = grep {
        ( $START_SIGNATURE{$_} // 'missing' ) ne ( $now{$_} // 'missing' )
    } sort keys %paths;
    return map { File::Spec->abs2rel( $_, $config->root ) } @changed;
}

sub list_wasm_experiments ($config) {
    my @entries;
    for my $experiment ( WasmLab::Experiment->discover( $config->root ) ) {
        next unless grep { $_ eq 'wasm' } @{ $experiment->targets };
        my $artifact =
          WasmLab::Build::artifact_path( $config, $experiment, 'emscripten' );
        push @entries,
          {
            name        => $experiment->name,
            category    => $experiment->relpath,
            description => $experiment->description,
            built       => ( -f $artifact ? JSON::PP::true : JSON::PP::false ),
            script      => '/artifacts/'
              . $experiment->name . '/'
              . basename($artifact),
            driver => (
                defined $experiment->driver
                ? '/driver/' . $experiment->name
                : undef
            ),
          };
    }
    return @entries;
}

sub send_response ( $client, $status, $content_type, $body, $head_only = 0 ) {

  # COOP/COEP keep the page cross-origin isolated (SharedArrayBuffer, pthreads).
    print {$client} "HTTP/1.1 $status $REASONS{$status}\r\n",
      "Content-Type: $content_type\r\n",
      'Content-Length: ' . length($body) . "\r\n",
      "Cache-Control: no-store\r\n",
      "Cross-Origin-Opener-Policy: same-origin\r\n",
      "Cross-Origin-Embedder-Policy: require-corp\r\n",
      "Connection: close\r\n\r\n";
    print {$client} $body unless $head_only;
}

sub handle_client ( $config, $client ) {
    $client->autoflush(1);
    binmode $client;

    # Browsers open idle speculative connections; do not wait on them forever.
    local $SIG{ALRM} = sub { _exit(0) };
    alarm 10;
    my $request_line = <$client>;
    return unless defined $request_line;
    while ( defined( my $header = <$client> ) ) {
        last if $header =~ /^\r?\n$/;
    }
    alarm 0;

    my ( $method, $target ) = $request_line =~ m{^(\w+)\s+(\S+)\s+HTTP/};
    return send_response( $client, 400, 'text/plain', "Bad Request\n" )
      unless defined $method;
    return send_response( $client, 405, 'text/plain', "Method Not Allowed\n" )
      unless $method eq 'GET' || $method eq 'HEAD';
    my $head_only = $method eq 'HEAD';

    my ($path) = split /\?/, $target, 2;
    $path =~ s/%([0-9A-Fa-f]{2})/chr hex $1/ge;
    return send_response( $client, 400, 'text/plain', "Bad Request\n" )
      if $path =~ /\0/ || grep { $_ eq '..' } split m{/}, $path;

    if ( $path eq '/api/experiments' ) {
        my $json = JSON::PP->new->canonical->pretty->utf8->encode(
            [ list_wasm_experiments($config) ] );
        return send_response( $client, 200, $MIME_TYPES{json}, $json,
            $head_only );
    }

    if ( $path eq '/api/status' ) {
        my $status = {
            started_at  => $STARTED_AT + 0,
            stale_files => [ changed_files($config) ]
        };
        my $json = JSON::PP->new->canonical->pretty->utf8->encode($status);
        return send_response( $client, 200, $MIME_TYPES{json}, $json,
            $head_only );
    }

    my $file;
    if ( $path =~ m{^/artifacts/([^/]+)/([^/]+)$} ) {
        $file =
          File::Spec->catfile( $config->build_root, 'emscripten', $1, 'bin',
            $2 );
    }
    elsif ( $path =~ m{^/driver/([^/]+)$} ) {
        my $name = $1;
        my ($experiment) = grep { $_->name eq $name }
          WasmLab::Experiment->discover( $config->root );
        $file = defined $experiment ? $experiment->driver_path : undef;
        return send_response( $client, 404, 'text/plain', "Not Found\n" )
          unless defined $file;
    }
    else {
        $path = '/index.html' if $path eq '/';
        $file = File::Spec->catfile( $config->web_dir, $path );
    }
    return send_response( $client, 404, 'text/plain', "Not Found\n" )
      unless -f $file;

    my ($extension) = $file =~ /\.([^.\/]+)$/;
    my $type = $MIME_TYPES{ lc( $extension // '' ) }
      // 'application/octet-stream';
    return send_response( $client, 200, $type, read_file($file), $head_only );
}

sub serve ( $config, %option ) {
    my $host     = $option{host} // '127.0.0.1';
    my $port     = $option{port} // 8080;
    my $listener = IO::Socket::INET->new(
        LocalAddr => $host,
        LocalPort => $port,
        Proto     => 'tcp',
        Listen    => 64,
        ReuseAddr => 1,
    ) or die "cannot listen on $host:$port: $!\n";

    if ( !grep { $_->{built} } list_wasm_experiments($config) ) {
        say_warn(
            'no Emscripten build found yet; run: ./run.pl build -t emscripten');
    }
    %START_SIGNATURE = snapshot_signatures($config);
    $STARTED_AT      = time;
    say_ok("serving on http://$host:$port/  (Ctrl+C to stop)");

    $SIG{CHLD} = 'IGNORE';    # reap children automatically
    $SIG{PIPE} = 'IGNORE';
    my $warned = '';
    while (1) {
        my $client = $listener->accept or next;

  # Warn (once per change) when the code on disk is newer than the code running.
        my @changed = changed_files($config);
        if ( join( '|', @changed ) ne $warned ) {
            $warned = join '|', @changed;
            say_warn( 'files changed since the server started: '
                  . join( ', ', @changed )
                  . '; stop it (Ctrl+C) and run ./run.pl serve again' )
              if @changed;
        }
        my $pid = fork();
        if ( !defined $pid ) {
            close $client;
            next;
        }
        if ( $pid == 0 ) {
            close $listener;
            eval { handle_client( $config, $client ) };
            _exit(0);
        }
        close $client;
    }
}

1;
