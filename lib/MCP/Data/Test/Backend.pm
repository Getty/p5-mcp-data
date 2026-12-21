package MCP::Data::Test::Backend;
# ABSTRACT: Contract test every MCP::Data backend has to pass

use strict;
use warnings;
use utf8;

use Carp qw( croak );
use Digest::SHA qw( sha256_hex );
use Exporter qw( import );
use JSON::MaybeXS qw( JSON );
use Scalar::Util qw( blessed );
use Test::More import => [ qw( diag is is_deeply note ok plan subtest ) ];

use MCP::Data::Filter;
use MCP::Data::Type;

our $VERSION = '0.001';

our @EXPORT = qw( backend_ok );

#### Entry point

sub backend_ok {
  my ( $factory, $name, %opt ) = @_;
  croak __PACKAGE__.'::backend_ok needs a code ref that builds a fresh, empty backend'
    unless ref $factory eq 'CODE';
  my @unknown = grep { $_ ne 'break_type' && $_ ne 'break_record' } sort keys %opt;
  croak __PACKAGE__.'::backend_ok unknown option '.join( ', ', @unknown ) if @unknown;
  for my $option (qw( break_type break_record )) {
    croak __PACKAGE__.'::backend_ok option '.$option.' needs a code ref'
      if exists $opt{$option} && ref $opt{$option} ne 'CODE';
  }
  $name //= 'backend';
  local $Test::Builder::Level = $Test::Builder::Level + 1;
  return subtest 'backend contract: '.$name => sub {
    subtest types      => sub { _test_types( $factory->() ) };
    subtest unreadable => sub { _test_unreadable( $factory->(), @opt{qw( break_type break_record )} ) };
    subtest records    => sub { _test_records( $factory->() ) };
    subtest characters => sub { _test_characters( $factory->() ) };
    subtest names      => sub { _test_names( $factory->() ) };
    subtest find       => sub { _test_find($factory) };
    subtest vectors    => sub { _test_vectors( $factory->() ) };
  };
}

#### Fixtures
# Every call builds fresh values: a backend may stringify what it writes, and the
# expected side must keep its numbers numbers.

sub _kontakt_definition {
  return {
    name        => 'kontakt',
    description => 'Menschen, mit denen wir zu tun haben',
    fields      => {
      name       => { type => 'string', required => JSON->true },
      geburtstag => { type => 'date' },
      firma      => { type => 'ref', ref_type => 'firma' },
      tags       => { type => 'list', items => 'string' },
      alter      => { type => 'integer' },
      groesse    => { type => 'number' },
      aktiv      => { type => 'boolean' },
    },
    embed => [ qw( name tags ) ],
  };
}

sub _firma_definition {
  return {
    name   => 'firma',
    fields => {
      name => { type => 'string', required => JSON->true },
    },
  };
}

sub _ada {
  return {
    name       => 'Ada Lovelace',
    geburtstag => '1815-12-10',
    firma      => 'analytical',
    tags       => [ qw( mathematik london ) ],
    alter      => 36,
    groesse    => 1.5,
    aktiv      => JSON->true,
  };
}

sub _ada_updated {
  return {
    name  => 'Ada King',
    alter => 37,
    aktiv => JSON->false,
  };
}

sub _find_records {
  return (
    '0001' => { name => 'Ada Lovelace',    firma => 'analytical', tags => [ qw( mathematik london ) ],     alter => 36 },
    '0002' => { name => 'Charles Babbage', firma => 'analytical', tags => [ qw( mathematik ) ],            alter => 79 },
    '0003' => { name => 'Grace Hopper',    firma => 'navy',       tags => [ qw( informatik ) ],            alter => 85 },
    '0004' => { name => 'Alan Turing',                            tags => [ qw( mathematik informatik ) ], alter => 41 },
    '0005' => { name => 'Konrad Zuse',     firma => 'zuse',                                                alter => 85 },
  );
}

sub _kontakt { MCP::Data::Type->from_definition( _kontakt_definition() ) }
sub _firma   { MCP::Data::Type->from_definition( _firma_definition() ) }

#### Helpers

sub _json { JSON::MaybeXS->new( canonical => 1, convert_blessed => 1, allow_nonref => 1 ) }

# JSON text shows what a client gets: a number stays a number, a string a string,
# a boolean true/false. Encode a freshly fetched value before anything else reads it.
sub _same_json {
  my ( $got, $expected, $label ) = @_;
  local $Test::Builder::Level = $Test::Builder::Level + 1;
  my $json = _json();
  return is( $json->encode($got), $json->encode($expected), $label );
}

sub _error_of {
  my ( $code ) = @_;
  my $ok  = eval { $code->(); 1 };
  my $err = $@;
  return $ok ? undef : $err;
}

sub _throws {
  my ( $code, $expected, $label ) = @_;
  local $Test::Builder::Level = $Test::Builder::Level + 1;
  my $err = _error_of($code);
  my $got = blessed($err) && $err->isa('MCP::Data::Error') ? $err->code : undef;
  return is( $got, $expected, $label )
    || diag( defined $err ? 'exception: '.$err : 'no exception' );
}

sub _lives {
  my ( $code, $label ) = @_;
  local $Test::Builder::Level = $Test::Builder::Level + 1;
  my $err = _error_of($code);
  return ok( !defined $err, $label ) || diag( 'exception: '.$err );
}

sub _ids { [ map { $_->{id} } @{ $_[0] } ] }

sub _scores_ok {
  my ( $got, $expected, $label ) = @_;
  local $Test::Builder::Level = $Test::Builder::Level + 1;
  is_deeply( _ids($got), [ map { $_->[0] } @$expected ], $label.': ids in order' );
  for my $i ( 0 .. $#$expected ) {
    my $score = $got->[$i] ? $got->[$i]{score} : undef;
    ok( defined $score && abs( $score - $expected->[$i][1] ) < 1e-9,
      $label.': score of '.$expected->[$i][0].' is '.$expected->[$i][1] )
      || diag( 'got score '.( $score // 'undef' ) );
  }
}

#### types

sub _test_types {
  my ( $backend ) = @_;

  is_deeply( $backend->type_names, [], 'an empty backend has no types' );
  is( $backend->load_type('gibtsnicht'), undef, 'load_type of an unknown type is undef' );

  my $kontakt = _kontakt();
  $backend->save_type($kontakt);
  my $loaded = $backend->load_type('kontakt');
  ok( blessed($loaded) && $loaded->isa('MCP::Data::Type'), 'load_type returns an MCP::Data::Type' );
  _same_json( $loaded->to_definition, _kontakt()->to_definition, 'saved definition comes back the same' );
  is_deeply( $backend->load_type('kontakt')->to_definition, _kontakt()->to_definition,
    'saved definition comes back the same (is_deeply)' );

  $backend->save_type( _firma() );
  is_deeply( $backend->type_names, [ qw( firma kontakt ) ], 'type_names is sorted' );

  my $changed = _kontakt_definition();
  $changed->{description} = 'geändert';
  $changed->{fields}{notiz} = { type => 'string' };
  $backend->save_type( MCP::Data::Type->from_definition($changed) );
  _same_json( $backend->load_type('kontakt')->to_definition,
    MCP::Data::Type->from_definition($changed)->to_definition, 'save_type replaces a type' );
  is_deeply( $backend->type_names, [ qw( firma kontakt ) ], 'replacing does not add a type' );

  $backend->delete_type('firma');
  is_deeply( $backend->type_names, [ qw( kontakt ) ], 'delete_type removes the type' );
  is( $backend->load_type('firma'), undef, 'a deleted type loads as undef' );
  is( $backend->count_records('kontakt'), 0, 'a new type has no records' );
}

#### unreadable (only with a break_type hook)

sub _test_unreadable {
  my ( $backend, $break_type, $break_record ) = @_;
  plan skip_all => 'no break_type or break_record hook given to backend_ok, so unreadable_type and unreadable_record are not checked'
    unless $break_type || $break_record;

  if ($break_type) {
    $backend->save_type( _kontakt() );
    $backend->save_type( _firma() );
    $break_type->( $backend, 'kontakt' );

    _throws( sub { $backend->load_type('kontakt') }, 'unreadable_type',
      'load_type of a broken definition throws unreadable_type' );
    is_deeply( $backend->type_names, [ qw( firma kontakt ) ], 'type_names still lists the broken type' );
  }

  if ($break_record) {
    my $type = _firma();
    $backend->save_type($type);
    $backend->create_record( 'firma', $_, { name => 'Firma '.$_ } ) for qw( 0001 0002 0003 );
    $break_record->( $backend, 'firma', '0002' );

    _throws( sub { $backend->get_record( 'firma', '0002' ) }, 'unreadable_record',
      'get_record of a broken record throws unreadable_record' );
    my $found = eval { $backend->find_records( $type, undef ) };
    ok( $found, 'find_records lives with a broken record' ) or diag( 'exception: '.$@ );
    is_deeply( _ids( $found->{records} ), [ qw( 0001 0003 ) ], 'find_records returns the readable records' )
      if $found;
    is_deeply( [ map { $_->{id} } @{ $found->{warnings} // [] } ], ['0002'], 'and names the broken one in warnings' )
      if $found;
    is_deeply( $backend->get_record( 'firma', '0001' ), { name => 'Firma 0001' }, 'a readable record is untouched' );
  }
}

#### records

sub _test_records {
  my ( $backend ) = @_;
  $backend->save_type( _kontakt() );

  is( $backend->count_records('kontakt'), 0, 'count_records of an empty type is 0' );

  is( $backend->create_record( 'kontakt', undef, _ada() ), '0001', 'first id is 0001' );
  _same_json( $backend->get_record( 'kontakt', '0001' ), _ada(),
    'get_record returns the same data: strings, numbers, booleans, lists' );
  is_deeply( $backend->get_record( 'kontakt', '0001' ), _ada(), 'get_record returns the same data (is_deeply)' );
  my $got = $backend->get_record( 'kontakt', '0001' );
  ok( $got->{aktiv}, 'true stays true' );

  is( $backend->create_record( 'kontakt', undef, { name => 'Zwei' } ), '0002', 'second id is 0002' );
  is( $backend->create_record( 'kontakt', 'analytical', { name => 'Analytical' } ), 'analytical',
    'a given id is used' );
  is( $backend->create_record( 'kontakt', '0007', { name => 'Sieben' } ), '0007', 'a given numeric id is used' );
  is( $backend->create_record( 'kontakt', undef, { name => 'Acht' } ), '0008',
    'next id is the highest numeric id + 1, other ids do not count' );
  is( $backend->create_record( 'kontakt', '9999', { name => 'Viele' } ), '9999', 'id 9999' );
  is( $backend->create_record( 'kontakt', undef, { name => 'Mehr' } ), '10000', 'after 9999 comes 10000' );
  is( $backend->create_record( 'kontakt', undef, { name => 'Noch mehr' } ), '10001', 'after 10000 comes 10001' );
  is( $backend->count_records('kontakt'), 8, 'count_records counts every record' );

  # An all-digit id longer than 18 digits is a valid id, but the next id is
  # counted from the all-digit ids of at most 18 digits only.
  $backend->save_type( _firma() );
  $backend->create_record( 'firma', '0003', { name => 'Drei' } );
  is( $backend->create_record( 'firma', '9223372036854775807', { name => 'Lang' } ), '9223372036854775807',
    'a given 19-digit id is used' );
  my $id = eval { $backend->create_record( 'firma', undef, { name => 'Vier' } ) };
  is( $id, '0004', 'after 0003 and 9223372036854775807 comes 0004: ids over 18 digits do not count' )
    || diag( 'exception: '.( $@ // '' ) );
  is( $backend->create_record( 'firma', '1234567890123456789012345', { name => 'Sehr lang' } ),
    '1234567890123456789012345', 'a given 25-digit id is used' );
  $id = eval { $backend->create_record( 'firma', undef, { name => 'Fuenf' } ) };
  is( $id, '0005', 'after 0004 and a 25-digit id comes 0005' ) || diag( 'exception: '.( $@ // '' ) );
  is( $backend->count_records('firma'), 5, 'the long ids are records like any other' );

  _throws( sub { $backend->create_record( 'kontakt', '0001', { name => 'Doppelt' } ) },
    'record_exists', 'a duplicate id throws record_exists' );
  _throws( sub { $backend->create_record( 'kontakt', 'analytical', { name => 'Doppelt' } ) },
    'record_exists', 'a duplicate given id throws record_exists' );
  _same_json( $backend->get_record( 'kontakt', '0001' ), _ada(), 'a failed create leaves the record alone' );
  is( $backend->count_records('kontakt'), 8, 'a failed create adds nothing' );

  $backend->update_record( 'kontakt', '0001', _ada_updated() );
  _same_json( $backend->get_record( 'kontakt', '0001' ), _ada_updated(),
    'update_record replaces the whole record, false stays false' );
  ok( !$backend->get_record( 'kontakt', '0001' )->{aktiv}, 'false stays false' );
  is( $backend->count_records('kontakt'), 8, 'update_record does not change the count' );
  _throws( sub { $backend->update_record( 'kontakt', 'gibtsnicht', { name => 'X' } ) },
    'unknown_record', 'update_record of an unknown id throws unknown_record' );
  is( $backend->get_record( 'kontakt', 'gibtsnicht' ), undef, 'a failed update creates nothing' );

  $backend->delete_record( 'kontakt', '0001' );
  is( $backend->get_record( 'kontakt', '0001' ), undef, 'a deleted record is gone' );
  is( $backend->count_records('kontakt'), 7, 'delete_record lowers the count' );
  _throws( sub { $backend->delete_record( 'kontakt', '0001' ) },
    'unknown_record', 'deleting it again throws unknown_record' );
  _throws( sub { $backend->delete_record( 'kontakt', 'gibtsnicht' ) },
    'unknown_record', 'delete_record of an unknown id throws unknown_record' );
}

#### characters (text that means something else in YAML)

sub _test_characters {
  my ( $backend ) = @_;
  $backend->save_type( _kontakt() );

  my @texts = (
    'yes', 'no', 'true', 'null', '~', '', '1e3', '0x1A', '3.10', '01234', '2023-01-01',
    "Zeile 1\nZeile 2", "Zeile mit Ende\n", '  Leerzeichen rundherum  ',
    'Grüße 🎉', ': #', '- punkt', '&anker', '*alias', '!tag', '"zitat"', "'zitat'",
  );
  for my $text (@texts) {
    ( my $shown = $text ) =~ s/([^\x20-\x7e])/sprintf( '\\x{%x}', ord $1 )/ge;
    my $id = $backend->create_record( 'kontakt', undef, { name => $text } );
    _same_json( $backend->get_record( 'kontakt', $id ), { name => $text },
      'string "'.$shown.'" comes back as the same text' );
  }
}

#### names (nothing from a request reaches a path unchecked)

sub _test_names {
  my ( $backend ) = @_;
  $backend->save_type( _kontakt() );
  $backend->create_record( 'kontakt', '0001', { name => 'Ada' } );

  for my $bad ( '../x', 'Kontakt', '', 'a/b', '_type', '.', '..', 'x' x 65 ) {
    my $n = 'type name "'.$bad.'"';
    _throws( sub { $backend->load_type($bad) },     'invalid_name', 'load_type: '.$n );
    _throws( sub { $backend->delete_type($bad) },   'invalid_name', 'delete_type: '.$n );
    _throws( sub { $backend->count_records($bad) }, 'invalid_name', 'count_records: '.$n );
    _throws( sub { $backend->create_record( $bad, undef, { name => 'X' } ) }, 'invalid_name', 'create_record: '.$n );
    _throws( sub { $backend->get_record( $bad, '0001' ) },                    'invalid_name', 'get_record: '.$n );
    _throws( sub { $backend->update_record( $bad, '0001', { name => 'X' } ) }, 'invalid_name', 'update_record: '.$n );
    _throws( sub { $backend->delete_record( $bad, '0001' ) },                 'invalid_name', 'delete_record: '.$n );
  }

  my $unknown = 'type "gibtsnicht"';
  is( _error_of( sub { $backend->load_type('gibtsnicht') } ), undef, 'load_type: '.$unknown.' does not throw' );
  _throws( sub { $backend->delete_type('gibtsnicht') },   'unknown_type', 'delete_type: '.$unknown );
  _throws( sub { $backend->count_records('gibtsnicht') }, 'unknown_type', 'count_records: '.$unknown );
  _throws( sub { $backend->create_record( 'gibtsnicht', undef, { name => 'X' } ) }, 'unknown_type', 'create_record: '.$unknown );
  _throws( sub { $backend->get_record( 'gibtsnicht', '0001' ) },                    'unknown_type', 'get_record: '.$unknown );
  _throws( sub { $backend->update_record( 'gibtsnicht', '0001', { name => 'X' } ) }, 'unknown_type', 'update_record: '.$unknown );
  _throws( sub { $backend->delete_record( 'gibtsnicht', '0001' ) },                 'unknown_type', 'delete_record: '.$unknown );

  for my $bad ( '../../etc/passwd', '../x', '_type', '_index', 'A', '', 'a/b', '.', '..', 'a.yaml', '-a', '_a', 'x' x 65 ) {
    my $n = 'id "'.$bad.'"';
    _throws( sub { $backend->create_record( 'kontakt', $bad, { name => 'X' } ) }, 'invalid_name', 'create_record: '.$n );
    _throws( sub { $backend->get_record( 'kontakt', $bad ) },                    'invalid_name', 'get_record: '.$n );
    _throws( sub { $backend->update_record( 'kontakt', $bad, { name => 'X' } ) }, 'invalid_name', 'update_record: '.$n );
    _throws( sub { $backend->delete_record( 'kontakt', $bad ) },                 'invalid_name', 'delete_record: '.$n );
  }

  is_deeply( $backend->type_names, [ qw( kontakt ) ], 'no rejected call created a type' );
  is( $backend->count_records('kontakt'), 1, 'no rejected call created or removed a record' );
  _same_json( $backend->load_type('kontakt')->to_definition, _kontakt()->to_definition,
    'no rejected call touched the type' );
}

#### find

sub _test_find {
  my ( $factory ) = @_;
  my $backend = $factory->();
  my $type    = _kontakt();
  $backend->save_type($type);
  $backend->save_type( _firma() );

  my %records = _find_records();
  $backend->create_record( 'kontakt', $_, $records{$_} ) for sort keys %records;

  my $find = sub {
    my ( $args ) = @_;
    return $backend->find_records( $type, MCP::Data::Filter->build( $type, $args ) );
  };

  my $res = $find->( { filter => { firma => 'analytical' } } );
  is_deeply( _ids( $res->{records} ), [ qw( 0001 0002 ) ], 'eq filter' );
  is( $res->{total}, 2, 'eq filter: total' );
  is_deeply( $res->{warnings}, [], 'eq filter: no warnings' );
  my %expected = _find_records();
  _same_json( $res->{records}[0], { id => '0001', data => $expected{'0001'} },
    'a record comes as { id, data } with the stored data' );

  $res = $find->( { filter => { tags => { contains => 'mathematik' } } } );
  is_deeply( _ids( $res->{records} ), [ qw( 0001 0002 0004 ) ], 'contains on a list' );
  is( $res->{total}, 3, 'contains on a list: total' );

  $res = $find->( { filter => { name => { contains => 'OP' } } } );
  is_deeply( _ids( $res->{records} ), [ qw( 0003 ) ], 'contains on a string ignores case' );

  $res = $find->( { sort => [ { field => 'alter', dir => 'desc' } ] } );
  is_deeply( _ids( $res->{records} ), [ qw( 0003 0005 0002 0004 0001 ) ], 'sort desc, a tie goes by id' );
  is( $res->{total}, 5, 'sort: total' );

  $res = $find->( { filter => { tags => { contains => 'mathematik' } }, limit => 2, offset => 1 } );
  is_deeply( _ids( $res->{records} ), [ qw( 0002 0004 ) ], 'limit and offset cut the page' );
  is( $res->{total}, 3, 'total counts the matches before limit and offset' );

  $res = $find->( {} );
  is_deeply( _ids( $res->{records} ), [ qw( 0001 0002 0003 0004 0005 ) ], 'an empty filter sorts by id' );

  $res = $backend->find_records( _firma(), undef );
  is_deeply( $res->{records}, [], 'empty type: no records' );
  is( $res->{total}, 0, 'empty type: total 0' );
  is_deeply( $res->{warnings}, [], 'empty type: no warnings' );

  my $many = $factory->();
  $many->save_type($type);
  $many->create_record( 'kontakt', undef, { name => 'Nummer '.$_ } ) for 1 .. 60;
  $res = $many->find_records( $type, undef );
  is( scalar @{ $res->{records} }, 60, 'without a filter all 60 records come, no default limit' );
  is( $res->{total}, 60, 'without a filter: total 60' );
  is_deeply( _ids( $res->{records} ), [ map { sprintf '%04d', $_ } 1 .. 60 ], 'without a filter: sorted by id' );
  is_deeply( $res->{warnings}, [], 'without a filter: no warnings' );
}

#### vectors (only for backends with MCP::Data::Role::Backend::Vectors)

sub _test_vectors {
  my ( $backend ) = @_;
  plan skip_all => 'backend does not do MCP::Data::Role::Backend::Vectors'
    unless blessed($backend) && $backend->can('does') && $backend->does('MCP::Data::Role::Backend::Vectors');

  $backend->save_type( _kontakt() );
  $backend->create_record( 'kontakt', $_, { name => 'Nummer '.$_ } ) for qw( 0001 0002 0003 0004 );

  is_deeply( $backend->vector_state('kontakt'), { model => undef, dimensions => undef, hashes => {} },
    'without an index the state is empty' );

  my %hash = map { $_ => sha256_hex( 'name: Nummer '.$_."\n" ) } qw( 0001 0002 0003 0004 );
  _throws( sub { $backend->put_vector( 'kontakt', '0001', $hash{'0001'}, [ 1, 0, 0 ] ) },
    'invalid_argument', 'put_vector before reset_vectors throws invalid_argument' );
  is_deeply( $backend->vector_state('kontakt'), { model => undef, dimensions => undef, hashes => {} },
    'a rejected put_vector before reset_vectors stores nothing' );
  is_deeply( $backend->nearest_vectors( 'kontakt', [ 1, 0, 0 ], 10, undef ), [], 'without an index nothing is found' );
  $backend->reset_vectors( 'kontakt', 'fake-1', 3 );
  $backend->put_vector( 'kontakt', '0001', $hash{'0001'}, [ 1, 0, 0 ] );
  $backend->put_vector( 'kontakt', '0002', $hash{'0002'}, [ 0, 1, 0 ] );
  $backend->put_vector( 'kontakt', '0003', $hash{'0003'}, [ 0.6, 0.8, 0 ] );

  my $state = $backend->vector_state('kontakt');
  is( $state->{model}, 'fake-1', 'vector_state names the model' );
  ok( defined $state->{dimensions} && $state->{dimensions} == 3, 'vector_state names the dimensions' );
  is_deeply( $state->{hashes}, { map { $_ => $hash{$_} } qw( 0001 0002 0003 ) }, 'vector_state names the hashes' );

  _scores_ok( $backend->nearest_vectors( 'kontakt', [ 1, 0, 0 ], 2, undef ),
    [ [ '0001', 1 ], [ '0003', 0.6 ] ], 'nearest two' );
  _scores_ok( $backend->nearest_vectors( 'kontakt', [ 1, 0, 0 ], 10, [ qw( 0002 0003 ) ] ),
    [ [ '0003', 0.6 ], [ '0002', 0 ] ], 'restricted to two ids' );
  _scores_ok( $backend->nearest_vectors( 'kontakt', [ 1, 0, 0 ], 10, undef ),
    [ [ '0001', 1 ], [ '0003', 0.6 ], [ '0002', 0 ] ], 'limit above the count gives all' );
  _scores_ok( $backend->nearest_vectors( 'kontakt', [ 0, 0, 1 ], 10, undef ),
    [ [ '0001', 0 ], [ '0002', 0 ], [ '0003', 0 ] ], 'a tie goes by id' );
  _scores_ok( $backend->nearest_vectors( 'kontakt', [ 0, 0, 0 ], 10, undef ),
    [ [ '0001', 0 ], [ '0002', 0 ], [ '0003', 0 ] ], 'a zero query vector scores 0' );

  $backend->put_vector( 'kontakt', '0004', $hash{'0004'}, [ 0, 0, 0 ] );
  _scores_ok( $backend->nearest_vectors( 'kontakt', [ 0, 1, 0 ], 10, undef ),
    [ [ '0002', 1 ], [ '0003', 0.8 ], [ '0001', 0 ], [ '0004', 0 ] ], 'a stored zero vector scores 0' );

  $backend->put_vector( 'kontakt', '0002', $hash{'0001'}, [ 0, 0.8, 0.6 ] );
  is( $backend->vector_state('kontakt')->{hashes}{'0002'}, $hash{'0001'}, 'put_vector replaces the hash' );
  _scores_ok( $backend->nearest_vectors( 'kontakt', [ 0, 0, 1 ], 1, undef ),
    [ [ '0002', 0.6 ] ], 'put_vector replaces the vector' );

  $backend->delete_vector( 'kontakt', '0001' );
  ok( !exists $backend->vector_state('kontakt')->{hashes}{'0001'}, 'delete_vector removes the hash' );
  is_deeply( [ sort @{ _ids( $backend->nearest_vectors( 'kontakt', [ 1, 0, 0 ], 10, undef ) ) } ],
    [ qw( 0002 0003 0004 ) ], 'a deleted vector is no longer found' );
  _lives( sub { $backend->delete_vector( 'kontakt', '0001' ) }, 'delete_vector of a deleted entry lives' );
  _lives( sub { $backend->delete_vector( 'kontakt', '0099' ) }, 'delete_vector of a missing entry lives' );

  _throws( sub { $backend->put_vector( 'kontakt', '0001', $hash{'0001'}, [ 1, 0 ] ) },
    'invalid_argument', 'put_vector with the wrong length throws invalid_argument' );
  _throws( sub { $backend->put_vector( 'kontakt', '0001', $hash{'0001'}, [ 1, 0, 0, 0 ] ) },
    'invalid_argument', 'put_vector with too many elements throws invalid_argument' );
  _throws( sub { $backend->put_vector( 'kontakt', '0001', $hash{'0001'}, [ 'a', 0, 0 ] ) },
    'invalid_argument', 'put_vector with a non-number throws invalid_argument' );
  ok( !exists $backend->vector_state('kontakt')->{hashes}{'0001'}, 'a rejected put_vector stores nothing' );

  my $unknown = 'type "gibtsnicht"';
  _throws( sub { $backend->vector_state('gibtsnicht') },                       'unknown_type', 'vector_state: '.$unknown );
  _throws( sub { $backend->reset_vectors( 'gibtsnicht', 'fake-1', 3 ) },       'unknown_type', 'reset_vectors: '.$unknown );
  _throws( sub { $backend->put_vector( 'gibtsnicht', '0001', $hash{'0001'}, [ 1, 0, 0 ] ) },
    'unknown_type', 'put_vector: '.$unknown );
  _throws( sub { $backend->delete_vector( 'gibtsnicht', '0001' ) },            'unknown_type', 'delete_vector: '.$unknown );
  _throws( sub { $backend->nearest_vectors( 'gibtsnicht', [ 1, 0, 0 ], 10, undef ) },
    'unknown_type', 'nearest_vectors: '.$unknown );

  _throws( sub { $backend->vector_state('../x') }, 'invalid_name', 'vector_state checks the type name' );
  _throws( sub { $backend->put_vector( 'kontakt', '../x', $hash{'0001'}, [ 1, 0, 0 ] ) },
    'invalid_name', 'put_vector checks the id' );

  $backend->reset_vectors( 'kontakt', 'fake-2', 2 );
  is_deeply( $backend->vector_state('kontakt'), { model => 'fake-2', dimensions => 2, hashes => {} },
    'reset_vectors empties the index and holds the new model and dimensions' );
  is_deeply( $backend->nearest_vectors( 'kontakt', [ 1, 0 ], 10, undef ), [], 'after reset nothing is found' );
  _lives( sub { $backend->put_vector( 'kontakt', '0001', $hash{'0001'}, [ 1, 0 ] ) },
    'after reset the new dimensions apply' );

  # A wrong argument changes nothing: the state is still fake-2, 2 dimensions, one entry.
  my $state_after = sub { $backend->vector_state('kontakt') };
  my $kept = $state_after->();
  for my $case (
    [ 'dimensions 0',        [ 'fake-3', 0 ] ],
    [ 'dimensions -1',       [ 'fake-3', -1 ] ],
    [ 'dimensions 1.5',      [ 'fake-3', 1.5 ] ],
    [ 'dimensions text',     [ 'fake-3', 'many' ] ],
    [ 'dimensions undef',    [ 'fake-3', undef ] ],
    [ 'dimensions a list',   [ 'fake-3', [3] ] ],
    [ 'a model that is a reference', [ [], 3 ] ],
  ) {
    my ( $label, $args ) = @$case;
    _throws( sub { $backend->reset_vectors( 'kontakt', @$args ) }, 'invalid_argument',
      'reset_vectors with '.$label.' throws invalid_argument' );
  }
  is_deeply( $state_after->(), $kept, 'a rejected reset_vectors leaves the index as it was' );

  for my $case (
    [ 'limit -1',     [ [ 1, 0 ], -1, undef ] ],
    [ 'limit 1.5',    [ [ 1, 0 ], 1.5, undef ] ],
    [ 'limit text',   [ [ 1, 0 ], 'ten', undef ] ],
    [ 'limit undef',  [ [ 1, 0 ], undef, undef ] ],
    [ 'ids a text',   [ [ 1, 0 ], 10, '0001' ] ],
    [ 'ids an object', [ [ 1, 0 ], 10, {} ] ],
    [ 'a vector that is too short', [ [1], 10, undef ] ],
    [ 'a vector that is too long',  [ [ 1, 0, 0 ], 10, undef ] ],
    [ 'a vector with a non-number', [ [ 'a', 0 ], 10, undef ] ],
    [ 'a vector that is no list',   [ 'one', 10, undef ] ],
  ) {
    my ( $label, $args ) = @$case;
    _throws( sub { $backend->nearest_vectors( 'kontakt', @$args ) }, 'invalid_argument',
      'nearest_vectors with '.$label.' throws invalid_argument' );
  }
  _lives( sub { $backend->nearest_vectors( 'kontakt', [ 1, 0 ], 0, undef ) }, 'nearest_vectors with limit 0 lives' );
}

1;

=synopsis

  use Test::More;
  use MCP::Data::Test::Backend qw( backend_ok );

  backend_ok( sub { My::Backend->new( ... ) }, 'My::Backend' );

  done_testing;

=description

The contract test for backends of L<MCP::Data>. It gets a code reference that builds a
fresh, empty backend and checks the whole interface of L<MCP::Data::Role::Backend>, and
of L<MCP::Data::Role::Backend::Vectors> when the backend does that role.

The module is installed with the distribution, so a backend in another distribution can
run it from its own F<t/>. It uses L<Test::More>; the test file plans the tests, for
example with C<done_testing>.

=head2 Using it for your own backend

The factory is called eight times, once or twice per part of the contract, and must
return a new, empty backend each time: no types, no records. For a backend that works on
a directory, give each call its own temporary directory, and keep the directory objects
alive until the test ends. This is how this distribution tests
L<MCP::Data::Backend::YAML>:

  use Test::More;
  use Path::Tiny qw( tempdir );
  use MCP::Data::Backend::YAML;
  use MCP::Data::Test::Backend qw( backend_ok );

  my @dirs;    # a tempdir is removed when its object goes away

  backend_ok(
    sub {
      push @dirs, tempdir();
      return MCP::Data::Backend::YAML->new( dir => $dirs[-1]->stringify );
    },
    'YAML',
  );

  done_testing;

For a database backend, the factory would create an empty schema or database each time.

The contract stores its records straight into the backend, without L<MCP::Data> in
between: a C<ref> field names a record that does not exist, and the backend has to
store it all the same. Its types are C<kontakt>, with a field of every field type and
C<embed>, and C<firma>.

=head2 Checking unreadable definitions

Whether C<load_type> throws C<unreadable_type> for a stored definition that cannot be
read is only checked when you tell the contract how to break one: pass a C<break_type>
hook. It is called once, with the backend and the type name C<kontakt>, after the types
C<kontakt> and C<firma> were saved, and must leave that type's stored definition
unreadable while the type itself stays stored. The YAML backend's test writes broken
YAML into F<_type.yaml>:

  backend_ok(
    sub { ... },
    'YAML',
    break_type => sub {
      my ( $backend, $type_name ) = @_;
      $backend->dir->child( $type_name, '_type.yaml' )->spew_raw("name: [kaputt\n");
    },
  );

A database backend would, for example, write text that is no definition into the row
of the type. Without the hook the C<unreadable> part is skipped, and its skip message
says why.

The same holds for C<unreadable_record> and the C<break_record> hook. It is called once,
with the backend, the type name C<firma> and the record id C<0002>, after C<firma> was
saved with the records C<0001>, C<0002> and C<0003>, and must leave the stored record
C<0002> unreadable while the other two stay readable. The YAML backend's test writes
broken YAML into the record file:

  break_record => sub {
    my ( $backend, $type_name, $id ) = @_;
    $backend->dir->child( $type_name, $id.'.yaml' )->spew_raw("name: [kaputt\n");
  },

=head1 FUNCTIONS

=func backend_ok

  backend_ok( $factory, $name );
  backend_ok( $factory, $name, break_type => sub { my ( $backend, $type_name ) = @_; ... } );
  backend_ok( $factory, $name, break_record => sub { my ( $backend, $type_name, $id ) = @_; ... } );

Runs the whole contract as one subtest named C<backend contract: $name>. C<$factory> is a
code reference that returns a fresh, empty backend; C<$name> defaults to C<backend>.
The optional C<break_type> is a code reference that makes the stored definition of the
named type unreadable, the optional C<break_record> one record (see L</Checking unreadable definitions>). Returns what
L<Test::More/subtest> returns, true when every check passed. Croaks when C<$factory>,
C<break_type> or C<break_record> is not a code reference, and on an unknown option. Exported by default.

=head1 WHAT IT CHECKS

Each part runs as a subtest of its own. Errors are expected as L<MCP::Data::Error>
objects (or of a subclass) with the code named.

=over 4

=item types

C<type_names> (empty at first, then sorted), C<load_type> (undef for an unknown type, an
L<MCP::Data::Type> with the saved definition otherwise), C<save_type> (create and
replace), C<delete_type>, and that a new type has no records.

=item unreadable

Only with a C<break_type> hook or a C<break_record> hook, skipped without either. With
C<break_type>: C<load_type> of a broken definition throws C<unreadable_type>, and
C<type_names> still lists that type. With C<break_record>: C<get_record> of a broken
record throws C<unreadable_record>, and C<find_records> returns the readable records and
names the broken one in C<warnings>.

=item records

C<create_record> with and without an id, the next-id rule (C<0001>, after C<9999> comes
C<10000>, ids with letters and all-digit ids longer than 18 digits do not count, but are
stored), C<record_exists> without a change to the stored record, C<get_record> (undef for
an unknown id), C<update_record> replacing the whole record, C<delete_record>,
C<count_records>, C<unknown_record> from C<update_record> and C<delete_record>, and that
strings, numbers, booleans and lists come back with the same JSON types.

=item characters

Text that means something else in YAML or JSON comes back as the same text:
C<yes>, C<null>, C<~>, C<1e3>, C<01234>, line breaks, leading and trailing spaces,
non-ASCII characters and more.

=item names

C<load_type>, C<delete_type>, C<count_records> and the four record methods throw
C<invalid_name> for type names such as C<../x>, C<a/b>, C<_type>, C<..>, upper case or
over 64 characters; the four record methods also for such ids, C<_index> and C<a.yaml>
among them. All of them but C<load_type> throw C<unknown_type> for a type that does not
exist (C<load_type> returns undef). No rejected call changes anything.

=item find

C<find_records> with an equality filter, C<contains> on a list and on a string, sort,
C<limit> and C<offset> with C<total>, records as C<< { id, data } >> with the stored
data, an empty type, and without a filter: all records sorted by id, with no default
limit, and no warnings for readable records.

=item vectors

Only when the backend does L<MCP::Data::Role::Backend::Vectors>, skipped otherwise:
C<vector_state> (exactly C<< { model => undef, dimensions => undef, hashes => {} } >>
without an index), C<reset_vectors>, C<put_vector> (replacing hash and vector),
C<delete_vector> (also of an entry that does not exist) and C<nearest_vectors> with
cosine scores, ties by id, restriction to ids, a limit and zero vectors. Errors:
C<invalid_argument> from C<put_vector> for a vector of the wrong length or with a
non-number, and before C<reset_vectors>, storing nothing; from C<reset_vectors> for
dimensions that are no positive whole number and for a model that is a reference, leaving
the index as it was; from C<nearest_vectors> for a limit that is no whole number of 0 or
more, for ids that are neither a list nor undef, and for a vector that is no list of
numbers of the index's length; C<invalid_name> from C<vector_state> for a bad type name
and from C<put_vector> for a bad id; C<unknown_type> from all five methods.

=back

Not checked is C<unreadable_record> without a C<break_record> hook (see
L</Checking unreadable definitions>); a backend's own tests cover that.

=cut
