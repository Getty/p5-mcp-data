use strict;
use warnings;
use Test::More;

use FindBin;
use Path::Tiny qw( path );
use lib $FindBin::Bin.'/lib';

use MCP::Data::TestHelper qw(
  firma_definition
  json_text
  kontakt_definition
  new_app
  tool_error
  tool_ok
);

# Record tools over call_tool, plan Task 7 (k9) Step 1.

# kontakt from the design plus alter: integer; firma with record "analytical".
sub setup {
  my ( $app, $backend, $dir ) = new_app();
  my $kontakt = kontakt_definition();
  $kontakt->{fields}{alter} = { type => 'integer' };
  tool_ok( $app, 'type_define', firma_definition() );
  tool_ok( $app, 'type_define', $kontakt );
  tool_ok( $app, 'record_create', { type => 'firma', id => 'analytical', data => { name => 'Analytical Engine' } } );
  return ( $app, $backend, $dir );
}

# message and every details reason, for "the error names X"
sub error_text {
  my ( $error ) = @_;
  return join "\n", $error->{message} // '', map { $_->{reason} // '' } @{ $error->{details} // [] };
}

sub detail_fields {
  my ( $error ) = @_;
  return [ map { $_->{field} // () } @{ $error->{details} // [] } ];
}

subtest 'record_create' => sub {
  my ( $app ) = setup();

  my $created = tool_ok( $app, 'record_create',
    { type => 'kontakt', data => { name => 'Ada Lovelace', alter => '5', firma => 'analytical' } } );
  my $record = $created->{record} // {};
  is( $record->{type}, 'kontakt', 'record type' );
  is( $record->{id},   '0001',    'first generated id is 0001' );
  is( $record->{data}{alter}, 5, 'alter is 5' );
  like( json_text( $record->{data} ), qr/"alter":5[,}]/, 'alter "5" comes back as the number 5' );
  is_deeply( [ sort keys %{ $record->{data} // {} } ], [qw( alter firma name )], 'data holds only the given fields' );

  my $named = tool_ok( $app, 'record_create',
    { type => 'firma', id => 'babbage', data => { name => 'Babbage & Co' } } );
  is( $named->{record}{id}, 'babbage', 'the given id is used' );
  is_deeply( $named->{record}, { type => 'firma', id => 'babbage', data => { name => 'Babbage & Co' } },
    'record_create returns { record => { type, id, data } }' );
};

subtest 'record_create errors' => sub {
  my ( $app ) = setup();

  tool_error( $app, 'record_create', { type => 'gibtsnicht', data => { name => 'x' } }, 'unknown_type' );
  tool_error( $app, 'record_create', { type => 'kontakt', id => 'A/B', data => { name => 'x' } }, 'invalid_name' );
  tool_error( $app, 'record_create', { type => 'firma', id => 'analytical', data => { name => 'x' } },
    'record_exists', 'duplicate id' );

  my $error = tool_error( $app, 'record_create', { type => 'kontakt', data => { alter => 3 } },
    'invalid_data', 'required field missing' );
  like( $error->{message} // '', qr/\bname\b/, 'message names the missing field' );
  is_deeply( detail_fields($error), ['name'], 'details name the field' );

  $error = tool_error( $app, 'record_create', { type => 'kontakt', data => { name => 'x', firma => 'gibtsnicht' } },
    'dangling_ref', 'ref to a missing record' );
  is_deeply( detail_fields($error), ['firma'], 'details name the field' );

  # ref_type names a type that does not exist
  tool_ok( $app, 'type_define', { name => 'notiz', fields => { autor => { type => 'ref', ref_type => 'person' } } } );
  $error = tool_error( $app, 'record_create', { type => 'notiz', data => { autor => 'x' } },
    'dangling_ref', 'ref to a missing type' );
  is_deeply( detail_fields($error), ['autor'], 'details name the field' );
};

# k17 (2): a ref target whose file exists but cannot be read still exists
# (design, "Verweise").
subtest 'an unreadable ref target counts as existing' => sub {
  my ( $app, undef, $dir ) = setup();
  path( $dir, 'firma', 'kaputt.yaml' )->spew_utf8("name: [nicht zu\n  : :\n");
  tool_error( $app, 'record_get', { type => 'firma', id => 'kaputt' }, 'unreadable_record',
    'the target cannot be read' );

  my $created = tool_ok( $app, 'record_create', { type => 'kontakt', data => { name => 'Ada', firma => 'kaputt' } },
    'record_create with a ref to it' );
  is( ( $created->{record} // {} )->{data}{firma}, 'kaputt', 'the ref is stored' );
};

#### A backend that must not be called

# Every method of MCP::Data::Role::Backend notes its name in calls and dies.
{
  package MCP::Data::TestHelper::UntouchableBackend;
  use Moo;
  has calls => ( is => 'ro', default => sub { [] } );
  for my $method (qw(
    type_names load_type save_type delete_type count_records
    create_record get_record update_record delete_record find_records
  )) {
    no strict 'refs';
    *{$method} = sub { push @{ $_[0]->calls }, $method; die 'backend called: '.$method."\n" };
  }
  with 'MCP::Data::Role::Backend';
}

# k17 (3): an invalid id is refused before the backend sees the request.
subtest 'record_create checks the id before the backend' => sub {
  my $backend = MCP::Data::TestHelper::UntouchableBackend->new;
  my ( $app ) = new_app( backend => $backend );
  tool_error( $app, 'record_create', { type => 'kontakt', id => 'A/B', data => { name => 'x' } }, 'invalid_name' );
  is_deeply( $backend->calls, [], 'no backend method was called' );
};

subtest 'record_get' => sub {
  my ( $app, undef, $dir ) = setup();
  my $id = tool_ok( $app, 'record_create', { type => 'kontakt', data => { name => 'Ada', tags => ['london'] } } )
    ->{record}{id};

  my $got = tool_ok( $app, 'record_get', { type => 'kontakt', id => $id } );
  is_deeply( $got, { record => { type => 'kontakt', id => $id, data => { name => 'Ada', tags => ['london'] } } },
    'record_get returns { record => { type, id, data } }' );

  tool_error( $app, 'record_get', { type => 'kontakt', id => 'gibtsnicht' }, 'unknown_record' );

  path( $dir, 'kontakt', 'verfaelscht.yaml' )->spew_utf8("name: Grace\nalter: abc\n");
  my $error = tool_error( $app, 'record_get', { type => 'kontakt', id => 'verfaelscht' },
    'unreadable_record', 'hand-edited file with a wrong field type' );
  like( error_text($error), qr/\balter\b/, 'the reason names the field' );
};

subtest 'record_update' => sub {
  my ( $app ) = setup();
  my $id = tool_ok( $app, 'record_create', {
    type => 'kontakt',
    data => { name => 'Ada', geburtstag => '1815-12-10', tags => ['london'] },
  } )->{record}{id};

  my $updated = tool_ok( $app, 'record_update', { type => 'kontakt', id => $id, data => { tags => ['mathematik'] } } );
  is_deeply( $updated->{record},
    { type => 'kontakt', id => $id, data => { name => 'Ada', geburtstag => '1815-12-10', tags => ['mathematik'] } },
    'only the named field changes' );

  $updated = tool_ok( $app, 'record_update', { type => 'kontakt', id => $id, data => { geburtstag => undef } },
    'null removes an optional field' );
  ok( !exists $updated->{record}{data}{geburtstag}, 'geburtstag removed' );

  tool_error( $app, 'record_update', { type => 'kontakt', id => $id, data => { name => undef } },
    'invalid_data', 'null on a required field' );

  my $error = tool_error( $app, 'record_update', { type => 'kontakt', id => $id, data => { firma => 'gibtsnicht' } },
    'dangling_ref', 'the ref is checked again' );
  is_deeply( detail_fields($error), ['firma'], 'details name the field' );

  my $got = tool_ok( $app, 'record_get', { type => 'kontakt', id => $id } );
  is_deeply( $got->{record}{data}, { name => 'Ada', tags => ['mathematik'] }, 'failed updates changed nothing' );

  tool_error( $app, 'record_update', { type => 'kontakt', id => 'gibtsnicht', data => { name => 'x' } },
    'unknown_record' );
};

subtest 'record_update checks only the ref fields named in the patch' => sub {
  my ( $app ) = setup();
  my $id = tool_ok( $app, 'record_create', { type => 'kontakt', data => { name => 'Ada', firma => 'analytical' } } )
    ->{record}{id};
  tool_ok( $app, 'record_delete', { type => 'firma', id => 'analytical' } );

  my $updated = tool_ok( $app, 'record_update', { type => 'kontakt', id => $id, data => { tags => ['london'] } },
    'a patch without firma ignores the dangling firma' );
  is_deeply( $updated->{record}{data}, { name => 'Ada', firma => 'analytical', tags => ['london'] },
    'tags changed, the dangling firma is kept' );

  my $error = tool_error( $app, 'record_update', { type => 'kontakt', id => $id, data => { firma => 'gibtsnicht' } },
    'dangling_ref', 'a patch naming firma checks it' );
  is_deeply( detail_fields($error), ['firma'], 'details name the field' );
};

subtest 'record_delete' => sub {
  my ( $app ) = setup();
  my $id = tool_ok( $app, 'record_create', { type => 'kontakt', data => { name => 'Ada', firma => 'analytical' } } )
    ->{record}{id};

  my $deleted = tool_ok( $app, 'record_delete', { type => 'kontakt', id => $id } );
  is_deeply( $deleted, { deleted => { type => 'kontakt', id => $id } }, 'record_delete returns { deleted => { type, id } }' );
  tool_error( $app, 'record_get', { type => 'kontakt', id => $id }, 'unknown_record', 'deleted record is gone' );
  tool_error( $app, 'record_delete', { type => 'kontakt', id => $id }, 'unknown_record', 'deleting again' );

  tool_ok( $app, 'record_create', { type => 'kontakt', data => { name => 'Charles', firma => 'analytical' } } );
  tool_ok( $app, 'record_delete', { type => 'firma', id => 'analytical' }, 'a referenced record can be deleted' );
};

done_testing;
