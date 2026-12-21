use strict;
use warnings;
use Test::More;
use IPC::Run qw( run timeout );
use JSON::MaybeXS qw( decode_json encode_json );
use Path::Tiny qw( path tempdir );

# End to end over stdio (plan Task 8, k10). Protocol facts from
# docs/research/mcp-spec.md: stdio is one JSON-RPC message per line, stdout
# carries only MCP messages, the server exits when stdin closes (§1.6); every
# modern request carries `io.modelcontextprotocol/protocolVersion` and
# `io.modelcontextprotocol/clientCapabilities` in `_meta`, every result carries
# `io.modelcontextprotocol/serverInfo` in its `_meta` (§1.3, §2.1 point 8).

my $BIN     = 'bin/mcp-data';
my $TIMEOUT = 30;

# MOJO_MCP_VERSION would change the version MCP 0.15 accepts (§2.1).
delete $ENV{MOJO_MCP_VERSION};

my %META = (
  'io.modelcontextprotocol/protocolVersion'    => '2026-07-28',
  'io.modelcontextprotocol/clientCapabilities' => {},
);

sub request_line {
  my ( $id, $method, $params ) = @_;
  return encode_json({
    jsonrpc => '2.0',
    id      => $id,
    method  => $method,
    params  => { %{ $params // {} }, _meta => {%META} },
  })."\n";
}

sub call_line {
  my ( $id, $tool, $arguments ) = @_;
  return request_line($id, 'tools/call', { name => $tool, arguments => $arguments });
}

# Runs the program with the given stdin, which IPC::Run closes after writing.
sub run_bin {
  my ( $input, @args ) = @_;
  my ( $out, $err ) = ( '', '' );
  my $finished = eval {
    run [ $^X, '-Ilib', $BIN, @args ], \$input, \$out, \$err, timeout($TIMEOUT);
    1;
  };
  my $exit = $finished ? $? >> 8 : undef;
  diag('mcp-data did not finish: '.$@) unless $finished;
  return { finished => $finished, exit => $exit, out => $out, err => $err };
}

# Every stdout line must be one JSON object; returns them keyed by id.
sub responses_by_id {
  my ( $out ) = @_;
  my %by_id;
  my @bad;
  for my $line ( split /\n/, $out ) {
    my $msg = eval { decode_json($line) };
    if ( ref $msg eq 'HASH' ) {
      $by_id{ $msg->{id} } = $msg if defined $msg->{id};
    }
    else {
      push @bad, $line;
    }
  }
  return ( \%by_id, \@bad );
}

ok( -f $BIN, $BIN.' exists' );

my $kontakt = {
  name        => 'kontakt',
  description => 'Menschen, mit denen wir zu tun haben',
  fields      => {
    name       => { type => 'string', required => JSON::MaybeXS::true },
    geburtstag => { type => 'date' },
    firma      => { type => 'ref', ref_type => 'firma' },
    tags       => { type => 'list', items => 'string' },
  },
  embed => [ 'name', 'tags' ],
};

subtest 'one session: discover, list, define, create, query, error' => sub {
  my $dir = tempdir;
  my $input = join '',
    request_line(1, 'server/discover'),
    request_line(2, 'tools/list'),
    call_line(3, type_define   => $kontakt),
    call_line(4, record_create => { type => 'kontakt', data => { name => 'Ada Lovelace', tags => [ 'mathematik', 'london' ] } }),
    call_line(5, record_query  => { type => 'kontakt', filter => { tags => { contains => 'london' } } }),
    call_line(6, record_create => { type => 'kontakt', data => { tags => ['x'] } });

  my $run = run_bin($input, '--dir', "$dir");
  ok( $run->{finished}, 'process ends after stdin is closed' );
  is( $run->{exit}, 0, 'exit code 0' );

  my ( $res, $bad ) = responses_by_id($run->{out});

  # stdout carries only MCP messages, one line per response (§1.6).
  is_deeply( $bad, [], 'every stdout line is a JSON object' );
  my @lines = split /\n/, $run->{out};
  is( scalar @lines, 6, 'one stdout line per request' );
  is_deeply( [ sort { $a <=> $b } keys %$res ], [ 1 .. 6 ], 'each request answered once' );

  my $discover = $res->{1}{result} // {};
  is( $discover->{_meta}{'io.modelcontextprotocol/serverInfo'}{name}, 'mcp-data',
    'server/discover: serverInfo name in result._meta (§1.3, §2.1 point 8)' );

  my $tools = $res->{2}{result}{tools} // [];
  is_deeply(
    [ sort map { $_->{name} } @$tools ],
    [ sort qw(
      type_define type_list type_get type_delete
      record_create record_get record_update record_delete record_query
    ) ],
    'tools/list: the nine tools, no record_search without embedding',
  );

  for my $id ( 3, 4, 5 ) {
    my $r = $res->{$id}{result} // {};
    ok( !$r->{isError}, 'request '.$id.' is no error' ) or diag explain $res->{$id};
    ok( ref $r->{structuredContent} eq 'HASH', 'request '.$id.' has structuredContent' );
  }
  is( $res->{3}{result}{structuredContent}{type}{name}, 'kontakt', 'type_define returns the type' );
  is( $res->{4}{result}{structuredContent}{record}{id}, '0001', 'record_create gives id 0001' );
  my $query = $res->{5}{result}{structuredContent} // {};
  is( $query->{total}, 1, 'record_query total' );
  is_deeply( [ map { $_->{id} } @{ $query->{records} // [] } ], ['0001'], 'record_query finds the record' );

  ok( -f $dir->child('kontakt', '0001.yaml'), '<dir>/kontakt/0001.yaml exists' );

  my $fail = $res->{6} // {};
  ok( !exists $fail->{error}, 'missing required field is no protocol error' );
  ok( $fail->{result}{isError}, 'record_create without required field: isError' );
  my $text = join ' ', map { $_->{text} // '' } @{ $fail->{result}{content} // [] };
  like( $text, qr/^invalid_data:/, 'error text starts with the code' );
  like( $text, qr/\bname\b/, 'error text names the missing field' );
};

# Review Focus 4, in its own process: a line without modern `_meta` (here the
# non-JSON line) switches MCP 0.15 to the legacy protocol for the rest of the
# run (§2.1 gap 6), so this must not share a process with the session above.
subtest 'bad input does not stop the server (Review Focus 4)' => sub {
  my $dir = tempdir;
  my $input = join '',
    request_line(1, 'tools/call', { name => 'type_list', arguments => 'x' }),
    "das ist kein json\n",
    request_line(2, 'tools/list');

  my $run = run_bin($input, '--dir', "$dir");
  ok( $run->{finished}, 'process ends after stdin is closed' );
  is( $run->{exit}, 0, 'exit code 0' );

  my ( $res, $bad ) = responses_by_id($run->{out});
  is_deeply( $bad, [], 'every stdout line is a JSON object' );
  is( $res->{1}{error}{code}, -32602, 'arguments not an object: -32602' );
  # "Invalid arguments" (§2.1 gap 1), not "Tool ... not found", which is -32602 too.
  is( $res->{1}{error}{message}, 'Invalid arguments', 'the tool was found, its arguments rejected' );
  is( scalar @{ $res->{2}{result}{tools} // [] }, 9, 'tools/list after the bad lines is answered' );
};

subtest '--dir creates a missing directory' => sub {
  my $dir = tempdir;
  my $new = $dir->child('neu');
  ok( !-e $new, 'directory does not exist before' );
  my $run = run_bin('', '--dir', "$new");
  ok( $run->{finished}, 'process ends' );
  is( $run->{exit}, 0, 'exit code 0' );
  is( $run->{out}, '', 'nothing on stdout without a request' );
  ok( -d $new, 'directory was created' );
};

subtest '--dir that cannot be used: exit 1, one line naming it, no source location' => sub {
  my $tmp  = tempdir;
  my $file = $tmp->child('eine-datei');
  $file->spew_utf8("no directory\n");
  my $dir = $file->child('daten');
  my $run = run_bin('', '--dir', "$dir");
  ok( $run->{finished}, 'process ends' );
  is( $run->{exit}, 1, 'exit code 1' );
  is( $run->{out}, '', 'stdout empty' );
  like( $run->{err}, qr/\Amcp-data: cannot use --dir \Q$dir\E: \S/, 'stderr names --dir and the directory' )
    or diag $run->{err};
  unlike( $run->{err}, qr/\bat \S+ line \d+/, 'no "at FILE line N" of the program' );
  is( scalar( () = $run->{err} =~ /\n/g ), 1, 'one line' ) or diag $run->{err};
};

subtest 'Langertha is not loaded without embedding' => sub {
  my $dir = tempdir;
  my $code = 'use MCP::Data; use MCP::Data::Backend::YAML; '
    .'MCP::Data->new(backend => MCP::Data::Backend::YAML->new(dir => $ARGV[0]))->server; '
    .'print join(",", grep { m{^Langertha} } sort keys %INC), "|done\n";';
  my ( $out, $err ) = ( '', '' );
  my $ok = eval { run [ $^X, '-Ilib', '-e', $code, "$dir" ], \'', \$out, \$err, timeout($TIMEOUT); 1 };
  ok( $ok, 'perl -e finished' ) or diag $@;
  is( $?, 0, 'perl -e exit code 0' ) or diag $err;
  is( $out, "|done\n", 'no Langertha module in %INC' );
};

subtest 'without --dir' => sub {
  my $run = run_bin('');
  ok( $run->{finished}, 'process ends' );
  is( $run->{exit}, 2, 'exit code 2' );
  is( $run->{out}, '', 'stdout empty' );
  like( $run->{err}, qr/--dir/, 'stderr names --dir' );
};

subtest '--version' => sub {
  require MCP::Data;
  my $version = MCP::Data->VERSION;
  my $run = run_bin('', '--version');
  ok( $run->{finished}, 'process ends' );
  is( $run->{exit}, 0, 'exit code 0' );
  like( $run->{out}, qr/\Q$version\E/, 'prints the version '.$version );
};

done_testing;
