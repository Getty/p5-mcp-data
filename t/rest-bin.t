use strict;
use warnings;
use Test::More;
use IO::Socket::INET;
use IPC::Run qw( run start timeout );
use Mojo::UserAgent;
use Path::Tiny qw( path tempdir );
use Time::HiRes qw( sleep time );

# bin/mcp-data-api --config FILE [--listen URL] (plan
# docs/superpowers/plans/2026-12-10-config-and-rest-api.md, Aufgabe 4; design
# docs/superpowers/specs/2026-12-10-config-and-rest-api-design.md, "REST-API"): without
# keys and users only a loopback address, anything else ends with status 2 before the
# server starts; on a loopback port it answers HTTP, and SIGTERM ends it with status 0;
# no secret on stderr. Every run has a time limit.

my $BIN        = 'bin/mcp-data-api';
my $ROOT       = path('.')->absolute;
my $TIMEOUT    = 20;
my $STOP_LIMIT = 10;

delete $ENV{MOJO_MCP_VERSION};
delete $ENV{MOJO_LISTEN};

my $SECRET_KEY = 'k-BinSecret-6Wq9Ej';
my $SECRET_PW  = 'p-BinSecret-2Ty7Ka';
my $ENV_KEY    = 'MCP_DATA_TEST_K41_BIN_KEY';
my $ENV_UNSET  = 'MCP_DATA_TEST_K41_BIN_UNSET';
$ENV{$ENV_KEY} = $SECRET_KEY;
delete $ENV{$ENV_UNSET};

sub free_port {
  my $sock = IO::Socket::INET->new( Listen => 1, LocalAddr => '127.0.0.1', LocalPort => 0, Proto => 'tcp' )
    or die 'no free port: '.$!;
  my $port = $sock->sockport;
  close $sock;
  return $port;
}

sub write_config {
  my ( $dir, $text ) = @_;
  my $file = $dir->child('mcp-data.yaml');
  $file->spew_utf8($text);
  return $file;
}

sub cmd { return [ $^X, '-I'.$ROOT->child('lib'), ''.$ROOT->child($BIN), @_ ] }

# Runs the program to its end; for the cases that must not start a server.
sub run_bin {
  my ( @args ) = @_;
  my ( $in, $out, $err ) = ( '', '', '' );
  my $finished = eval { run cmd(@args), \$in, \$out, \$err, timeout($TIMEOUT); 1 };
  diag( 'mcp-data-api did not finish: '.$@ ) unless $finished;
  return { finished => $finished, exit => ( $finished ? $? >> 8 : undef ), out => $out, err => $err };
}

# Every server this test starts, so that the END block can stop one a failed
# or dying subtest left behind: no server outlives the test.
my @STARTED;

END {
  for my $run (@STARTED) {
    next unless $run->{h} && eval { $run->{h}->pumpable };
    diag('mcp-data-api was left running, stopping it');
    eval { $run->{h}->kill_kill( grace => 2 ) };
  }
}

# Starts the server and waits until $url answers (any HTTP status). Returns
# { h, out, err, up } with the IPC::Run harness; the caller stops it.
sub start_bin {
  my ( $url, @args ) = @_;
  my %run = ( out => '', err => '' );
  my $in  = '';
  $run{timer} = timeout( $TIMEOUT * 2 );
  $run{h} = start cmd(@args), \$in, \$run{out}, \$run{err}, $run{timer};
  push @STARTED, \%run;
  my $ua = Mojo::UserAgent->new( connect_timeout => 1, request_timeout => 3 );
  my $until = time + $TIMEOUT;
  while ( time < $until ) {
    $run{h}->pump_nb;
    last unless $run{h}->pumpable;
    my $tx = $ua->get( $url.'/types' => { Connection => 'close' } );
    if ( $tx->res->code ) { $run{up} = 1; last }
    sleep 0.2;
  }
  return \%run;
}

# SIGTERM to an idle server, then at most $STOP_LIMIT seconds for the end;
# returns the exit status, or undef when the program had to be killed. Idle
# first: no connection or timer wakes the event loop, so the signal must end
# it on its own (with EV, a Perl signal handler runs only when the loop wakes;
# Mojo::Server::Daemon->run keeps a 1 s recurring timer for that).
sub stop_bin {
  my ( $run ) = @_;
  return undef unless $run->{h}->pumpable;
  sleep 1.5;
  $run->{h}->pump_nb;
  $run->{timer}->start($STOP_LIMIT);
  $run->{h}->signal('TERM');
  my $ended = eval { $run->{h}->finish; 1 };
  unless ($ended) {
    diag( 'mcp-data-api did not end after SIGTERM: '.$@ );
    eval { $run->{h}->kill_kill( grace => 2 ) };
    return undef;
  }
  my $full = ( $run->{h}->full_results )[0];
  diag( 'ended by signal '.( $full & 127 ) ) if $full & 127;
  return $full & 127 ? undef : $full >> 8;
}

sub secret_free {
  my ( $text, $label ) = @_;
  local $Test::Builder::Level = $Test::Builder::Level + 1;
  unlike( $text, qr/\Q$SECRET_KEY\E|\Q$SECRET_PW\E/, $label.': no secret' );
}

ok( -f $BIN, $BIN.' exists' );

#### Refused before the start ##################################################

subtest 'no credentials and a non-loopback address: status 2' => sub {
  my $tmp  = tempdir;
  my $port = free_port();
  my $file = write_config( $tmp, "dir: data\n" );
  for my $listen ( 'http://0.0.0.0:'.$port, 'http://*:'.$port, 'http://192.0.2.1:'.$port ) {
    my $r = run_bin( '--config', "$file", '--listen', $listen );
    is( $r->{exit}, 2, '--listen '.$listen.': status 2' );
    like( $r->{err}, qr/loopback|listen/i, '--listen '.$listen.': stderr says why' );
  }

  my $in_file = write_config( $tmp, "dir: data\napi:\n  listen: http://0.0.0.0:$port\n" );
  my $r = run_bin( '--config', "$in_file" );
  is( $r->{exit}, 2, 'api.listen 0.0.0.0 in the file: status 2' );
  like( $r->{err}, qr/loopback|listen/i, 'stderr says why' );

  my $empty = write_config( $tmp, "dir: data\napi:\n  listen: http://0.0.0.0:$port\n  keys: []\n  users: []\n" );
  $r = run_bin( '--config', "$empty" );
  is( $r->{exit}, 2, 'empty keys and users count as none: status 2' );
};

subtest 'a listen address with a query: status 2' => sub {
  my $tmp  = tempdir;
  my $port = free_port();
  my $file = write_config( $tmp, "dir: data\n" );
  # Mojo::Server::Daemon reads fd=N from the query and listens on that file
  # descriptor, whatever host the address names: no loopback check would hold.
  for my $listen ( 'http://127.0.0.1:'.$port.'?fd=3', 'http://127.0.0.1:'.$port.'?reuse=1', 'http://localhost:'.$port.'?' ) {
    my $r = run_bin( '--config', "$file", '--listen', $listen );
    is( $r->{exit}, 2, '--listen '.$listen.': status 2' );
    like( $r->{err}, qr/query/i, 'stderr says why' );
  }
  my $in_file = write_config( $tmp, "dir: data\napi:\n  listen: http://127.0.0.1:$port?fd=3\n" );
  my $r = run_bin( '--config', "$in_file" );
  is( $r->{exit}, 2, 'api.listen with a query in the file: status 2' );
  my $keyed = write_config( $tmp, "dir: data\napi:\n  keys:\n    - { name: admin, key: $SECRET_KEY, access: write }\n" );
  $r = run_bin( '--config', "$keyed", '--listen', 'http://0.0.0.0:'.$port.'?fd=3' );
  is( $r->{exit}, 2, 'also with credentials: status 2' );
  secret_free( $r->{err}.$r->{out}, 'the refusal' );
};

subtest 'wrong command line or configuration: status 2' => sub {
  my $tmp = tempdir;
  my $r = run_bin();
  is( $r->{exit}, 2, 'no --config: status 2' );
  $r = run_bin( '--config', "$tmp/missing.yaml", '--listen', 'http://127.0.0.1:'.free_port() );
  is( $r->{exit}, 2, 'a missing file: status 2' );
  my $file = write_config( $tmp, "dir: data\n" );
  $r = run_bin( '--config', "$file", '--no-such-option' );
  is( $r->{exit}, 2, 'an unknown option: status 2' );

  my $unset = write_config( $tmp, <<"YAML" );
dir: data
api:
  keys:
    - { name: admin, key: $SECRET_KEY, access: write }
    - { name: other, key_env: $ENV_UNSET, access: read }
YAML
  $r = run_bin( '--config', "$unset", '--listen', 'http://127.0.0.1:'.free_port() );
  is( $r->{exit}, 2, 'a key_env that is not set: status 2' );
  like( $r->{err}, qr/\Q$ENV_UNSET\E/, 'stderr names the variable' );
  secret_free( $r->{err}.$r->{out}, 'config error' );
};

subtest 'dir that cannot be used: exit 1, one line, no source location' => sub {
  my $tmp = tempdir;
  $tmp->child('eine-datei')->spew_utf8("no directory\n");
  my $file = write_config( $tmp, "dir: eine-datei/daten\n" );
  my $r = run_bin( '--config', "$file", '--listen', 'http://127.0.0.1:'.free_port() );
  is( $r->{exit}, 1, 'status 1' );
  like( $r->{err}, qr/\Amcp-data-api: cannot use dir \S+daten: \S/, 'stderr names the directory' ) or diag $r->{err};
  unlike( $r->{err}, qr/\bat \S+ line \d+/, 'no "at FILE line N" of the program' );
  is( scalar( () = $r->{err} =~ /\n/g ), 1, 'one line' ) or diag $r->{err};
};

subtest 'types that cannot be written: exit 1, one line, no source location' => sub {
  plan skip_all => 'root ignores directory permissions' unless $>;
  my $tmp = tempdir;
  my $dir = $tmp->child('data');
  $dir->mkpath;
  chmod 0500, "$dir" or die 'cannot chmod: '.$!;
  my $file = write_config( $tmp, "dir: data\ntypes:\n  firma:\n    fields:\n      name: { type: string }\n" );
  my $r = run_bin( '--config', "$file", '--listen', 'http://127.0.0.1:'.free_port() );
  chmod 0700, "$dir";
  is( $r->{exit}, 1, 'status 1' );
  like( $r->{err}, qr/\Amcp-data-api: cannot use dir \Q$dir\E: \S/, 'stderr names the directory' ) or diag $r->{err};
  unlike( $r->{err}, qr/\bat \S+ line \d+/, 'no "at FILE line N" of the program' );
  is( scalar( () = $r->{err} =~ /\n/g ), 1, 'one line' ) or diag $r->{err};
};

subtest 'an embedding engine that cannot be set up: exit 2, a finished line' => sub {
  my $tmp  = tempdir;
  my $file = write_config( $tmp, "dir: data\nembedding:\n  engine: ../Evil\n" );
  my $r = run_bin( '--config', "$file", '--listen', 'http://127.0.0.1:'.free_port() );
  is( $r->{exit}, 2, 'status 2' );
  like( $r->{err}, qr/\Amcp-data-api: --config \S+: embedding\.engine: invalid_argument: [^\n]+\n\z/, 'one line, ended' )
    or diag $r->{err};
};

#### Running ###################################################################

subtest 'with credentials on loopback: serves, logs no secret, ends on SIGTERM' => sub {
  my $tmp  = tempdir;
  my $port = free_port();
  my $url  = 'http://127.0.0.1:'.$port;
  my $file = write_config( $tmp, <<"YAML" );
dir: data
types:
  firma:
    fields:
      name: { type: string, required: true }
api:
  keys:
    - { name: admin, key_env: $ENV_KEY, access: write }
  users:
    - { name: frank, password: $SECRET_PW, access: read }
YAML
  my $run = start_bin( $url, '--config', "$file", '--listen', $url );
  ok( $run->{up}, 'answers on '.$url ) or diag( 'stderr: '.$run->{err} );

  SKIP: {
    skip 'server not up', 9 unless $run->{up};
    my $ua = Mojo::UserAgent->new( request_timeout => 5 );

    my $tx = $ua->get( $url.'/types' );
    is( $tx->res->code, 401, 'no credentials: 401' );
    like( $tx->res->headers->www_authenticate // '', qr/Bearer|Basic/, 'with a challenge' );

    $tx = $ua->post( $url.'/data/firma' => { Authorization => 'Bearer '.$SECRET_KEY } => json => { data => { name => 'ACME' } } );
    is( $tx->res->code, 201, 'key from key_env: POST 201' );
    is( $tx->res->json('/record/id'), '0001', 'record 0001' );
    ok( -f $tmp->child( 'data', 'firma', '0001.yaml' ), 'record file in the dir of the file' );

    $tx = $ua->get( $url.'/data/firma/0001' => { Authorization => 'Basic '.Mojo::Util::b64_encode( 'frank:'.$SECRET_PW, '' ) } );
    is( $tx->res->code, 200, 'password from the file: GET 200' );
    $tx = $ua->get( $url.'/types' => { Authorization => 'Bearer '.$SECRET_KEY.'x' } );
    is( $tx->res->code, 401, 'wrong key: 401' );
    $tx = $ua->get( $url.'/types/firma' => { 'X-API-Key' => $SECRET_KEY } );
    is( $tx->res->json('/type/protected'), Mojo::JSON->true, 'types of the file are protected' );
    $tx = $ua->get( $url.'/openapi.json' => { 'X-API-Key' => $SECRET_KEY } );
    is( $tx->res->json('/openapi'), '3.1.0', 'openapi on by default' );
    undef $ua;
  }

  my $status = stop_bin($run);
  is( $status, 0, 'SIGTERM: status 0' );
  secret_free( $run->{err}.$run->{out}, 'stderr and stdout' );
  like( $run->{err}, qr{/data/firma}, 'access log on stderr' );
};

subtest 'no credentials on loopback: serves; --listen wins over the file' => sub {
  my $tmp  = tempdir;
  my $port = free_port();
  my $url  = 'http://127.0.0.1:'.$port;
  my $file = write_config( $tmp, "dir: data\napi:\n  listen: http://0.0.0.0:".free_port()."\n" );
  my $run  = start_bin( $url, '--config', "$file", '--listen', $url );
  ok( $run->{up}, 'answers on '.$url ) or diag( 'stderr: '.$run->{err} );
  if ( $run->{up} ) {
    my $tx = Mojo::UserAgent->new( request_timeout => 5 )->get( $url.'/types' => { Connection => 'close' } );
    is( $tx->res->code, 200, 'GET /types without credentials: 200' );
  }
  is( stop_bin($run), 0, 'SIGTERM: status 0' );
};

subtest 'api.listen from the file' => sub {
  my $tmp  = tempdir;
  my $port = free_port();
  my $url  = 'http://127.0.0.1:'.$port;
  my $file = write_config( $tmp, "dir: data\napi:\n  listen: $url\n" );
  my $run  = start_bin( $url, '--config', "$file" );
  ok( $run->{up}, 'answers on the address of the file' ) or diag( 'stderr: '.$run->{err} );
  is( stop_bin($run), 0, 'SIGTERM: status 0' );
};

is( scalar( grep { $_->{h} && $_->{h}->pumpable } @STARTED ), 0, 'no server is left running' );

done_testing;
