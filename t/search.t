use strict;
use warnings;
use utf8;
use Test::More;
use Carp qw( confess );
use FindBin;
use lib $FindBin::Bin.'/lib';
use Digest::SHA qw( sha256_hex );
use Encode qw( encode );
use Path::Tiny;
use Scalar::Util qw( blessed );

use MCP::Data::Backend::YAML;
use MCP::Data::Embedder;
use MCP::Data::Filter;
use MCP::Data::Search;
use MCP::Data::Type;
use MCP::Data::Test::FakeEmbedder;

#### Local::FailingBackend #####################################################

# The YAML backend, except put_vector runs fail_with instead of writing.
{
  package Local::FailingBackend;
  use Moo;
  extends 'MCP::Data::Backend::YAML';

  has fail_with => ( is => 'ro', required => 1 );

  sub put_vector { $_[0]->fail_with->() }
}

#### Local::Embedder ###########################################################

# An embedder whose embed runs the given code: dies or returns what it is told.
{
  package Local::Embedder;
  use Moo;

  has result => ( is => 'ro', required => 1 );
  has model  => ( is => 'ro', default => 'fake-1' );

  sub embed { $_[0]->result->( $_[1] ) }
}

#### Local::DyingEngine ########################################################

# A Langertha-like engine for MCP::Data::Embedder whose simple_embedding dies.
{
  package Local::DyingEngine;
  use Moo;

  sub embedding_model  { 'dying-1' }
  sub simple_embedding { die "boom\n" }
}

#### Local::Engine::Says #######################################################

# A Langertha-like engine whose simple_embedding dies with the given text.
{
  package Local::Engine::Says;
  use Moo;

  has text => ( is => 'ro', required => 1 );

  sub embedding_model  { 'says-1' }
  sub simple_embedding { die $_[0]->text }
}

#### Fixtures ##################################################################

my %kontakt_def = (
  name        => 'kontakt',
  description => 'Menschen, mit denen wir zu tun haben',
  fields      => {
    name       => { type => 'string', required => 1 },
    geburtstag => { type => 'date' },
    firma      => { type => 'ref', ref_type => 'firma' },
    tags       => { type => 'list', items => 'string' },
  },
  embed => [qw( name tags )],
);
my $kontakt = MCP::Data::Type->from_definition( {%kontakt_def} );

my $firma = MCP::Data::Type->from_definition( {
  name   => 'firma',
  fields => { name => { type => 'string', required => 1 } },
} );

my %data = (
  '0001' => {
    name       => 'Ada Lovelace',
    geburtstag => '1815-12-10',
    firma      => 'analytical',
    tags       => [qw( mathematik london )],
  },
  '0002' => { name => 'Charles Babbage', tags => ['mathematik'] },
  '0003' => { name => 'Grace Hopper',    tags => ['informatik'] },
);

my %text = (
  ada     => "name: Ada Lovelace\ntags: mathematik, london",
  babbage => "name: Charles Babbage\ntags: mathematik",
  hopper  => "name: Grace Hopper\ntags: informatik",
  king    => "name: Ada King\ntags: mathematik, london",
  turing  => 'name: Alan Turing',
  juergen => 'name: Jürgen Ölmann',
  q_ada   => 'rechnende Maschine',
);

my %vectors = (
  $text{ada}     => [ 1,   0,   0 ],
  $text{babbage} => [ 0.6, 0.8, 0 ],
  $text{hopper}  => [ 0,   0,   1 ],
  $text{king}    => [ 0.8, 0,   0.6 ],
  $text{turing}  => [ 0,   1,   0 ],
  $text{juergen} => [ 0,   1,   0 ],
  $text{q_ada}   => [ 1,   0,   0 ],
);

my %vectors_4d = map { $_ => [ @{ $vectors{$_} }, 0 ] } keys %vectors;

sub fake { MCP::Data::Test::FakeEmbedder->new( vectors => \%vectors, @_ ) }

sub hash_of { sha256_hex( encode( 'UTF-8', $_[0] ) ) }

# fresh directory with type kontakt and records 0001..0003
sub setup {
  my $dir = Path::Tiny->tempdir;
  my $backend = MCP::Data::Backend::YAML->new( dir => "$dir" );
  $backend->save_type($kontakt);
  $backend->create_record( 'kontakt', $_, $data{$_} ) for sort keys %data;
  return ( $dir, $backend );
}

sub index_all {
  my ( $search, $backend ) = @_;
  for my $id ( sort keys %data ) {
    my $warning = $search->index_record( $kontakt, $id, $backend->get_record( 'kontakt', $id ) );
    die 'index_record '.$id.' warned: '.$warning->{reason} if $warning;
  }
}

sub ids_of { [ map { $_->{id} } @{ $_[0]{records} } ] }

sub hashes { $_[0]->vector_state('kontakt')->{hashes} }

sub near { abs( $_[0] - $_[1] ) < 1e-9 }

sub error_of(&) {
  my ( $code ) = @_;
  return undef if eval { $code->(); 1 };
  return $@;
}

sub code_of {
  my ( $err ) = @_;
  return 'lived' unless defined $err;
  return blessed $err && $err->isa('MCP::Data::Error')
    ? $err->code
    : 'not an MCP::Data::Error: '.$err;
}

#### text_for ##################################################################

subtest 'text_for' => sub {
  my ( $dir, $backend ) = setup();
  my $search = MCP::Data::Search->new( backend => $backend, embedder => fake() );

  is $search->text_for( $kontakt, $data{'0001'} ), $text{ada},
    'one line per embed field, list joined with ", "';

  my %no_tags = %{ $data{'0001'} };
  delete $no_tags{tags};
  is $search->text_for( $kontakt, \%no_tags ), 'name: Ada Lovelace',
    'unset embed field leaves no line';

  is $search->text_for( $kontakt, { geburtstag => '1815-12-10' } ), undef,
    'no embed field set -> undef';

  is $search->text_for( $firma, { name => 'Analytical Engines' } ), undef,
    'type without embed -> undef';

  my $reversed = MCP::Data::Type->from_definition( { %kontakt_def, embed => [qw( tags name )] } );
  is $search->text_for( $reversed, $data{'0001'} ),
    "tags: mathematik, london\nname: Ada Lovelace",
    'lines follow the order of embed, not the field names';
};

#### index_record, remove_record ###############################################

subtest 'index_record writes an entry' => sub {
  my ( $dir, $backend ) = setup();
  my $search = MCP::Data::Search->new( backend => $backend, embedder => fake() );

  is $search->index_record( $kontakt, '0001', $data{'0001'} ), undef, 'no warning';
  my $state = $backend->vector_state('kontakt');
  is $state->{model}, 'fake-1', 'model recorded';
  is $state->{dimensions}, 3, 'dimensions recorded';
  is $state->{hashes}{'0001'}, hash_of( $text{ada} ), 'hash is sha256_hex of the text';

  my $juergen = { name => 'Jürgen Ölmann' };
  $backend->create_record( 'kontakt', '0004', $juergen );
  $search->index_record( $kontakt, '0004', $juergen );
  is hashes($backend)->{'0004'}, hash_of( $text{juergen} ), 'hash of the UTF-8 encoded text';
};

subtest 'remove_record drops the entry' => sub {
  my ( $dir, $backend ) = setup();
  my $search = MCP::Data::Search->new( backend => $backend, embedder => fake() );
  index_all( $search, $backend );
  $search->remove_record( $kontakt, '0002' );
  is_deeply [ sort keys %{ hashes($backend) } ], [qw( 0001 0003 )], '0002 gone, others stay';
};

#### search ####################################################################

subtest 'search ranks by similarity' => sub {
  my ( $dir, $backend ) = setup();
  my $fake = fake();
  my $search = MCP::Data::Search->new( backend => $backend, embedder => $fake );
  index_all( $search, $backend );

  my $calls = $fake->calls;
  my $res = $search->search( $kontakt, $text{q_ada}, 2, undef );
  is $fake->calls - $calls, 1, 'current index: only the search text is embedded';
  is_deeply ids_of($res), [qw( 0001 0002 )], 'most similar first, limit 2';
  ok near( $res->{records}[0]{score}, 1 ),   'score 1'   or diag $res->{records}[0]{score};
  ok near( $res->{records}[1]{score}, 0.6 ), 'score 0.6' or diag $res->{records}[1]{score};
  is_deeply $res->{records}[0]{data}, $backend->get_record( 'kontakt', '0001' ), 'data of the record';
  is_deeply $res->{warnings}, [], 'no warnings';

  is scalar @{ $search->search( $kontakt, $text{q_ada}, 1, undef )->{records} }, 1, 'limit 1';

  my $all = $search->search( $kontakt, $text{q_ada}, 10, undef );
  is_deeply ids_of($all), [qw( 0001 0002 0003 )], 'limit above count -> all';
  my @scores = map { $_->{score} } @{ $all->{records} };
  is_deeply \@scores, [ sort { $b <=> $a } @scores ], 'score descending';
};

subtest 'search reconciles hand-edited files' => sub {
  my ( $dir, $backend ) = setup();
  my $fake = fake();
  my $search = MCP::Data::Search->new( backend => $backend, embedder => $fake );
  index_all( $search, $backend );
  my %before = %{ hashes($backend) };

  path( $dir, 'kontakt', '0001.yaml' )->spew_utf8("name: Ada King\ntags: [mathematik, london]\n");
  my $calls = $fake->calls;
  my $res = $search->search( $kontakt, $text{q_ada}, 10, undef );
  is $fake->calls - $calls, 2, 'changed file: search text plus exactly one record';
  is hashes($backend)->{'0001'}, hash_of( $text{king} ), 'changed record re-embedded';
  is hashes($backend)->{'0002'}, $before{'0002'}, '0002 untouched';
  is hashes($backend)->{'0003'}, $before{'0003'}, '0003 untouched';
  ok near( $res->{records}[0]{score}, 0.8 ), 'search used the new vector'
    or diag explain $res;

  path( $dir, 'kontakt', '0002.yaml' )->remove;
  $calls = $fake->calls;
  $res = $search->search( $kontakt, $text{q_ada}, 10, undef );
  is $fake->calls - $calls, 1, 'deleted file: only the search text';
  ok !exists hashes($backend)->{'0002'}, 'orphaned entry removed';
  is_deeply ids_of($res), [qw( 0001 0003 )], 'deleted record not found';

  path( $dir, 'kontakt', '0005.yaml' )->spew_utf8("name: Alan Turing\n");
  $calls = $fake->calls;
  $res = $search->search( $kontakt, $text{q_ada}, 10, undef );
  is $fake->calls - $calls, 2, 'new file: search text plus the new record';
  is hashes($backend)->{'0005'}, hash_of( $text{turing} ), 'new record embedded';
  ok( ( grep { $_ eq '0005' } @{ ids_of($res) } ), 'new record found' );
};

subtest 'other model or other length rebuilds the index' => sub {
  my ( $dir, $backend ) = setup();
  index_all( MCP::Data::Search->new( backend => $backend, embedder => fake() ), $backend );

  my $fake2 = fake( model => 'fake-2' );
  MCP::Data::Search->new( backend => $backend, embedder => $fake2 )
    ->search( $kontakt, $text{q_ada}, 10, undef );
  is $fake2->calls, 4, 'other model: search text plus all three records';
  is $backend->vector_state('kontakt')->{model}, 'fake-2', 'index has the new model';
  is scalar keys %{ hashes($backend) }, 3, 'all three in the index';

  my $fake4d = MCP::Data::Test::FakeEmbedder->new( vectors => \%vectors_4d, model => 'fake-2' );
  my $res = MCP::Data::Search->new( backend => $backend, embedder => $fake4d )
    ->search( $kontakt, $text{q_ada}, 10, undef );
  is $fake4d->calls, 4, 'same model, other length: search text plus all three records';
  is $backend->vector_state('kontakt')->{dimensions}, 4, 'index has the new length';
  is_deeply ids_of($res), [qw( 0001 0002 0003 )], 'search works on the rebuilt index';
};

subtest 'engine without model name' => sub {
  my ( $dir, $backend ) = setup();
  my $search = MCP::Data::Search->new( backend => $backend, embedder => fake( model => '' ) );
  $search->sync($kontakt);
  my $model = $backend->vector_state('kontakt')->{model};
  ok defined $model, 'model defined';
  is $model, '', 'index holds empty text as model';
};

subtest 'sync indexes 60 records' => sub {
  my $dir = Path::Tiny->tempdir;
  my $backend = MCP::Data::Backend::YAML->new( dir => "$dir" );
  $backend->save_type($kontakt);
  my %many;
  for my $n ( 1 .. 60 ) {
    $backend->create_record( 'kontakt', sprintf( '%04d', $n ), { name => 'Person '.$n } );
    $many{ 'name: Person '.$n } = [ 1, $n, 0 ];
  }
  my $fake = MCP::Data::Test::FakeEmbedder->new( vectors => \%many );
  my $warnings = MCP::Data::Search->new( backend => $backend, embedder => $fake )->sync($kontakt);
  is_deeply $warnings, [], 'no warnings';
  is scalar keys %{ hashes($backend) }, 60, 'all 60 in the index';
  is $fake->calls, 60, 'each embedded once';
};

subtest 'broken record file -> warning' => sub {
  my ( $dir, $backend ) = setup();
  my $search = MCP::Data::Search->new( backend => $backend, embedder => fake() );
  path( $dir, 'kontakt', 'kaputt.yaml' )->spew_utf8("name: [nicht zu\n  : :\n");
  my $res = $search->search( $kontakt, $text{q_ada}, 10, undef );
  my ($warning) = grep { $_->{id} eq 'kaputt' } @{ $res->{warnings} };
  ok $warning, 'kaputt named in warnings' or diag explain $res->{warnings};
  ok $warning && length $warning->{reason}, 'with a reason';
  is_deeply ids_of($res), [qw( 0001 0002 0003 )], 'the others are found';
};

subtest 'filter restricts, its limit and sort do not count' => sub {
  my ( $dir, $backend ) = setup();
  my $search = MCP::Data::Search->new( backend => $backend, embedder => fake() );
  index_all( $search, $backend );
  my $filter = MCP::Data::Filter->build( $kontakt, {
    filter => { tags => { contains => 'mathematik' } },
    sort   => [ { field => 'name', dir => 'desc' } ],
    limit  => 1,
  } );
  my $res = $search->search( $kontakt, $text{q_ada}, 10, $filter );
  is_deeply ids_of($res), [qw( 0001 0002 )], 'only matching records, by score';
};

#### failures ##################################################################

subtest 'embedder fails (Review Focus 5)' => sub {
  my ( $dir, $backend ) = setup();
  index_all( MCP::Data::Search->new( backend => $backend, embedder => fake() ), $backend );
  my $failing = MCP::Data::Search->new( backend => $backend, embedder => fake( fail => 1 ) );

  my $warning;
  ok eval { $warning = $failing->index_record( $kontakt, '0001', $data{'0001'} ); 1 },
    'index_record does not die' or diag $@;
  is ref $warning, 'HASH', 'index_record returns a warning';
  is $warning->{id}, '0001', 'warning names the id';
  ok defined $warning->{reason} && length $warning->{reason}, 'warning has a reason';

  my $index = path( $dir, 'kontakt', '_index.yaml' );
  my $before = $index->slurp_raw;
  is code_of( error_of { $failing->search( $kontakt, $text{q_ada}, 10, undef ) } ),
    'embedding_failed', 'search -> embedding_failed';
  is $index->slurp_raw, $before, '_index.yaml unchanged';
  is $backend->vector_state('kontakt')->{model}, 'fake-1', 'index still readable';
};

subtest 'put_vector fails -> index_record warns, leaks no path' => sub {
  my $dir = Path::Tiny->tempdir;
  my $backend = Local::FailingBackend->new(
    dir       => "$dir",
    fail_with => sub { die "cannot write /geheim/pfad/kontakt/_index.yaml: Permission denied\n" },
  );
  $backend->save_type($kontakt);
  $backend->create_record( 'kontakt', '0001', $data{'0001'} );
  my $search = MCP::Data::Search->new( backend => $backend, embedder => fake() );

  my $warning;
  ok eval { $warning = $search->index_record( $kontakt, '0001', $data{'0001'} ); 1 },
    'index_record does not die' or diag $@;
  is ref $warning, 'HASH', 'index_record returns a warning';
  is $warning && $warning->{id}, '0001', 'warning names the id';
  ok $warning && defined $warning->{reason} && length $warning->{reason}, 'warning has a reason';
  unlike $warning && $warning->{reason} // '', qr{/geheim}, 'reason carries no path';
};

subtest 'put_vector throws a domain error -> its message is the reason' => sub {
  my $dir = Path::Tiny->tempdir;
  my $backend = Local::FailingBackend->new(
    dir       => "$dir",
    fail_with => sub {
      MCP::Data::Error->throw( code => 'invalid_argument', message => 'vector index is full' );
    },
  );
  $backend->save_type($kontakt);
  $backend->create_record( 'kontakt', '0001', $data{'0001'} );
  my $search = MCP::Data::Search->new( backend => $backend, embedder => fake() );

  my $warning;
  ok eval { $warning = $search->index_record( $kontakt, '0001', $data{'0001'} ); 1 },
    'index_record does not die' or diag $@;
  is $warning && $warning->{id}, '0001', 'warning names the id';
  like $warning && $warning->{reason} // '', qr/vector index is full/, 'message in the reason';
};

subtest 'sync without a query after a length change' => sub {
  my ( $dir, $backend ) = setup();
  MCP::Data::Search->new( backend => $backend, embedder => fake() )->sync($kontakt);
  is $backend->vector_state('kontakt')->{dimensions}, 3, 'index starts at length 3';

  my $turing = { name => 'Alan Turing' };
  $backend->create_record( 'kontakt', '0004', $turing );
  my $fake4d = MCP::Data::Test::FakeEmbedder->new( vectors => \%vectors_4d );
  my @warned;
  my $warnings = do {
    local $SIG{__WARN__} = sub { push @warned, @_ };
    MCP::Data::Search->new( backend => $backend, embedder => $fake4d )->sync($kontakt);
  };
  is_deeply $warnings, [], 'no warnings in the result' or diag explain $warnings;
  is_deeply \@warned, [], 'nothing on STDERR';
  my $state = $backend->vector_state('kontakt');
  is $state->{dimensions}, 4, 'index has the new length';
  is_deeply $state->{hashes}, {
    '0001' => hash_of( $text{ada} ),
    '0002' => hash_of( $text{babbage} ),
    '0003' => hash_of( $text{hopper} ),
    '0004' => hash_of( $text{turing} ),
  }, 'all four records indexed';
  my $nearest = $backend->nearest_vectors( 'kontakt', [ 1, 0, 0, 0 ], 10, [qw( 0001 0002 0003 0004 )] );
  is scalar @$nearest, 4, 'all four vectors usable at length 4' or diag explain $nearest;
};

subtest 'search embeds the query before it touches the index' => sub {
  my ( $dir, $backend ) = setup();
  index_all( MCP::Data::Search->new( backend => $backend, embedder => fake() ), $backend );
  path( $dir, 'kontakt', '0002.yaml' )->remove;    # 0002 now an orphaned index entry

  my $index  = path( $dir, 'kontakt', '_index.yaml' );
  my $before = $index->slurp_raw;
  my $failing = MCP::Data::Search->new( backend => $backend, embedder => fake( fail => 1 ) );
  is code_of( error_of { $failing->search( $kontakt, $text{q_ada}, 10, undef ) } ),
    'embedding_failed', 'search -> embedding_failed';
  is $index->slurp_raw, $before, '_index.yaml byte-identical, orphan still in it';
};

subtest 'embedder error text: first line, no file path' => sub {
  my ( $dir, $backend ) = setup();
  for my $case (
    [ 'die with a path', sub { die "boom at /home/secret/Foo.pm line 3.\n" } ],
    [ 'confess',         sub { confess('boom') } ],
  ) {
    my ( $label, $result ) = @$case;
    my $search = MCP::Data::Search->new(
      backend  => $backend,
      embedder => Local::Embedder->new( result => $result ),
    );
    my $err = error_of { $search->search( $kontakt, $text{q_ada}, 10, undef ) };
    is code_of($err), 'embedding_failed', $label.': search -> embedding_failed';
    is blessed $err ? $err->message : '', 'embedding the search text failed: boom',
      $label.': search message without path or trace';

    my $warnings = $search->sync($kontakt);
    is_deeply [ map { $_->{reason} } @$warnings ], [ ('embedding failed: boom') x 3 ],
      $label.': sync warnings without path or trace' or diag explain $warnings;
  }
};

subtest 'embedder returns Inf or NaN -> embedding_failed' => sub {
  my ( $dir, $backend ) = setup();
  for my $case ( [ 'Inf', [ 9**9**9 ] ], [ '-Inf', [ -9**9**9 ] ], [ 'nan', ['nan'] ] ) {
    my ( $label, $vector ) = @$case;
    my $search = MCP::Data::Search->new(
      backend  => $backend,
      embedder => Local::Embedder->new( result => sub { [@$vector] } ),
    );
    is code_of( error_of { $search->search( $kontakt, $text{q_ada}, 10, undef ) } ),
      'embedding_failed', $label.' -> embedding_failed';
  }
};

subtest 'unreadable record keeps its index entry' => sub {
  my ( $dir, $backend ) = setup();
  my $search = MCP::Data::Search->new( backend => $backend, embedder => fake() );
  index_all( $search, $backend );
  my $hash = hashes($backend)->{'0002'};

  path( $dir, 'kontakt', '0002.yaml' )->spew_utf8("name: [nicht zu\n  : :\n");
  my $warnings = $search->sync($kontakt);
  ok( ( grep { $_->{id} eq '0002' } @$warnings ), 'warning for 0002' ) or diag explain $warnings;
  is hashes($backend)->{'0002'}, $hash, '0002 keeps its index entry';
};

subtest 'index_record rebuilds the index on a model change' => sub {
  my ( $dir, $backend ) = setup();
  index_all( MCP::Data::Search->new( backend => $backend, embedder => fake() ), $backend );
  is $backend->vector_state('kontakt')->{model}, 'fake-1', 'index starts with fake-1';

  my $search2 = MCP::Data::Search->new( backend => $backend, embedder => fake( model => 'fake-2' ) );
  is $search2->index_record( $kontakt, '0001', $data{'0001'} ), undef, 'no warning';
  my $state = $backend->vector_state('kontakt');
  is $state->{model}, 'fake-2', 'index has the new model';
  is_deeply [ keys %{ $state->{hashes} } ], ['0001'], 'only the newly embedded record';
};

subtest 'index_record rebuilds the index on a length change under the same model' => sub {
  my ( $dir, $backend ) = setup();
  index_all( MCP::Data::Search->new( backend => $backend, embedder => fake() ), $backend );
  is $backend->vector_state('kontakt')->{dimensions}, 3, 'index starts at length 3';

  my $fake4d = MCP::Data::Test::FakeEmbedder->new( vectors => \%vectors_4d );    # model fake-1 too
  my $search4d = MCP::Data::Search->new( backend => $backend, embedder => $fake4d );
  is $search4d->index_record( $kontakt, '0001', $data{'0001'} ), undef, 'no warning';
  my $state = $backend->vector_state('kontakt');
  is $state->{model}, 'fake-1', 'same model';
  is $state->{dimensions}, 4, 'index has the new length';
  is_deeply [ keys %{ $state->{hashes} } ], ['0001'], 'rebuilt: only the newly embedded record';
};

subtest 'embedder error text keeps " at " inside the message' => sub {
  my ( $dir, $backend ) = setup();
  my $search = MCP::Data::Search->new(
    backend  => $backend,
    embedder => Local::Embedder->new(
      result => sub { die "request failed at host api.example: 401 at /x/HTTP.pm line 88.\n" },
    ),
  );
  my $err = error_of { $search->search( $kontakt, $text{q_ada}, 10, undef ) };
  is code_of($err), 'embedding_failed', 'search -> embedding_failed';
  is blessed $err ? $err->message : '',
    'embedding the search text failed: request failed at host api.example: 401',
    'search: status code kept, file path cut';

  my $warnings = $search->sync($kontakt);
  is_deeply [ map { $_->{reason} } @$warnings ],
    [ ('embedding failed: request failed at host api.example: 401') x 3 ],
    'sync: status code kept, file path cut' or diag explain $warnings;
};

subtest 'real MCP::Data::Embedder fails: "embedding failed" said once' => sub {
  my $dir = Path::Tiny->tempdir;
  my $backend = MCP::Data::Backend::YAML->new( dir => "$dir" );
  $backend->save_type($kontakt);
  $backend->create_record( 'kontakt', '0001', $data{'0001'} );
  my $search = MCP::Data::Search->new(
    backend  => $backend,
    embedder => MCP::Data::Embedder->new( engine => Local::DyingEngine->new ),
  );

  is_deeply [ map { $_->{reason} } @{ $search->sync($kontakt) } ], ['embedding failed: boom'],
    'sync warning: prefix once';
  my $err = error_of { $search->search( $kontakt, $text{q_ada}, 10, undef ) };
  is code_of($err), 'embedding_failed', 'search -> embedding_failed';
  is blessed $err ? $err->message : '', 'embedding the search text failed: boom',
    'search error: no second "embedding failed"';
};

#### embedder error text: no path ever ########################################
# The engines below live in files under a temporary directory, so every
# "at FILE line N" Perl adds carries a real absolute path. Local::Embedder
# passes the raw error on, so Search cleans it itself.

sub engine_in {
  my ( $dir, $package, $code ) = @_;
  ( my $file = $package.'.pm' ) =~ s{::}{/}g;
  path( $dir, $file )->touchpath->spew_utf8($code);
  local @INC = ( "$dir", @INC );
  require $file;
  return $package->new;
}

sub search_failing_with {
  my ( $backend, $result ) = @_;
  return MCP::Data::Search->new(
    backend  => $backend,
    embedder => Local::Embedder->new( result => $result ),
  );
}

# search error and sync warnings of a search whose embedder fails
sub messages_of {
  my ( $search ) = @_;
  my $err = error_of { $search->search( $kontakt, $text{q_ada}, 10, undef ) };
  return (
    code_of($err),
    blessed $err ? $err->message : '',
    [ map { $_->{reason} } @{ $search->sync($kontakt) } ],
  );
}

sub path_free_ok {
  my ( $messages, $dir, $label ) = @_;
  my @parts = grep { length >= 3 } split m{/| at }, "$dir";
  for my $message (@$messages) {
    unlike $message, qr{/}, $label.': no "/"';
    unlike $message, qr/line \d/, $label.': no "line N"';
    is_deeply [ grep { index( $message, $_ ) >= 0 } @parts ], [], $label.': no part of the path';
  }
}

subtest 'nested croak: both "at FILE line N" cut' => sub {
  my ( $data_dir, $backend ) = setup();
  my $dir = Path::Tiny->tempdir;
  my $engine = engine_in( $dir, 'Local::Nested::Engine', <<'PERL' );
package Local::Nested::Client;
use Carp qw( croak );
sub _connect { die 'connection refused' }
sub request {
  my $in = eval { _connect(); 1 } ? '' : $@;
  chomp $in;
  croak 'embedding request failed: '.$in;
}
package Local::Nested::Engine;
sub new { bless {}, shift }
sub embedding_model { 'nested-1' }
sub simple_embedding { Local::Nested::Client->request }
1;
PERL
  my $raw = error_of { $engine->simple_embedding('x') };
  like $raw, qr{\A\Qembedding request failed: connection refused at \E/.+ line \d+\. at /.+ line \d+\.$},
    'fixture: the engine error carries two "at FILE line N"' or diag $raw;

  my ( $code, $message, $reasons ) =
    messages_of( search_failing_with( $backend, sub { $engine->simple_embedding( $_[0] ) } ) );
  is $code, 'embedding_failed', 'search -> embedding_failed';
  is $message, 'embedding the search text failed: embedding request failed: connection refused',
    'search: exact message';
  is_deeply $reasons, [ ('embedding failed: embedding request failed: connection refused') x 3 ],
    'sync: exact warnings' or diag explain $reasons;
  path_free_ok( [ $message, @$reasons ], $dir, 'nested croak' );
};

subtest 'path containing " at ": no part of it in the message' => sub {
  my ( $data_dir, $backend ) = setup();
  my $dir = path( Path::Tiny->tempdir, 'look at me' );
  my $engine = engine_in( $dir, 'Local::AtPath::Engine', <<'PERL' );
package Local::AtPath::Engine;
sub new { bless {}, shift }
sub embedding_model { 'at-1' }
sub simple_embedding { die 'connection refused' }
1;
PERL
  my $raw = error_of { $engine->simple_embedding('x') };
  like $raw, qr{ at /.+/look at me/.+ line \d+\.$}, 'fixture: the path has " at " in it' or diag $raw;

  my ( $code, $message, $reasons ) =
    messages_of( search_failing_with( $backend, sub { $engine->simple_embedding( $_[0] ) } ) );
  is $code, 'embedding_failed', 'search -> embedding_failed';
  is $message, 'embedding the search text failed: connection refused', 'search: exact message';
  is_deeply $reasons, [ ('embedding failed: connection refused') x 3 ], 'sync: exact warnings'
    or diag explain $reasons;
  path_free_ok( [ $message, @$reasons ], $dir, 'path with " at "' );
};

subtest 'Moo "at reader X (defined at FILE line N) line N" cut whole' => sub {
  my ( $data_dir, $backend ) = setup();
  my $moo = 'Langertha::Engine::OpenAI requires LANGERTHA_OPENAI_API_KEY or api_key set';
  my ( $code, $message, $reasons ) = messages_of( search_failing_with( $backend, sub {
    die $moo.' at reader Langertha::Engine::OpenAIBase::api_key (defined at /x/Y.pm line 12) line 30.'."\n";
  } ) );
  is $code, 'embedding_failed', 'search -> embedding_failed';
  is $message, 'embedding the search text failed: '.$moo, 'search: nothing after "set"';
  is_deeply $reasons, [ ( 'embedding failed: '.$moo ) x 3 ], 'sync: nothing after "set"'
    or diag explain $reasons;
};

subtest 'every location form cut, text between locations kept' => sub {
  my %case = (
    'drive letter, no .pm'          => [ "boom at C:\\x\\run line 3.\n", 'boom' ],
    '(eval N)'                      => [ "boom at (eval 12) line 1.\n",  'boom' ],
    'two Moo forms in one line'     => [
      'a at reader C::d (defined at /p/Q.pm line 3) line 4.'
        .' b at reader E::f (defined at /p/R.pm line 5) line 6.'."\n",
      'a b',
    ],
    'text between two locations'    => [
      "inner at /a/I.pm line 1. outer at /b/O.pm line 2.\n", 'inner outer',
    ],
  );
  for my $label ( sort keys %case ) {
    my ( $raw, $want ) = @{ $case{$label} };
    my ( $data_dir, $backend ) = setup();
    my ( $code, $message, $reasons ) = messages_of( search_failing_with( $backend, sub { die $raw } ) );
    is $code, 'embedding_failed', $label.': search -> embedding_failed';
    is $message, 'embedding the search text failed: '.$want, $label.': search, exact message';
    is_deeply $reasons, [ ( 'embedding failed: '.$want ) x 3 ], $label.': sync, exact warnings'
      or diag explain $reasons;
  }
};

subtest '"embedding failed: " dropped only at the start' => sub {
  my ( $data_dir, $backend ) = setup();

  # Any embedder may throw embedding_failed; this one without the prefix.
  my ( $code, $message, $reasons ) = messages_of( search_failing_with( $backend, sub {
    MCP::Data::Error->throw( code => 'embedding_failed', message => 'foo embedding failed: bar' );
  } ) );
  is $code, 'embedding_failed', 'search -> embedding_failed';
  is $message, 'embedding the search text failed: foo embedding failed: bar',
    'search: inner "embedding failed: " kept';
  is_deeply $reasons, [ ('embedding failed: foo embedding failed: bar') x 3 ],
    'sync: inner "embedding failed: " kept' or diag explain $reasons;

  # Through MCP::Data::Embedder: its own prefix goes, the engine's text stays.
  ( $code, $message, $reasons ) = messages_of( MCP::Data::Search->new(
    backend  => $backend,
    embedder => MCP::Data::Embedder->new(
      engine => Local::Engine::Says->new( text => "foo embedding failed: bar\n" ),
    ),
  ) );
  is $message, 'embedding the search text failed: foo embedding failed: bar',
    'real embedder, search: inner "embedding failed: " kept';
  is_deeply $reasons, [ ('embedding failed: foo embedding failed: bar') x 3 ],
    'real embedder, sync: inner "embedding failed: " kept' or diag explain $reasons;
};

subtest 'sync on a type without embed' => sub {
  my ( $dir, $backend ) = setup();
  $backend->save_type($firma);
  $backend->create_record( 'firma', 'analytical', { name => 'Analytical Engines' } );
  my $search = MCP::Data::Search->new( backend => $backend, embedder => fake() );
  is_deeply $search->sync($firma), [], 'returns []';
  ok !-e path( $dir, 'firma', '_index.yaml' ), 'no _index.yaml written';
};

subtest 'type without embed -> not_searchable' => sub {
  my ( $dir, $backend ) = setup();
  $backend->save_type($firma);
  my $search = MCP::Data::Search->new( backend => $backend, embedder => fake() );
  is code_of( error_of { $search->search( $firma, 'x', 10, undef ) } ), 'not_searchable';
};

#### error text: relative locations, kept text, long lines (k25) ##############

subtest 'relative locations and other location forms cut, plain text kept' => sub {
  my %case = (
    'relative, no ending'           => [ "boom at bin/mcp-data line 3.\n",  'boom' ],
    './x'                           => [ "boom at ./x line 3.\n",           'boom' ],
    '../x/script'                   => [ "boom at ../x/script line 3.\n",   'boom' ],
    '.pmc ending'                   => [ "boom at x/Foo.pmc line 3.\n",     'boom' ],
    'message starts with a location' => [ "at /only.pm line 1.\n",          'unknown error' ],
    'folder name with " line N"'    => [ "boom at /tmp/x line 5 y/Foo.pm line 7.\n", 'boom' ],
    'folder " line N", text after'  => [
      "boom at /QZ/x line 5 y/Foo.pm line 7 during global destruction.\n", 'boom',
    ],
    'bare Foo.pmc'                  => [ "boom at Foo.pmc line 3.\n",       'boom' ],
    'at host: kept whole'           => [
      "unauthorized at host api.example: 401\n", 'unauthorized at host api.example: 401',
    ],
    'look at the docs: kept'        => [ "look at the docs\n", 'look at the docs' ],
  );
  for my $label ( sort keys %case ) {
    my ( $raw, $want ) = @{ $case{$label} };
    my ( $data_dir, $backend ) = setup();
    my ( $code, $message, $reasons ) = messages_of( search_failing_with( $backend, sub { die $raw } ) );
    is $code, 'embedding_failed', $label.': search -> embedding_failed';
    is $message, 'embedding the search text failed: '.$want, $label.': search, exact message';
    is_deeply $reasons, [ ( 'embedding failed: '.$want ) x 3 ], $label.': sync, exact warnings'
      or diag explain $reasons;
  }
};

# messages_of, or ( 'timed out after 30 s' ) when the hang guard fires; that
# code is no 'embedding_failed', so the case fails. No wall-clock limit is
# asserted: 30 s only stops a hang. messages_of catches the search error
# itself, so the alarm is set again after it fires: each later error text
# gets 1 s more, at most.
sub messages_guarded {
  my ( $search ) = @_;
  my $timed_out = 0;
  local $SIG{ALRM} = sub { $timed_out = 1; alarm 1; die "timed out\n" };
  alarm 30;
  my @messages = eval { messages_of($search) };
  alarm 0;
  return $timed_out ? ( 'timed out after 30 s' ) : @messages;
}

subtest 'long first line: search and sync cut to 2000 characters, no path' => sub {
  my %case = (
    # " at /a" looks like the start of a location but no " line N" ever
    # follows; from the first such " at " to the end everything goes. The
    # hang guard covers the line that once took quadratic time.
    'no location'        => [ ( 'x at /a line x' x 30_000 )."\n", qr/\Ax\z/, 1 ],
    # words, not one long word: the word the cut breaks off is dropped (k45)
    'ends in a location' => [ ( 'x ' x 200_000 )." at /home/secret/Foo.pm line 3.\n", qr/\A(?:x )*x\z/, 0 ],
  );
  for my $label ( sort keys %case ) {
    my ( $raw, $want, $guard ) = @{ $case{$label} };
    my ( $data_dir, $backend ) = setup();
    my $search = search_failing_with( $backend, sub { die $raw } );
    my ( $code, $message, $reasons ) = $guard ? messages_guarded($search) : messages_of($search);
    is $code, 'embedding_failed', $label.': search -> embedding_failed';
    my $search_prefix = 'embedding the search text failed: ';
    my $sync_prefix   = 'embedding failed: ';
    $message //= '';
    ok length $message <= length($search_prefix) + 2000,
      $label.': search message at most prefix + 2000 characters' or diag length $message;
    like $message =~ s/\A\Q$search_prefix\E//r, $want, $label.': search message: the expected engine text';
    is ref $reasons eq 'ARRAY' ? scalar @$reasons : 0, 3, $label.': three sync warnings';
    for my $reason ( ref $reasons eq 'ARRAY' ? @$reasons : () ) {
      ok length $reason <= length($sync_prefix) + 2000,
        $label.': sync warning at most prefix + 2000 characters' or diag length $reason;
      like $reason =~ s/\A\Q$sync_prefix\E//r, $want, $label.': sync warning: the expected engine text';
    }
    if ( $label eq 'ends in a location' ) {
      unlike $_, qr{/|secret}, $label.': no part of the path' for $message, @{ $reasons || [] };
    }
  }
};

# Search error and sync warnings for an embedder that dies with $raw: each is
# an embedding_failed text with no "/", "\" and no part of a QZ or secret path.
sub path_free_messages_ok {
  my ( $raw, $label ) = @_;
  my ( $data_dir, $backend ) = setup();
  my ( $code, $message, $reasons ) =
    messages_guarded( search_failing_with( $backend, sub { die $raw } ) );
  is $code, 'embedding_failed', $label.': search -> embedding_failed, no hang';
  is ref $reasons eq 'ARRAY' ? scalar @$reasons : 0, 3, $label.': three sync warnings';
  for my $text ( $message // '', ref $reasons eq 'ARRAY' ? @$reasons : () ) {
    # a run of y holds no path; shortened, a failure shows only the rest
    my $short = $text =~ s/y{10,}/y.../r;
    unlike $short, qr{[/\\]}, $label.': no "/" or "\"';
    unlike $short, qr/QZ|secret/, $label.': no part of the path';
  }
}

subtest 'cut at 2000 characters through a location: no part of its path' => sub {
  for my $location (
    ' at /home/secret/Foo.pm line 3.',
    ' at /a line 5 b/F.pm line 3.',
    ' at /QZ/my line notes/QZFoo.pm line 3.',
  ) {
    for my $lead ( 2000 - length($location) .. 1999 ) {
      path_free_messages_ok( ( 'y' x $lead ).$location." more text\n",
        '"'.$location.'" cut after '.( 2000 - $lead ).' characters' );
    }
  }
  path_free_messages_ok( ( 'y' x 1968 )." at /QZ/x line 5 QZ/Foo.pm line 7.\n",
    'cut inside the line N of a folder named like "x line 5"' );
};

subtest '@INC list: cut through it, or with ")" in a directory: no path' => sub {
  my $missing = q{Can't locate X.pm in @INC (you may need to install the X module)};
  my $raw_cut = $missing.' (@INC entries checked: '
    .join( ' ', map { '/QZ/lib'.$_ } 1 .. 400 ).') at /QZ/E.pm line 3.'."\n";
  ok length $raw_cut > 3000 && index( $raw_cut, '(@INC' ) < 2000
    && index( $raw_cut, ') at ' ) > 2000, 'fixture: the cut at 2000 lands inside the list';
  path_free_messages_ok( $raw_cut, 'list cut at 2000 characters' );
  path_free_messages_ok( $missing.' (@INC contains: /QZ/a(1)/lib /QZ/b) at /QZ/c/E.pm line 3.'."\n",
    'directory with ")"' );
};

#### error text: locations without "/" first, "line 3.5/", kept text (k27) ####

subtest 'location kinds and kept text: search and sync, exact text' => sub {
  my %case = (
    # the safety net also takes a relative location with no end left
    'relative, folder " line N", global destruction' => [
      "boom at QZ/x line 5 QZ/F.pm line 7 during global destruction.\n", 'boom',
    ],
    # "line 3.5/lib" is no end: a folder name goes on after the dot
    '"line 3.5/" inside the path'  => [ "boom at /opt/app line 3.5/lib/F.pm line 7.\n", 'boom' ],
    'text after the location kept' => [ "boom at /QZ/F.pm line 3, <\$fh> line 3.\n", 'boom, <$fh> line 3.' ],
    'text between two locations'   => [
      "boom at /QZ/a line 3. Then more at /QZ/x line 4.\n", 'boom Then more',
    ],
    # every location goes in the main pass, so text after the second stays
    'text after the second location kept' => [
      "boom at /QZ/a line 3. Then more at /QZ/F.pm line 4, <\$fh> line 3.\n",
      'boom Then more, <$fh> line 3.',
    ],
  );
  for my $label ( sort keys %case ) {
    my ( $raw, $want ) = @{ $case{$label} };
    my ( $data_dir, $backend ) = setup();
    my ( $code, $message, $reasons ) = messages_of( search_failing_with( $backend, sub { die $raw } ) );
    is $code, 'embedding_failed', $label.': search -> embedding_failed';
    is $message, 'embedding the search text failed: '.$want, $label.': search, exact message';
    is_deeply $reasons, [ ( 'embedding failed: '.$want ) x 3 ], $label.': sync, exact warnings'
      or diag explain $reasons;
  }
};

subtest 'cut at 2000 characters through a location not starting with "/": no path' => sub {
  for my $location (
    ' at ../x/script line 3.',
    ' at bin/mcp-data line 3.',
    ' at C:\\x\\run line 3.',
    ' at (eval 12)[/x/Foo.pm:5] line 3.',
  ) {
    for my $lead ( 2000 - length($location) .. 1999 ) {
      path_free_messages_ok( ( 'y' x $lead ).$location." more text\n",
        '"'.$location.'" cut after '.( 2000 - $lead ).' characters' );
    }
  }
};

#### error text: paths inside the message text (k35) #########################
# Every path-like word left after the locations are gone becomes "[path]";
# http(s) URLs stay whole, punctuation around the path stays.

subtest 'paths in the message text: search and sync, exact text' => sub {
  my %case = (
    'absolute path before ":"'   => [
      "cannot open /home/me/secret.key: No such file\n", 'cannot open [path]: No such file',
    ],
    'quoted absolute path'       => [
      qq{cannot open "/x/y": No such file\n}, 'cannot open "[path]": No such file',
    ],
    '../ and drive with "\\"'    => [
      "bad ../etc/passwd and C:\\Users\\me\\k.txt\n", 'bad [path] and [path]',
    ],
    'relative, "/" between words' => [
      "failed in lib/Foo/Bar.pm somewhere\n", 'failed in [path] somewhere',
    ],
    'https URL kept whole'       => [
      "Can't connect to https://api.example.com/v1/embeddings\n",
      "Can't connect to https://api.example.com/v1/embeddings",
    ],
    'location removal still first' => [ "boom at /x/F.pm line 3.\n", 'boom' ],
    # k45: a one-sided or lone separator is a path; a kept URL loses its
    # user:password@ and query
    '"/" on one side, inside a word' => [ "cannot create cache/ or data-/-QZ\n", 'cannot create [path] or [path]' ],
    'URL without user and query'   => [
      "GET https://u:QZ\@h.example/v1?key=QZ failed\n", 'GET https://h.example/v1 failed',
    ],
  );
  for my $label ( sort keys %case ) {
    my ( $raw, $want ) = @{ $case{$label} };
    my ( $data_dir, $backend ) = setup();
    my ( $code, $message, $reasons ) = messages_of( search_failing_with( $backend, sub { die $raw } ) );
    is $code, 'embedding_failed', $label.': search -> embedding_failed';
    is $message, 'embedding the search text failed: '.$want, $label.': search, exact message';
    is_deeply $reasons, [ ( 'embedding failed: '.$want ) x 3 ], $label.': sync, exact warnings'
      or diag explain $reasons;
  }
};

subtest 'paths in the message text through MCP::Data::Embedder: search and sync' => sub {
  my ( $data_dir, $backend ) = setup();
  my ( $code, $message, $reasons ) = messages_of( MCP::Data::Search->new(
    backend  => $backend,
    embedder => MCP::Data::Embedder->new(
      engine => Local::Engine::Says->new( text => "cannot open /home/QZ/secret.key: No such file\n" ),
    ),
  ) );
  is $code, 'embedding_failed', 'search -> embedding_failed';
  is $message, 'embedding the search text failed: cannot open [path]: No such file',
    'search: exact message';
  is_deeply $reasons, [ ('embedding failed: cannot open [path]: No such file') x 3 ],
    'sync: exact warnings' or diag explain $reasons;
};

subtest 'line of 2000 characters full of paths: search and sync, no path' => sub {
  path_free_messages_ok( ( '/QZ/a/b ' x 400 )."\n",   'absolute paths, spaced' );
  path_free_messages_ok( ( 'QZ/a' x 1000 )."\n",      'one long relative word' );
  path_free_messages_ok( ( 'C:\\QZ\\b ' x 400 )."\n", 'backslash paths' );
  path_free_messages_ok( ( 'a/' x 3000 )."\n",        '"/" runs and words' );
};

done_testing;
