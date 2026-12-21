use strict;
use warnings;
use Test::More;
use lib 't/lib';
use Digest::SHA qw( sha256_hex );
use Encode qw( encode_utf8 );
use MCP::Server::Context;
use JSON::MaybeXS ();
use Path::Tiny qw( tempdir );
use Scalar::Util qw( blessed );

use MCP::Data;
use MCP::Data::Backend::YAML;
use MCP::Data::Test::FakeEmbedder;
use MCP::Data::TestHelper qw( rpc rpc_request );

# record_search and index upkeep through MCP::Data (plan Task 11, k13).

delete $ENV{MOJO_MCP_VERSION};

my @NINE = qw(
  type_define type_list type_get type_delete
  record_create record_get record_update record_delete record_query
);

# Texts as MCP::Data::Search->text_for builds them for `notiz` (embed: [title]).
my %VECTORS = (
  'title: Apfel'       => [ 1,   0,   0 ],
  'title: Apfelkuchen' => [ 0.9, 0.1, 0 ],
  'title: Birne'       => [ 0.6, 0.8, 0 ],
  'title: Auto'        => [ 0,   0,   1 ],
  'obst'               => [ 1,   0,   0 ],
  ( map { ( 'title: n'.$_ => [ 1, $_, 0 ] ) } 1 .. 12 ),
);

my $NOTIZ = {
  name   => 'notiz',
  fields => {
    title => { type => 'string', required => JSON::MaybeXS::true },
  },
  embed => ['title'],
};

my $PLAIN = {
  name   => 'plain',
  fields => {
    title => { type => 'string', required => JSON::MaybeXS::true },
  },
};

#### A backend whose delete_vector fails

{
  package MCP::Data::Test::Backend::FailingDelete;
  use Moo;
  use Carp qw( croak );
  use MCP::Data::Error;
  extends 'MCP::Data::Backend::YAML';

  # 'plain': a plain error carrying a path; 'domain': an MCP::Data::Error.
  has fail_with => (
    is       => 'ro',
    required => 1,
  );

  sub delete_vector {
    my ( $self, $name, $id ) = @_;
    MCP::Data::Error->throw( code => 'index_locked', message => 'vector index of '.$name.' is locked' )
      if $self->fail_with eq 'domain';
    croak 'cannot write '.$self->dir->child( $name, '.vectors.yaml' ).': Permission denied';
  }
}

#### A backend whose index cannot be written once `broken` is set

{
  package MCP::Data::Test::Backend::UnwritableIndex;
  use Moo;
  use Carp qw( croak );
  use MCP::Data::Error;
  extends 'MCP::Data::Backend::YAML';

  has broken => ( is => 'rw', default => 0 );
  # 'plain': an error carrying a path; 'domain': an MCP::Data::Error.
  has fail_with => ( is => 'ro', default => 'plain' );

  for my $method (qw( reset_vectors put_vector )) {
    around $method => sub {
      my ( $orig, $self, @args ) = @_;
      if ( $self->broken ) {
        MCP::Data::Error->throw( code => 'index_locked', message => 'vector index of '.$args[0].' is locked' )
          if $self->fail_with eq 'domain';
        croak 'cannot write '.$self->dir->child( $args[0], '_index.yaml' ).': Permission denied';
      }
      return $self->$orig(@args);
    };
  }
}

sub fake { MCP::Data::Test::FakeEmbedder->new(vectors => \%VECTORS, model => 'fake-1', @_) }

sub setup {
  my ( %arg ) = @_;
  my $dir     = tempdir;
  my $backend = $arg{fail_with}
    ? MCP::Data::Test::Backend::FailingDelete->new(dir => "$dir", fail_with => $arg{fail_with})
    : MCP::Data::Backend::YAML->new(dir => "$dir");
  my $app     = MCP::Data->new(backend => $backend, embedder => $arg{embedder});
  return ( $app, $backend, $dir );
}

sub call_ok {
  my ( $app, $tool, $args, $name ) = @_;
  my $r = $app->call_tool($tool, $args);
  ok( $r->{ok}, $name ) or diag explain $r;
  return $r->{result} // {};
}

sub call_error {
  my ( $app, $tool, $args, $code, $name ) = @_;
  my $r = $app->call_tool($tool, $args);
  ok( !$r->{ok}, $name.': fails' ) or diag explain $r;
  is( $r->{error}{code}, $code, $name.': '.$code ) or diag explain $r;
  return $r->{error} // {};
}

# tools/list through MCP::Server->handle, context built like MCP::Server::Transport::Stdio.
sub list_tools {
  my ( $app ) = @_;
  my $context = MCP::Server::Context->new(legacy => undef, stream => sub { });
  my $res = $app->server->handle({
    jsonrpc => '2.0',
    id      => 1,
    method  => 'tools/list',
    params  => {
      _meta => {
        'io.modelcontextprotocol/protocolVersion'    => '2026-07-28',
        'io.modelcontextprotocol/clientCapabilities' => {},
      },
    },
  }, $context);
  ok( !exists $res->{error}, 'tools/list is no protocol error' ) or diag explain $res;
  return { map { ( $_->{name} => $_ ) } @{ $res->{result}{tools} // [] } };
}

subtest 'record_search exists only with an embedder' => sub {
  my ( $app, undef, $dir ) = setup();
  is_deeply( [ sort keys %{ list_tools($app) } ], [ sort @NINE ], 'without embedder: nine tools' );
  call_error($app, record_search => { type => 'notiz', text => 'obst' }, 'unknown_tool', 'record_search without embedder');

  my ( $with, undef, $with_dir ) = setup(embedder => fake());
  is_deeply( [ sort keys %{ list_tools($with) } ], [ sort @NINE, 'record_search' ], 'with embedder: ten tools' );
};

subtest 'record_search annotations' => sub {
  my ( $app, undef, $dir ) = setup(embedder => fake());
  my $ann = list_tools($app)->{record_search}{annotations} // {};
  ok( $ann->{readOnlyHint}, 'readOnlyHint true' );
  ok( $ann->{openWorldHint}, 'openWorldHint true' );
  # k17 (7)
  ok( JSON::MaybeXS::is_bool( $ann->{idempotentHint} ), 'idempotentHint is a JSON boolean' );
  ok( $ann->{idempotentHint}, 'idempotentHint true' );
};

subtest 'index follows create, update, delete' => sub {
  my ( $app, $backend, $dir ) = setup(embedder => fake());
  call_ok($app, type_define => $NOTIZ, 'type_define notiz');

  my $created = call_ok($app, record_create => { type => 'notiz', data => { title => 'Apfel' } }, 'record_create');
  is( $created->{record}{id}, '0001', 'id 0001' );
  ok( !$created->{warnings} || !@{ $created->{warnings} }, 'no warnings' );
  call_ok($app, record_create => { type => 'notiz', data => { title => 'Auto' } }, 'second record_create');

  my $hash = $backend->vector_state('notiz')->{hashes}{'0001'};
  is( $hash, sha256_hex(encode_utf8('title: Apfel')), 'record_create wrote the index entry' );

  my $found = call_ok($app, record_search => { type => 'notiz', text => 'obst' }, 'record_search');
  my $first = $found->{records}[0] // {};
  is( $first->{id}, '0001', 'record_search finds the closest record first' );
  is( $first->{type}, 'notiz', 'result names the type' );
  is_deeply( $first->{data}, { title => 'Apfel' }, 'result carries the data' );
  ok( abs(($first->{score} // 0) - 1) < 1e-9, 'score 1 for the same vector' );
  is_deeply( $found->{warnings}, [], 'no warnings' );

  call_ok($app, record_update => { type => 'notiz', id => '0001', data => { title => 'Apfelkuchen' } }, 'record_update');
  my $new_hash = $backend->vector_state('notiz')->{hashes}{'0001'};
  isnt( $new_hash, $hash, 'record_update changed the hash' );
  is( $new_hash, sha256_hex(encode_utf8('title: Apfelkuchen')), 'hash of the new text' );

  call_ok($app, record_delete => { type => 'notiz', id => '0001' }, 'record_delete');
  ok( !exists $backend->vector_state('notiz')->{hashes}{'0001'}, 'record_delete removed the index entry' );
};

# Review Focus 5: the embedding service fails.
subtest 'embedder fails' => sub {
  my ( $app, $backend, $dir ) = setup(embedder => fake(fail => 1));
  call_ok($app, type_define => $NOTIZ, 'type_define notiz');

  my $created = call_ok($app, record_create => { type => 'notiz', data => { title => 'Apfel' } }, 'record_create still succeeds');
  my $id = $created->{record}{id} // '';
  is( $id, '0001', 'id 0001' );
  my $warnings = $created->{warnings} // [];
  is( scalar @$warnings, 1, 'result carries one warning' );
  is( $warnings->[0]{id}, '0001', 'warning names the id' );
  ok( length( $warnings->[0]{reason} // '' ), 'warning has a reason' );
  ok( -f $dir->child('notiz', '0001.yaml'), 'record file exists' );

  call_error($app, record_search => { type => 'notiz', text => 'obst' }, 'embedding_failed', 'record_search');
};

subtest 'limit and searchability' => sub {
  my ( $app, undef, $dir ) = setup(embedder => fake());
  call_ok($app, type_define => $NOTIZ, 'type_define notiz');
  call_ok($app, type_define => $PLAIN, 'type_define plain');
  for my $n ( 1 .. 12 ) {
    my $r = $app->call_tool(record_create => { type => 'notiz', data => { title => 'n'.$n } });
    ok( $r->{ok}, 'record_create n'.$n ) or diag explain $r;
  }

  my $all = call_ok($app, record_search => { type => 'notiz', text => 'obst' }, 'record_search without limit');
  is( scalar @{ $all->{records} // [] }, 10, '12 records, default limit 10' );

  # k17 (4), (5): a valid limit takes effect; 100 is the largest allowed.
  my $one = call_ok($app, record_search => { type => 'notiz', text => 'obst', limit => 1 }, 'limit 1');
  is( scalar @{ $one->{records} // [] }, 1, 'limit 1: one record' );
  my $max = call_ok($app, record_search => { type => 'notiz', text => 'obst', limit => 100 }, 'limit 100');
  is( scalar @{ $max->{records} // [] }, 12, 'limit 100: all 12 records' );

  my $err = call_error($app, record_search => { type => 'notiz', text => 'obst', limit => 101 }, 'invalid_filter', 'limit 101');
  ok( ( grep { ( $_->{field} // '' ) eq 'limit' } @{ $err->{details} // [] } ), 'details name limit' );

  call_ok($app, record_create => { type => 'plain', data => { title => 'x' } }, 'record_create plain');
  call_error($app, record_search => { type => 'plain', text => 'obst' }, 'not_searchable', 'type without embed');
};

# Main-session decision (k13): the record is gone either way, so a failing
# index removal is a warning on an ok result, never an error. A plain error
# may carry a path and is not passed on; a domain error's message is.
subtest 'record_delete: index removal fails with a plain error' => sub {
  my ( $app, $backend, $dir ) = setup(embedder => fake(), fail_with => 'plain');
  call_ok($app, type_define => $NOTIZ, 'type_define notiz');
  call_ok($app, record_create => { type => 'notiz', data => { title => 'Apfel' } }, 'record_create');
  ok( -f $dir->child('notiz', '0001.yaml'), 'record file exists before delete' );

  my $deleted = call_ok($app, record_delete => { type => 'notiz', id => '0001' }, 'record_delete is ok');
  ok( !-e $dir->child('notiz', '0001.yaml'), 'record file is gone' );
  is_deeply( $deleted->{deleted}, { type => 'notiz', id => '0001' }, 'result names the deleted record' );
  my $warnings = $deleted->{warnings} // [];
  is( scalar @$warnings, 1, 'one warning' ) or diag explain $deleted;
  is_deeply( [ sort keys %{ $warnings->[0] // {} } ], [qw( id reason )], 'warning has id and reason' );
  is( $warnings->[0]{id}, '0001', 'warning names the id' );
  my $reason = $warnings->[0]{reason} // '';
  ok( length $reason, 'warning has a reason' );
  unlike( $reason, qr{/}, 'reason carries no path' );
};

subtest 'record_delete: index removal fails with a domain error' => sub {
  my ( $app, $backend, $dir ) = setup(embedder => fake(), fail_with => 'domain');
  call_ok($app, type_define => $NOTIZ, 'type_define notiz');
  call_ok($app, record_create => { type => 'notiz', data => { title => 'Apfel' } }, 'record_create');

  my $deleted = call_ok($app, record_delete => { type => 'notiz', id => '0001' }, 'record_delete is ok');
  ok( !-e $dir->child('notiz', '0001.yaml'), 'record file is gone' );
  my $warnings = $deleted->{warnings} // [];
  is( scalar @$warnings, 1, 'one warning' ) or diag explain $deleted;
  is( $warnings->[0]{id}, '0001', 'warning names the id' );
  like( $warnings->[0]{reason} // '', qr/vector index of notiz is locked/, 'reason carries the error message' );
};

# The index of a type that cannot be brought up to date is a partial failure
# like the one of record_create: the tool answers, from the index there is,
# and says so in warnings.
for my $fail_with (qw( plain domain )) {
  subtest 'record_search: the index cannot be written ('.$fail_with.' error) is a warning' => sub {
    my $dir     = tempdir;
    my $backend = MCP::Data::Test::Backend::UnwritableIndex->new( dir => "$dir", fail_with => $fail_with );
    my $app     = MCP::Data->new( backend => $backend, embedder => fake() );
    call_ok($app, type_define => $NOTIZ, 'type_define notiz');
    call_ok($app, record_create => { type => 'notiz', data => { title => $_ } }, 'record_create '.$_)
      for qw( Apfel Birne );
    # A record changed by hand: its index entry is stale and the next search would write it.
    $dir->child( 'notiz', '0002.yaml' )->spew_utf8("title: Apfelkuchen\n");
    $backend->broken(1);

    my $found = call_ok($app, record_search => { type => 'notiz', text => 'obst' }, 'record_search answers');
    is_deeply( [ sort map { $_->{id} } @{ $found->{records} // [] } ], [qw( 0001 0002 )],
      'the records of the index there is' ) or diag explain $found;
    my $warnings = $found->{warnings} // [];
    is( scalar @$warnings, 1, 'one warning' ) or diag explain $found;
    is( $warnings->[0]{id}, 'notiz', 'it names the type' );
    my $want = $fail_with eq 'domain'
      ? 'index not updated: vector index of notiz is locked'
      : 'index not updated: the vector index could not be written';
    is( $warnings->[0]{reason}, $want, 'the reason, without a path' ) or diag explain $found;
  };
}

subtest 'record_search: filter narrows the result' => sub {
  my ( $app, undef, $dir ) = setup(embedder => fake());
  call_ok($app, type_define => $NOTIZ, 'type_define notiz');
  call_ok($app, record_create => { type => 'notiz', data => { title => $_ } }, 'record_create '.$_)
    for qw( Apfel Apfelkuchen Birne );

  my $all = call_ok($app, record_search => { type => 'notiz', text => 'obst' }, 'record_search without filter');
  is( scalar @{ $all->{records} // [] }, 3, 'without filter: three records' );

  my $found = call_ok($app, record_search => {
    type   => 'notiz',
    text   => 'obst',
    filter => { title => 'Birne' },
  }, 'record_search with filter');
  is_deeply( [ map { $_->{id} } @{ $found->{records} // [] } ], ['0003'], 'only the matching record' );
  is_deeply( $found->{records}[0]{data}, { title => 'Birne' }, 'with its data' );

  my $none = call_ok($app, record_search => {
    type   => 'notiz',
    text   => 'obst',
    filter => { title => 'Auto' },
  }, 'record_search with a filter nothing matches');
  is_deeply( $none->{records}, [], 'no records' );
};

subtest 'record_search: bad limit' => sub {
  my ( $app, undef, $dir ) = setup(embedder => fake());
  call_ok($app, type_define => $NOTIZ, 'type_define notiz');
  call_ok($app, record_create => { type => 'notiz', data => { title => 'Apfel' } }, 'record_create');

  # k17 (8): a JSON true is no number, though Perl reads it as 1.
  for my $limit ( 'x', 0, JSON::MaybeXS::true ) {
    my $err = call_error($app, record_search => { type => 'notiz', text => 'obst', limit => $limit },
      'invalid_filter', 'limit '.$limit);
    is_deeply( [ map { $_->{field} } @{ $err->{details} // [] } ], ['limit'], 'limit '.$limit.': details name limit' );
  }

  my $err = call_error($app, record_search => {
    type   => 'notiz',
    text   => 'obst',
    limit  => 'x',
    filter => { colour => 'rot' },
  }, 'invalid_filter', 'bad limit and unknown filter field');
  is_deeply( [ sort map { $_->{field} } @{ $err->{details} // [] } ], [qw( colour limit )],
    'one error names both limit and the unknown field' );
};

#### A backend without the Vectors role

# Does only MCP::Data::Role::Backend; every method dies, none is expected to run.
{
  package MCP::Data::Test::Backend::NoVectors;
  use Moo;
  for my $method (qw(
    type_names load_type save_type delete_type count_records
    create_record get_record update_record delete_record find_records
  )) {
    no strict 'refs';
    *{$method} = sub { die 'backend called: '.$method."\n" };
  }
  with 'MCP::Data::Role::Backend';
}

# k17 (6), k23 (2), main-session decision: an embedder next to a backend that
# cannot store vectors is refused when MCP::Data is built, not ignored.
subtest 'embedder with a backend without the Vectors role' => sub {
  my $backend = MCP::Data::Test::Backend::NoVectors->new;
  ok( !$backend->does('MCP::Data::Role::Backend::Vectors'), 'the stand-in lacks the Vectors role' );

  my $err = eval { MCP::Data->new(backend => $backend, embedder => fake()); 1 } ? undef : $@;
  ok( blessed($err) && $err->isa('MCP::Data::Error'), 'new dies with an MCP::Data::Error' )
    or diag( defined $err ? 'got: '.$err : 'new did not die' );
  is( ( blessed($err) && $err->can('code') ? $err->code : '' ), 'invalid_argument', 'code invalid_argument' );

  my $plain = eval { MCP::Data->new(backend => $backend) };
  ok( $plain, 'without an embedder the same backend is accepted' ) or diag( 'error: '.$@ );
};

#### A path in the embedder's error text never reaches the client (k35)

{
  package MCP::Data::Test::PathEmbedder;
  use Moo;

  sub model { 'path-1' }
  sub embed { die "cannot open /home/QZ/secret.key: No such file\n" }
}

# The tool result text the client reads, through MCP::Server->handle.
sub tool_text {
  my ( $app, $tool, $args ) = @_;
  my $response = rpc( $app, rpc_request( 'tools/call', { name => $tool, arguments => $args } ) );
  my $result   = $response->{result} // {};
  return ( $result->{isError}, join "\n", map { $_->{text} // '' } @{ $result->{content} // [] } );
}

subtest 'embedder error with a path: client text has [path], no path' => sub {
  my ( $app ) = setup(embedder => MCP::Data::Test::PathEmbedder->new);
  call_ok($app, type_define => $NOTIZ, 'type_define notiz');

  my ( $create_error, $create_text ) = tool_text($app, record_create => { type => 'notiz', data => { title => 'Apfel' } });
  ok( !$create_error, 'record_create succeeds' ) or diag $create_text;
  like( $create_text, qr/cannot open \[path\]: No such file/, 'record_create warning: [path]' ) or diag $create_text;
  unlike( $create_text, qr{/|QZ|secret}, 'record_create warning: no path' ) or diag $create_text;

  my ( $search_error, $search_text ) = tool_text($app, record_search => { type => 'notiz', text => 'obst' });
  ok( $search_error, 'record_search is an error' ) or diag $search_text;
  like( $search_text, qr/\Aembedding_failed: .*cannot open \[path\]: No such file/, 'record_search error: [path]' )
    or diag $search_text;
  unlike( $search_text, qr{/|QZ|secret}, 'record_search error: no path' ) or diag $search_text;
};

subtest 'record_create without embedder: no warnings key' => sub {
  my ( $app, undef, $dir ) = setup();
  call_ok($app, type_define => $NOTIZ, 'type_define notiz');
  my $created = call_ok($app, record_create => { type => 'notiz', data => { title => 'Apfel' } }, 'record_create');
  is( $created->{record}{id}, '0001', 'id 0001' );
  ok( !exists $created->{warnings}, 'result has no warnings key' ) or diag explain $created;
};

done_testing;
