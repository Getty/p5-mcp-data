use strict;
use warnings;
use Test::More;

use FindBin;
use JSON::MaybeXS qw( JSON );
use Path::Tiny qw( path );
use lib $FindBin::Bin.'/lib';

use MCP::Data::Error;
use MCP::Data::TestHelper qw(
  capture_stderr
  firma_definition
  kontakt_definition
  new_app
  plain
  tool_error
  tool_ok
  tools_by_name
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

# k23 (1), main-session decision: type_referenced names every type that refers
# to the deleted one, not only the first found.
subtest 'type_referenced names every referring type' => sub {
  my ( $app ) = new_app();
  tool_ok( $app, 'type_define', firma_definition() );
  tool_ok( $app, 'type_define', kontakt_definition() );
  tool_ok( $app, 'type_define', { name => 'lieferant', fields => { firma => { type => 'ref', ref_type => 'firma' } } } );

  my $error = tool_error( $app, 'type_delete', { name => 'firma' }, 'type_referenced' );
  my %types = map { ( ( $_->{field} // '' ) =~ /\A([^.]+)\./ ? ( $1 => 1 ) : () ) } @{ $error->{details} // [] };
  is_deeply( [ sort keys %types ], [qw( kontakt lieferant )], 'details name kontakt and lieferant' )
    or diag( explain($error) );
  tool_ok( $app, 'type_get', { name => 'firma' }, 'firma is still there' );
};

subtest 'unknown type' => sub {
  my ( $app ) = new_app();
  tool_error( $app, 'type_get',    { name => 'gibtsnicht' }, 'unknown_type' );
  tool_error( $app, 'type_delete', { name => 'gibtsnicht' }, 'unknown_type' );
};

# k19: a type whose _type.yaml cannot be read (broken YAML, or YAML that is no
# valid definition) is a warning in type_list; the other types are listed.
subtest 'type_list with a broken _type.yaml next to good types' => sub {
  my ( $app, undef, $dir ) = new_app();
  tool_ok( $app, 'type_define', firma_definition() );
  tool_ok( $app, 'type_define', kontakt_definition() );
  path( $dir, 'kaputt', '_type.yaml' )->touchpath->spew_utf8("name: [nicht zu\n  : :\n");
  path( $dir, 'falsch', '_type.yaml' )->touchpath->spew_utf8("name: falsch\nfields: 5\n");

  my $list = tool_ok( $app, 'type_list', {}, 'type_list is no error' );
  is_deeply( [ map { $_->{name} } @{ $list->{types} // [] } ], [ qw( firma kontakt ) ], 'the good types are listed' );
  my @warnings = sort { ( $a->{id} // '' ) cmp( $b->{id} // '' ) } @{ $list->{warnings} // [] };
  is_deeply( [ map { $_->{id} } @warnings ], [ qw( falsch kaputt ) ], 'warnings name the broken types by id' )
    or diag( explain( $list->{warnings} ) );
  for my $warning (@warnings) {
    is_deeply( [ sort keys %$warning ], [ qw( id reason ) ], $warning->{id}.': warning is { id, reason }' );
    ok( length( $warning->{reason} // '' ), $warning->{id}.': warning has a reason' );
    unlike( $warning->{reason} // '', qr{/}, $warning->{id}.': the reason holds no path' );
  }

  my $error = tool_error( $app, 'type_get', { name => 'kaputt' }, 'unreadable_type', 'type_get of the broken type' );
  like( $error->{message} // '', qr/kaputt/, 'the message names the type' );
  unlike( $error->{message} // '', qr{/}, 'the message holds no path' );
};

subtest 'type_list without broken types has no warnings' => sub {
  my ( $app ) = new_app();
  tool_ok( $app, 'type_define', firma_definition() );
  my $list = tool_ok( $app, 'type_list', {} );
  is_deeply( $list->{warnings}, [], 'warnings is an empty list' );
};

# k19: type_delete skips a broken _type.yaml in its reference check and names
# it as a warning; a reference from a good type still blocks the delete.
subtest 'type_delete of an unreferenced type with a broken _type.yaml present' => sub {
  my ( $app, undef, $dir ) = new_app();
  tool_ok( $app, 'type_define', firma_definition() );
  tool_ok( $app, 'type_define', kontakt_definition() );
  path( $dir, 'kaputt', '_type.yaml' )->touchpath->spew_utf8("name: [nicht zu\n  : :\n");

  my $deleted = tool_ok( $app, 'type_delete', { name => 'kontakt' }, 'type_delete is no error' );
  is( $deleted->{deleted}, 'kontakt', 'deleted names the type' );
  is_deeply( [ map { $_->{id} } @{ $deleted->{warnings} // [] } ], ['kaputt'], 'warnings name the broken type by id' )
    or diag( explain($deleted) );
  for my $warning ( @{ $deleted->{warnings} // [] } ) {
    is_deeply( [ sort keys %$warning ], [ qw( id reason ) ], 'warning is { id, reason }' );
    ok( length( $warning->{reason} // '' ), 'warning has a reason' );
    unlike( $warning->{reason} // '', qr{/}, 'the reason holds no path' );
  }
  tool_error( $app, 'type_get', { name => 'kontakt' }, 'unknown_type', 'the deleted type is gone' );
};

subtest 'type_delete of a referenced type with a broken _type.yaml present' => sub {
  my ( $app, undef, $dir ) = new_app();
  tool_ok( $app, 'type_define', firma_definition() );
  tool_ok( $app, 'type_define', kontakt_definition() );
  path( $dir, 'kaputt', '_type.yaml' )->touchpath->spew_utf8("name: [nicht zu\n  : :\n");

  tool_error( $app, 'type_delete', { name => 'firma' }, 'type_referenced', 'kontakt still refers to firma' );
  tool_ok( $app, 'type_get', { name => 'firma' }, 'firma is still there' );
};

# k20: a file whose name is no valid record id (Ada.yaml) is a warning in
# find_records, but no record that fails to fit: redefining the type succeeds.
# An unreadable record with a valid id still blocks it.
subtest 'redefining over a misnamed file next to fitting records' => sub {
  my ( $app, $backend, $dir ) = new_app();
  tool_ok( $app, 'type_define', kontakt_definition() );
  $backend->create_record( 'kontakt', undef, { name => 'Charles' } );
  path( $dir, 'kontakt', 'Ada.yaml' )->spew_utf8("name: Ada\n");

  my $wider = kontakt_definition();
  $wider->{fields}{notiz} = { type => 'string' };
  tool_ok( $app, 'type_define', $wider, 'type_define is no error' );

  my $got = tool_ok( $app, 'type_get', { name => 'kontakt' } );
  is( $got->{type}{fields}{notiz}{type} // '', 'string', 'the new definition is stored' );
};

subtest 'redefining over an unreadable record still fails' => sub {
  my ( $app, $backend, $dir ) = new_app();
  tool_ok( $app, 'type_define', kontakt_definition() );
  $backend->create_record( 'kontakt', undef, { name => 'Charles' } );
  path( $dir, 'kontakt', 'Ada.yaml' )->spew_utf8("name: Ada\n");
  path( $dir, 'kontakt', '0003.yaml' )->spew_utf8("name: [nicht zu\n  : :\n");

  my $wider = kontakt_definition();
  $wider->{fields}{notiz} = { type => 'string' };
  my $error = tool_error( $app, 'type_define', $wider, 'type_incompatible' );
  is_deeply( [ map { $_->{id} } @{ $error->{details} // [] } ], ['0003'], 'details name only the unreadable record' );

  my $got = tool_ok( $app, 'type_get', { name => 'kontakt' } );
  ok( !exists $got->{type}{fields}{notiz}, 'the old definition stays' );
};

#### A backend whose load_type fails for one type

# k26: only unreadable_type from load_type becomes a warning in type_list and
# type_delete; a plain die stays internal, another domain error keeps its code.
{
  package MCP::Data::TestHelper::LoadFailBackend;
  use Moo;
  extends 'MCP::Data::Backend::YAML';
  has fail_type => ( is => 'ro', required => 1 );
  has fail_with => ( is => 'ro', required => 1 );
  around load_type => sub {
    my ( $orig, $self, $name ) = @_;
    $self->fail_with->() if $name eq $self->fail_type;
    return $self->$orig($name);
  };
}

# ( $app ): firma, kontakt and boom stored; load_type of boom runs $fail_with.
sub app_with_failing_type {
  my ( $fail_with ) = @_;
  my ( $setup, undef, $dir ) = new_app();
  tool_ok( $setup, 'type_define', firma_definition() );
  tool_ok( $setup, 'type_define', kontakt_definition() );
  tool_ok( $setup, 'type_define', { name => 'boom', fields => { name => { type => 'string' } } } );
  my ( $app ) = new_app( backend => MCP::Data::TestHelper::LoadFailBackend->new(
    dir       => $dir,
    fail_type => 'boom',
    fail_with => $fail_with,
  ) );
  return $app;
}

subtest 'a plain die from load_type stays internal in type_list and type_delete' => sub {
  my $app = app_with_failing_type( sub { die "disk on fire at /x/Y.pm line 3.\n" } );

  for my $call ( [ 'type_list', {} ], [ 'type_delete', { name => 'kontakt' } ] ) {
    my ( $tool, $args ) = @$call;
    my ( $stderr, $error ) = capture_stderr( sub {
      tool_error( $app, $tool, $args, 'internal', $tool.' fails with internal' );
    } );
    unlike( $error->{message} // '', qr{/}, $tool.': the message holds no path' );
    like( $stderr, qr{disk on fire at /x/Y\.pm line 3}, $tool.': stderr holds the full text' );
  }
  tool_ok( $app, 'type_get', { name => 'kontakt' }, 'kontakt was not deleted' );
};

subtest 'another domain error from load_type keeps its code in type_list and type_delete' => sub {
  my $app = app_with_failing_type( sub {
    MCP::Data::Error->throw( code => 'invalid_name', message => 'boom is no name' );
  } );

  tool_error( $app, 'type_list', {}, 'invalid_name', 'type_list fails with invalid_name' );
  tool_error( $app, 'type_delete', { name => 'kontakt' }, 'invalid_name', 'type_delete fails with invalid_name' );
  tool_ok( $app, 'type_get', { name => 'kontakt' }, 'kontakt was not deleted' );
};

subtest 'ref_type to a type that does not exist yet' => sub {
  my ( $app ) = new_app();
  my $defined = tool_ok( $app, 'type_define', kontakt_definition(), 'kontakt refers to firma, which is missing' );
  is( $defined->{type}{fields}{firma}{ref_type}, 'firma', 'ref_type kept' );
};

# k29: a client on a server without an embedder sees embed on type_define but
# no record_search; the description says embed only works with record_search.
subtest 'type_define: embed says it needs an embedding engine and record_search' => sub {
  my ( $app ) = new_app();
  my $tools = tools_by_name($app);
  ok( !exists $tools->{record_search}, 'no record_search on this server' );
  my $embed = ( ( ( $tools->{type_define} // {} )->{inputSchema} // {} )->{properties} // {} )->{embed} // {};
  my $text  = $embed->{description} // '';
  like( $text, qr/\brecord_search\b/, 'embed names record_search' );
  like( $text, qr/\bembedding\b/i,    'embed says an embedding engine is needed' );
};

done_testing;
