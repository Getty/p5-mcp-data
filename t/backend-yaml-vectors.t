use strict;
use warnings;
use Test::More;
use Digest::SHA qw( sha256_hex );
use JSON::MaybeXS qw( JSON );
use Path::Tiny qw( tempdir );
use YAML::PP;

use MCP::Data::Backend::YAML;
use MCP::Data::Role::Backend::Vectors;
use MCP::Data::Type;

my $type = MCP::Data::Type->from_definition( {
  name   => 'kontakt',
  fields => { name => { type => 'string', required => JSON->true } },
  embed  => [ qw( name ) ],
} );

my $tmp     = tempdir();
my $dir     = $tmp->child('data');
my $backend = MCP::Data::Backend::YAML->new( dir => $dir->stringify );

ok( $backend->does('MCP::Data::Role::Backend::Vectors'),
  'the YAML backend does MCP::Data::Role::Backend::Vectors, so the contract runs its vectors subtest' );

$backend->save_type($type);
$backend->create_record( 'kontakt', '0001', { name => 'Ada' } );
$backend->create_record( 'kontakt', '0002', { name => 'Charles' } );

my %hash = ( '0001' => sha256_hex("name: Ada\n"), '0002' => sha256_hex("name: Charles\n") );
$backend->reset_vectors( 'kontakt', 'fake-1', 3 );
$backend->put_vector( 'kontakt', '0001', $hash{'0001'}, [ 1, 0, 0 ] );
$backend->put_vector( 'kontakt', '0002', $hash{'0002'}, [ 0.6, 0.8, 0 ] );

my $kdir  = $dir->child('kontakt');
my $index = $kdir->child('_index.yaml');
my $yaml  = YAML::PP->new( boolean => 'JSON::PP' );

subtest '_index.yaml has the form of the design' => sub {
  ok( -f $index, 'kontakt/_index.yaml exists' );
  my $doc = $yaml->load_file( $index->stringify );
  is_deeply( [ sort keys %$doc ], [ qw( dimensions model records ) ], 'top-level keys: model, dimensions, records' );
  is( $doc->{model}, 'fake-1', 'model' );
  ok( $doc->{dimensions} == 3, 'dimensions' );
  is_deeply( [ sort keys %{ $doc->{records} } ], [ qw( 0001 0002 ) ], 'one entry per id' );
  is_deeply( [ sort keys %{ $doc->{records}{'0001'} } ], [ qw( hash vector ) ], 'an entry has hash and vector' );
  is( $doc->{records}{'0001'}{hash}, $hash{'0001'}, 'hash of 0001' );
  my $v = $doc->{records}{'0002'}{vector};
  ok( ref $v eq 'ARRAY' && @$v == 3 && $v->[0] == 0.6 && $v->[1] == 0.8 && $v->[2] == 0, 'vector of 0002' );
};

subtest 'record files hold no vector' => sub {
  for my $id (qw( 0001 0002 )) {
    my $doc = $yaml->load_file( $kdir->child( $id.'.yaml' )->stringify );
    is_deeply( [ sort keys %$doc ], [ qw( name ) ], $id.'.yaml holds only its fields' );
  }
};

subtest 'delete_record leaves the index entry' => sub {
  $backend->create_record( 'kontakt', '0003', { name => 'Grace' } );
  $backend->put_vector( 'kontakt', '0003', sha256_hex("name: Grace\n"), [ 0, 1, 0 ] );
  $backend->delete_record( 'kontakt', '0003' );
  ok( exists $backend->vector_state('kontakt')->{hashes}{'0003'},
    'the entry stays; MCP::Data::Search removes it' );
};

subtest 'a broken _index.yaml reads as the empty state' => sub {
  $index->spew_utf8("model: [kaputt\n  : :\n");
  my $state = eval { $backend->vector_state('kontakt') };
  is( $@, '', 'vector_state does not die' );
  is_deeply( $state, { model => undef, dimensions => undef, hashes => {} }, 'the state is empty' );
};

subtest 'delete_type removes _index.yaml' => sub {
  $backend->reset_vectors( 'kontakt', 'fake-1', 3 );
  $backend->put_vector( 'kontakt', '0001', $hash{'0001'}, [ 1, 0, 0 ] );
  ok( -f $index, 'the index exists again' );
  $backend->delete_record( 'kontakt', $_ ) for qw( 0001 0002 );
  $backend->delete_type('kontakt');
  ok( !-e $index, '_index.yaml is gone' );
  is_deeply( $backend->type_names, [], 'the type is gone' );
};

done_testing;
