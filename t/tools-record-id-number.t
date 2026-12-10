use strict;
use warnings;
use Test::More;

use B;
use FindBin;
use JSON::MaybeXS qw( JSON );
use lib $FindBin::Bin.'/lib';

use MCP::Data::TestHelper qw(
  firma_definition
  json_text
  new_app
  rpc
  rpc_request
  tool_ok
);

# k32: a client sends a digits-only id as a JSON number (the id parameter has
# no type in its schema). Live: record_create with id 1984 failed with
# "invalid_argument: 1 problem / - id: must be text". The id of
# record_create/get/update/delete takes an integer >= 0 as its decimal text,
# then the usual id pattern; 1.5, -3, true/false and objects stay
# "id: must be text".

# The arguments are decoded from JSON text, so a number in it reaches
# MCP::Server->handle as a Perl number, the way the stdio transport hands it on.
sub call {
  my ( $app, $tool, $arguments_json ) = @_;
  my $arguments = JSON->new->decode($arguments_json);
  my $response  = rpc( $app, rpc_request( 'tools/call', { name => $tool, arguments => $arguments } ) );
  return $response->{result} // {};
}

sub result_text {
  my ( $result ) = @_;
  return join "\n", map { $_->{text} // '' } @{ $result->{content} // [] };
}

# The tool call succeeds; returns its structuredContent.
sub call_ok {
  my ( $app, $tool, $arguments_json, $label ) = @_;
  local $Test::Builder::Level = $Test::Builder::Level + 1;
  my $result = call( $app, $tool, $arguments_json );
  ok( !$result->{isError}, $label ) or diag( 'got: '.json_text($result) );
  return $result->{structuredContent} // {};
}

# The tool call is an isError result "invalid_argument: ..." with the line
# "- id: must be text".
sub id_refused {
  my ( $app, $tool, $arguments_json, $label ) = @_;
  local $Test::Builder::Level = $Test::Builder::Level + 1;
  subtest $label => sub {
    my $result = call( $app, $tool, $arguments_json );
    my $text   = result_text($result);
    ok( $result->{isError}, 'isError is true' ) or diag( 'got: '.json_text($result) );
    like( $text, qr/\Ainvalid_argument:/,       'text starts with invalid_argument:' );
    like( $text, qr/^- id: must be text$/m,     'the line "- id: must be text"' );
  };
}

subtest 'the decoded id is a JSON number, not text' => sub {
  for my $json ( '{"id":1984}', '{"id":0}', '{"id":1.5}', '{"id":-3}' ) {
    my $id = JSON->new->decode($json)->{id};
    my $flags = B::svref_2object( \$id )->FLAGS;
    ok( !ref $id, $json.': id is a plain scalar' );
    ok( $flags & ( B::SVf_IOK | B::SVf_NOK ), $json.': id is a number' );
    ok( !( $flags & B::SVf_POK ), $json.': id is not a string' );
    unlike( json_text( [$id] ), qr/"/, $json.': id encodes back without quotes' );
  }
};

subtest 'record tools take a non-negative integer id as its decimal text' => sub {
  my ( $app ) = new_app();
  tool_ok( $app, 'type_define', firma_definition() );

  my $created = call_ok( $app, 'record_create', '{"type":"firma","id":1984,"data":{"name":"Orwell & Co"}}',
    'record_create with id 1984' );
  is( ( $created->{record} // {} )->{id}, '1984', 'record id is "1984"' );
  like( json_text( $created->{record} // {} ), qr/"id":"1984"/, 'the id comes back as text' );

  my $got = call_ok( $app, 'record_get', '{"type":"firma","id":1984}', 'record_get with id 1984' );
  is_deeply( $got->{record}, { type => 'firma', id => '1984', data => { name => 'Orwell & Co' } },
    'record_get with the number finds the record' );

  my $updated = call_ok( $app, 'record_update', '{"type":"firma","id":1984,"data":{"name":"Big Brother"}}',
    'record_update with id 1984' );
  is_deeply( $updated->{record}, { type => 'firma', id => '1984', data => { name => 'Big Brother' } },
    'record_update with the number changes the record' );

  my $deleted = call_ok( $app, 'record_delete', '{"type":"firma","id":1984}', 'record_delete with id 1984' );
  is_deeply( $deleted, { deleted => { type => 'firma', id => '1984' } }, 'record_delete with the number deletes it' );
  ok( call( $app, 'record_get', '{"type":"firma","id":"1984"}' )->{isError}, 'the record is gone' );

  my $zero = call_ok( $app, 'record_create', '{"type":"firma","id":0,"data":{"name":"Null"}}',
    'record_create with id 0' );
  is( ( $zero->{record} // {} )->{id}, '0', 'record id is "0"' );
  is( ( call_ok( $app, 'record_get', '{"type":"firma","id":0}', 'record_get with id 0' )->{record} // {} )->{id},
    '0', 'record_get with 0 finds it' );
};

subtest 'other non-text ids stay "id: must be text"' => sub {
  my ( $app ) = new_app();
  tool_ok( $app, 'type_define', firma_definition() );
  tool_ok( $app, 'record_create', { type => 'firma', id => '1', data => { name => 'Eins' } } );

  for my $id ( '1.5', '-3', 'true', 'false', '[1]', '{}' ) {
    id_refused( $app, 'record_create', '{"type":"firma","id":'.$id.',"data":{"name":"x"}}',
      'record_create with id '.$id );
    id_refused( $app, 'record_get',    '{"type":"firma","id":'.$id.'}',  'record_get with id '.$id );
    id_refused( $app, 'record_update', '{"type":"firma","id":'.$id.',"data":{"name":"x"}}',
      'record_update with id '.$id );
    id_refused( $app, 'record_delete', '{"type":"firma","id":'.$id.'}',  'record_delete with id '.$id );
  }
};

done_testing;
