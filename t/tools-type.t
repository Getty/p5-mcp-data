use strict;
use warnings;
use Test::More;

use FindBin;
use JSON::MaybeXS qw( JSON );
use lib $FindBin::Bin.'/lib';

use MCP::Data::TestHelper qw(
  firma_definition
  kontakt_definition
  new_app
  plain
  tool_error
  tool_ok
);

# Type tools over call_tool, plan Task 6 (k8) Step 1.

subtest 'type_define creates, type_get returns, type_list counts' => sub {
  my ( $app ) = new_app();
  my $kontakt = kontakt_definition();

  my $defined = tool_ok( $app, 'type_define', $kontakt );
  is_deeply( plain( $defined->{type} ), plain($kontakt), 'type_define returns { type => definition }' );

  my $got = tool_ok( $app, 'type_get', { name => 'kontakt' } );
  is_deeply( plain( $got->{type} ), plain($kontakt), 'type_get returns the definition' );

  my $list = tool_ok( $app, 'type_list', {} );
  is_deeply(
    $list->{types},
    [ { name => 'kontakt', description => $kontakt->{description}, records => 0 } ],
    'type_list names the type with records => 0',
  );
};

subtest 'type_list counts records' => sub {
  my ( $app, $backend ) = new_app();
  tool_ok( $app, 'type_define', kontakt_definition() );
  $backend->create_record( 'kontakt', undef, { name => 'Ada' } );
  my $list = tool_ok( $app, 'type_list', {} );
  is( $list->{types}[0]{records}, 1, 'one record counted' );
};

subtest 'redefining with an optional field is accepted' => sub {
  my ( $app, $backend ) = new_app();
  tool_ok( $app, 'type_define', kontakt_definition() );
  $backend->create_record( 'kontakt', undef, { name => 'Ada' } );

  my $wider = kontakt_definition();
  $wider->{fields}{notiz} = { type => 'string' };
  tool_ok( $app, 'type_define', $wider, 'type_define with an added optional field' );

  my $got = tool_ok( $app, 'type_get', { name => 'kontakt' } );
  is( $got->{type}{fields}{notiz}{type}, 'string', 'the new field is part of the definition' );
};

subtest 'redefining with a new required field over existing records' => sub {
  my ( $app, $backend ) = new_app();
  tool_ok( $app, 'type_define', kontakt_definition() );
  my $id = $backend->create_record( 'kontakt', undef, { name => 'Ada' } );

  my $stricter = kontakt_definition();
  $stricter->{fields}{email} = { type => 'string', required => JSON->true };
  my $error = tool_error( $app, 'type_define', $stricter, 'type_incompatible' );
  is_deeply( [ map { $_->{id} } @{ $error->{details} // [] } ], [$id], 'details name the record id' );

  my $got = tool_ok( $app, 'type_get', { name => 'kontakt' } );
  ok( !exists $got->{type}{fields}{email}, 'the old definition stays' );
};

subtest 'type_incompatible names at most 20 records' => sub {
  my ( $app, $backend ) = new_app();
  tool_ok( $app, 'type_define', firma_definition() );
  $backend->create_record( 'firma', undef, { name => 'F'.$_ } ) for 1 .. 25;

  my $stricter = firma_definition();
  $stricter->{fields}{ort} = { type => 'string', required => JSON->true };
  my $error = tool_error( $app, 'type_define', $stricter, 'type_incompatible' );
  is( scalar @{ $error->{details} // [] }, 20, 'exactly 20 of 25 records in details' );
};

subtest 'type_delete' => sub {
  my ( $app, $backend ) = new_app();
  tool_ok( $app, 'type_define', firma_definition() );
  tool_ok( $app, 'type_define', kontakt_definition() );
  my $id = $backend->create_record( 'kontakt', undef, { name => 'Ada' } );

  tool_error( $app, 'type_delete', { name => 'kontakt' }, 'type_not_empty', 'a type with a record' );
  tool_error( $app, 'type_delete', { name => 'firma' }, 'type_referenced', 'a type another type refers to' );

  $backend->delete_record( 'kontakt', $id );
  my $deleted = tool_ok( $app, 'type_delete', { name => 'kontakt' } );
  is_deeply( $deleted, { deleted => 'kontakt' }, 'type_delete returns { deleted => name }' );
  tool_error( $app, 'type_get', { name => 'kontakt' }, 'unknown_type', 'deleted type is gone' );

  $deleted = tool_ok( $app, 'type_delete', { name => 'firma' }, 'no longer referenced' );
  is_deeply( $deleted, { deleted => 'firma' }, 'firma deleted' );
};

subtest 'unknown type' => sub {
  my ( $app ) = new_app();
  tool_error( $app, 'type_get',    { name => 'gibtsnicht' }, 'unknown_type' );
  tool_error( $app, 'type_delete', { name => 'gibtsnicht' }, 'unknown_type' );
};

subtest 'ref_type to a type that does not exist yet' => sub {
  my ( $app ) = new_app();
  my $defined = tool_ok( $app, 'type_define', kontakt_definition(), 'kontakt refers to firma, which is missing' );
  is( $defined->{type}{fields}{firma}{ref_type}, 'firma', 'ref_type kept' );
};

done_testing;
