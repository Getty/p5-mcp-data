use strict;
use warnings;
use utf8;
use Test::More;
use FindBin;
use lib $FindBin::Bin.'/lib';

use Mojo::JSON qw( encode_json );
use Mojo::Util qw( url_escape );

use MCP::Data::REST;
use MCP::Data::TestHelper qw( firma_definition );
use MCP::Data::TestREST qw( error_is rest_app );

# What stops a page on another site, and a request that is too big, from using the
# REST API (plan docs/superpowers/plans/2026-12-10-config-and-rest-api.md, Aufgabe 4,
# review 1 of k41): a body is only read as JSON when it says so (a form or text/plain
# body is what a browser sends cross-site without asking), Mojolicious' _method
# override does not turn a POST into a DELETE, a request over the size limit is 413
# with a plain message, and without credentials only a loopback Host is served
# (DNS rebinding).

delete $ENV{MOJO_MCP_VERSION};

sub setup {
  my ( %arg ) = @_;
  my $s = rest_app(%arg);
  die 'type_define failed' unless $s->{data}->call_tool( type_define => firma_definition() )->{ok};
  die 'record_create failed'
    unless $s->{data}->call_tool( record_create => { type => 'firma', data => { name => 'ACME' } } )->{ok};
  return $s;
}

sub names {
  my ( $s ) = @_;
  return [ map { $_->{data}{name} } @{ $s->{data}->call_tool( record_query => { type => 'firma' } )->{result}{records} } ];
}

#### Content-Type #############################################################

subtest 'a body is JSON only with Content-Type application/json' => sub {
  my $s = setup();
  my $t = $s->{t};
  my $json = '{"data":{"name":"Evil"}}';
  my @wrong = (
    'text/plain',
    'text/plain;charset=UTF-8',
    'application/x-www-form-urlencoded',
    'multipart/form-data; boundary=x',
    'application/jsonx',
    'application/vnd.api+json',
    'text/json',
  );
  for my $type (@wrong) {
    $t->post_ok( '/data/firma' => { 'Content-Type' => $type } => $json );
    my $error = error_is( $t, 400, 'invalid_argument', 'POST with '.$type );
    ok( ( grep { ( $_->{field} // '' ) eq 'content_type' } @{ $error->{details} } ), $type.': details name content_type' );
  }
  $t->post_ok( '/data/firma' => $json );
  error_is( $t, 400, 'invalid_argument', 'POST with a body and no Content-Type' );
  $t->post_ok( '/data/firma/query' => { 'Content-Type' => 'text/plain' } => '{}' );
  error_is( $t, 400, 'invalid_argument', 'POST query with text/plain' );
  $t->patch_ok( '/data/firma/0001' => { 'Content-Type' => 'text/plain' } => $json );
  error_is( $t, 400, 'invalid_argument', 'PATCH with text/plain' );
  $t->put_ok( '/data/firma/other' => { 'Content-Type' => 'text/plain' } => $json );
  error_is( $t, 400, 'invalid_argument', 'PUT a record with text/plain' );
  $t->put_ok( '/types/ort' => { 'Content-Type' => 'text/plain' } => '{"fields":{"name":{"type":"string"}}}' );
  error_is( $t, 400, 'invalid_argument', 'PUT a type with text/plain' );
  is_deeply( names($s), ['ACME'], 'nothing was created or changed' );
  ok( !$s->{data}->call_tool( type_get => { name => 'ort' } )->{ok}, 'no type ort' );

  # What stays valid.
  for my $type ( 'application/json', 'application/json; charset=utf-8', 'Application/JSON', 'application/json;charset=UTF-8' ) {
    $t->post_ok( '/data/firma' => { 'Content-Type' => $type } => '{"data":{"name":"Ok"}}' )
      ->status_is( 201, $type.': 201' );
  }
  $t->post_ok('/data/firma/query')->status_is( 200, 'no body, no Content-Type: still a query' );
  $t->post_ok( '/data/firma/query' => { 'Content-Type' => 'text/plain' } )
    ->status_is( 200, 'no body with another Content-Type: the empty object' );
  $t->delete_ok('/data/firma/0001')->status_is( 200, 'DELETE needs no body' );
};

#### Method override ##########################################################

subtest '_method does not change the method' => sub {
  my $s = setup();
  my $t = $s->{t};
  $t->post_ok( '/data/firma/0001?_method=DELETE' );
  error_is( $t, 400, 'invalid_argument', 'POST ?_method=DELETE' );
  $t->post_ok( '/data/firma/0001?_method=DELETE' => json => {} );
  error_is( $t, 400, 'invalid_argument', 'POST ?_method=DELETE with a JSON body' );
  $t->post_ok( '/types/firma?_method=DELETE' );
  error_is( $t, 400, 'invalid_argument', 'POST /types/firma?_method=DELETE' );
  $t->get_ok( '/data/firma?_method=DELETE' );
  error_is( $t, 400, 'invalid_argument', 'GET ?_method' );
  is_deeply( names($s), ['ACME'], 'the record is still there' );
  ok( $s->{data}->call_tool( type_get => { name => 'firma' } )->{ok}, 'the type is still there' );
};

#### Non-ASCII in GET filter and sort ##########################################

subtest 'GET filter and sort with non-ASCII text' => sub {
  my $s = setup();
  my $t = $s->{t};
  $s->{data}->call_tool( record_create => { type => 'firma', data => { name => $_ } } ) for ( 'Müller', 'Ärger', '日本' );
  my $get = sub {
    my ( %q ) = @_;
    return '/data/firma?'.join( '&', map { $_.'='.url_escape( $q{$_} ) } sort keys %q );
  };
  $t->get_ok( $get->( filter => encode_json( { name => 'Müller' } ) ) )->status_is(200)
    ->json_is( '/total' => 1 )->json_is( '/records/0/data/name' => 'Müller' );
  $t->get_ok( $get->( filter => encode_json( { name => '日本' } ) ) )->status_is(200)
    ->json_is( '/total' => 1 )->json_is( '/records/0/data/name' => '日本' );
  $t->get_ok( $get->( filter => encode_json( { name => { ne => 'Müller' } } ), sort => encode_json( [ { field => 'name', dir => 'asc' } ] ) ) )
    ->status_is(200)->json_is( '/total' => 3 );
  # A filter that is no JSON stays a 400 for the field, not a crash.
  $t->get_ok( '/data/firma?filter='.url_escape("{\"name\":\"M\xFC") );
  error_is( $t, 400, undef, 'a filter with broken UTF-8' );
};

#### Size limit ###############################################################

subtest 'a request over the limit: 413 with a clear message' => sub {
  my $s = setup();
  my $t = $s->{t};
  $s->{app}->max_request_size(300);
  $t->post_ok( '/data/firma' => json => { data => { name => 'x' x 1000 } } );
  my $error = error_is( $t, 413, 'request_too_large', 'POST of 1000 characters over a limit of 300 bytes' );
  like( $error->{message}, qr/too large/, 'the message says so' );
  like( $error->{message}, qr/\b300\b/, 'and names the limit' );
  unlike( $error->{message}, qr/Maximum/i, 'not the raw text of Mojolicious' );
  is_deeply( names($s), ['ACME'], 'nothing was created' );
  $t->post_ok( '/data/firma' => json => { data => { name => 'small' } } )->status_is( 201, 'a body under the limit' );
};

#### Host header without credentials ##########################################

subtest 'without credentials only a loopback Host is served' => sub {
  my $s = setup();
  my $t = $s->{t};
  for my $host ( 'evil.example', 'evil.example:3000', '10.0.0.5', 'localhost.evil.example', '127.0.0.1.evil.example',
    '128.0.0.1', '127.0.0.256', '0.0.0.0', '[::2]', 'evil.example:3000, localhost' ) {
    $t->get_ok( '/types' => { Host => $host } );
    error_is( $t, 403, 'access_denied', 'GET /types with Host '.$host );
  }
  $t->delete_ok( '/data/firma/0001' => { Host => 'evil.example' } );
  error_is( $t, 403, 'access_denied', 'DELETE with a foreign Host' );
  $t->get_ok( '/types' => { Host => 'evil.example' } );
  unlike( $t->tx->res->body, qr/ACME|firma/, 'the refusal tells nothing of the data' );
  is_deeply( names($s), ['ACME'], 'nothing was deleted' );

  for my $host ( 'localhost', 'localhost:3000', 'LOCALHOST', '127.0.0.1', '127.0.0.1:8080', '127.5.6.7', '[::1]', '[::1]:3000' ) {
    $t->get_ok( '/types' => { Host => $host } )->status_is( 200, 'Host '.$host );
  }
};

subtest 'with credentials the Host is not checked' => sub {
  my $s = setup( auth => { keys => [ { name => 'a', key => 'secret-key-1', access => 'write' } ] } );
  $s->{t}->get_ok( '/types' => { Host => 'api.example.org', Authorization => 'Bearer secret-key-1' } )
    ->status_is( 200, 'a public name with a key' );
};

subtest 'is_loopback_host' => sub {
  my @yes = ( 'localhost', 'LocalHost', '127.0.0.1', '127.255.255.254', '[::1]', '::1' );
  my @no  = ( undef, '', 'evil.example', 'localhost.', 'xlocalhost', '127.0.0.1x', '127.0.0', '127.0.0.1.1', '127.0.0.256',
    '127.0.0.01', '10.0.0.1', '0.0.0.0', '::', '[::2]', [] );
  ok( MCP::Data::REST->is_loopback_host($_), ( $_ // 'undef' ).' is loopback' ) for @yes;
  ok( !MCP::Data::REST->is_loopback_host($_), ( ref $_ ? 'a reference' : defined $_ ? "'$_'" : 'undef' ).' is no loopback' ) for @no;
};

#### Config of the application ############################################

subtest 'swagger_ui needs openapi' => sub {
  my $app = eval { MCP::Data::REST->new( data => setup()->{data}, openapi => 0, swagger_ui => 1 ) };
  ok( !$app, 'new refuses swagger_ui without openapi' );
  like( $@, qr/swagger_ui needs openapi/, 'and says why' );
};

done_testing;
