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

done_testing;
