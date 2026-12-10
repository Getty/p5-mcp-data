use strict;
use warnings;
use Test::More;

use File::Temp qw( tempdir );
use FindBin;
use lib $FindBin::Bin.'/lib';

use MCP::Data;
use MCP::Data::Backend::YAML;
use MCP::Data::TestHelper qw(
  firma_definition
  json_text
  kontakt_definition
  new_app
  rpc
  rpc_request
  tool_error
  tool_ok
  tools_by_name
);
use Scalar::Util qw( blessed );

# k39: MCP::Data->new( schema => 'open'|'locked' ) (plan
# docs/superpowers/plans/2026-12-10-config-and-rest-api.md, Aufgabe 2; design
# docs/superpowers/specs/2026-12-10-config-and-rest-api-design.md, "schema: locked").
# Locked: type_define and type_delete are not offered, a call to them is
# schema_locked; types and records stay readable, records stay writable.

# ( $app, $dir ): an MCP::Data with the given schema on a YAML store in which
# an open MCP::Data already defined firma and kontakt.
sub app_with_types {
  my ( $schema ) = @_;
  my ( $open, $backend, $dir ) = new_app();
  tool_ok( $open, 'type_define', firma_definition() );
  tool_ok( $open, 'type_define', kontakt_definition() );
  my $app = MCP::Data->new(
    backend => MCP::Data::Backend::YAML->new( dir => $dir ),
    schema  => $schema,
  );
  return ( $app, $dir );
}

sub tool_names { [ sort map { $_->{name} } $_[0]->tool_specs ] }

subtest 'schema open is the default and offers every type tool' => sub {
  my ( $default ) = new_app();
  my ( $open )    = app_with_types('open');
  for my $case ( [ 'no schema', $default ], [ 'schema open', $open ] ) {
    my ( $label, $app ) = @$case;
    my $names = tool_names($app);
    ok( ( grep { $_ eq 'type_define' } @$names ), $label.': type_define in tool_specs' );
    ok( ( grep { $_ eq 'type_delete' } @$names ), $label.': type_delete in tool_specs' );
  }
  my ( $open_app ) = app_with_types('open');
  tool_ok( $open_app, 'type_define', { name => 'notiz', fields => { text => { type => 'string' } } },
    'schema open: type_define works' );
};

subtest 'schema locked: type_define and type_delete are not offered' => sub {
  my ( $app ) = app_with_types('locked');
  is_deeply(
    tool_names($app),
    [ sort qw( type_get type_list record_create record_get record_update record_delete record_query ) ],
    'tool_specs: the type tools that read and every record tool',
  );
  my $tools = tools_by_name($app);
  ok( !exists $tools->{type_define}, 'tools/list has no type_define' );
  ok( !exists $tools->{type_delete}, 'tools/list has no type_delete' );
  ok( exists $tools->{type_get} && exists $tools->{record_create}, 'tools/list has the others' )
    or diag( 'got: '.join( ', ', sort keys %$tools ) );
};

subtest 'schema locked: call_tool type_define / type_delete is schema_locked' => sub {
  my ( $app, $dir ) = app_with_types('locked');
  my $new = { name => 'notiz', fields => { text => { type => 'string' } } };
  tool_error( $app, 'type_define', $new, 'schema_locked', 'type_define of a new type' );
  tool_error( $app, 'type_define', firma_definition(), 'schema_locked', 'type_define of an existing type' );
  tool_error( $app, 'type_delete', { name => 'kontakt' }, 'schema_locked', 'type_delete of an existing type' );
  tool_error( $app, 'type_delete', { name => 'gibtsnicht' }, 'schema_locked', 'type_delete of an unknown type' );

  ok( !-e "$dir/notiz", 'no type directory written' );
  tool_ok( $app, 'type_get', { name => 'kontakt' }, 'kontakt is still there' );
  tool_error( $app, 'type_get', { name => 'notiz' }, 'unknown_type', 'notiz was not defined' );
};

subtest 'schema locked: the schema_locked error carries no path' => sub {
  my ( $app, $dir ) = app_with_types('locked');
  for my $name (qw( type_define type_delete )) {
    my $res   = $app->call_tool( $name, { name => 'kontakt' } );
    my $error = ( $res // {} )->{error} // {};
    is( $error->{code}, 'schema_locked', $name.': schema_locked' ) or diag( 'got: '.json_text($res) );
    like( $error->{message} // '', qr/\S/, $name.': with a message' );
    unlike( json_text($error), qr/\Q$dir\E/, $name.': no path of the store in the error' );
  }
};

# A tool tools/list does not offer is unknown to the protocol: MCP::Server
# answers a tools/call to it with JSON-RPC -32602 (docs/research/mcp-spec.md,
# "Unknown tool is -32602"). Whatever the answer, it must not write.
subtest 'schema locked: tools/call type_define / type_delete is refused and writes nothing' => sub {
  my ( $app, $dir ) = app_with_types('locked');
  for my $case (
    [ type_define => { name => 'notiz', fields => { text => { type => 'string' } } } ],
    [ type_delete => { name => 'kontakt' } ],
  ) {
    my ( $name, $args ) = @$case;
    my $response = rpc( $app, rpc_request( 'tools/call', { name => $name, arguments => $args } ) ) // {};
    ok( $response->{error} || ( $response->{result} // {} )->{isError}, $name.': refused' )
      or diag( 'got: '.json_text($response) );
  }
  ok( !-e "$dir/notiz", 'no notiz type written' );
  ok( -d "$dir/kontakt", 'kontakt still there' );
};

subtest 'schema locked: records stay writable, types readable' => sub {
  my ( $app ) = app_with_types('locked');
  my $firma = tool_ok( $app, 'record_create', { type => 'firma', data => { name => 'ACME' } } );
  my $id    = ( $firma->{record} // {} )->{id};
  ok( defined $id, 'record_create gives an id' );
  tool_ok( $app, 'record_update', { type => 'firma', id => $id, data => { name => 'ACME AG' } } );
  my $got = tool_ok( $app, 'record_get', { type => 'firma', id => $id } );
  is( ( ( $got->{record} // {} )->{data} // {} )->{name}, 'ACME AG', 'record_update was stored' );
  tool_ok( $app, 'record_query', { type => 'firma' } );
  tool_ok( $app, 'record_delete', { type => 'firma', id => $id } );
  tool_error( $app, 'record_get', { type => 'firma', id => $id }, 'unknown_record', 'record_delete removed it' );

  my $list = tool_ok( $app, 'type_list', {} );
  is_deeply( [ sort map { $_->{name} } @{ $list->{types} // [] } ], [qw( firma kontakt )],
    'type_list lists both types' );
  tool_ok( $app, 'type_get', { name => 'firma' } );
};

subtest 'schema with any other value: new is invalid_argument' => sub {
  for my $schema ( 'bogus', 'LOCKED', '', [] ) {
    my $label = 'schema '.json_text($schema);
    my $err   = eval {
      MCP::Data->new( backend => MCP::Data::Backend::YAML->new( dir => tempdir( CLEANUP => 1 ) ), schema => $schema );
      1;
    } ? undef : $@;
    ok( blessed($err) && $err->isa('MCP::Data::Error'), $label.': new dies with an MCP::Data::Error' )
      or diag( defined $err ? 'got: '.$err : 'new did not die' );
    next unless blessed($err) && $err->isa('MCP::Data::Error');
    is( $err->code, 'invalid_argument', $label.': code invalid_argument' );
    is_deeply( [ map { $_->{field} } @{ $err->details // [] } ], ['schema'], $label.': one detail, field schema' )
      or diag( 'details: '.json_text( $err->details ) );
  }
};

done_testing;
