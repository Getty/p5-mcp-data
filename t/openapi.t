use strict;
use warnings;
use Test::More;

use FindBin;
use JSON::MaybeXS qw( JSON );
use Path::Tiny qw( path tempdir );
use lib $FindBin::Bin.'/lib';

use MCP::Data;
use MCP::Data::Backend::YAML;
use MCP::Data::OpenAPI;
use MCP::Data::Test::FakeEmbedder;
use MCP::Data::TestHelper qw( firma_definition kontakt_definition new_app tool_ok );

# The OpenAPI document of the REST API, plan Aufgabe 5 (k42): built from the
# live types and the tool specs of an MCP::Data.
#
# Every assertion on the document's shape stands on its own. Validation
# against the OpenAPI 3.1 metaschema is an optional author check: it runs
# only where OpenAPI::Modern is installed (not a dependency of MCP-Data) and
# is skipped otherwise.

my $VALIDATOR = eval { require OpenAPI::Modern; require JSON::Schema::Modern::Document::OpenAPI; 1 };

my $JSON = JSON->new->canonical(1)->utf8;

#### Local::LockedData #########################################################

# An MCP::Data without type_define and type_delete in its tool specs.
{
  package Local::LockedData;
  use parent -norequire, 'MCP::Data';

  sub tool_specs { grep { $_->{name} !~ /\Atype_(?:define|delete)\z/ } shift->SUPER::tool_specs(@_) }
}

#### Local::RacyData ###########################################################

# An MCP::Data whose type_get no longer finds firma, as if it was deleted
# between type_list and type_get.
{
  package Local::RacyData;
  use parent -norequire, 'MCP::Data';

  sub call_tool {
    my ( $self, $name, $args ) = @_;
    return { ok => 0, error => { code => 'unknown_type', message => 'gone', details => [] } }
      if $name eq 'type_get' && $args->{name} eq 'firma';
    return $self->SUPER::call_tool( $name, $args );
  }
}

#### Helpers ###################################################################

# The document as a client gets it: through JSON.
sub doc_of {
  my ( %arg ) = @_;
  my $doc = MCP::Data::OpenAPI->document(%arg);
  return $JSON->decode( $JSON->encode($doc) );
}

# Optional author check: the document passes the OAS 3.1 metaschema.
sub openapi_valid {
  my ( $doc, $label ) = @_;
  local $Test::Builder::Level = $Test::Builder::Level + 1;
  return Test::More->builder->skip('OpenAPI::Modern not installed (optional author check)')
    unless $VALIDATOR;
  my $checked = JSON::Schema::Modern::Document::OpenAPI->new(
    canonical_uri => 'http://127.0.0.1:3000/openapi.json',
    schema        => $doc,
  );
  return is_deeply( [ map { ''.$_ } $checked->errors ], [], $label );
}

# The error codes an error response names: its description reads
# "Error code a, b, c." (plus a sentence on internal for 500).
sub codes_of {
  my ( $response ) = @_;
  my ($list) = ( $response->{description} // '' ) =~ /\AError code ([^.]+)\./;
  return [ split /, /, $list // '' ];
}

sub two_types {
  my ( %arg ) = @_;
  my ( $app, $backend, $dir ) = new_app(%arg);
  tool_ok( $app, 'type_define', firma_definition() );
  tool_ok( $app, 'type_define', kontakt_definition() );
  return ( $app, $dir );
}

#### Tests #####################################################################

subtest 'two types, no auth: OpenAPI 3.1.0 with the type mapping' => sub {
  my ( $app ) = two_types();
  my $doc = doc_of( data => $app, server_url => 'http://127.0.0.1:3000' );
  is( $doc->{openapi}, '3.1.0', 'version 3.1.0' );
  openapi_valid( $doc, 'passes the OAS 3.1 metaschema' );
  is_deeply( $doc->{servers}, [ { url => 'http://127.0.0.1:3000' } ], 'servers from server_url' );

  my $k = $doc->{components}{schemas}{kontakt};
  is( $k->{type}, 'object', 'kontakt is an object' );
  is_deeply( $k->{required}, ['name'], 'required lists the required field only' );
  ok( !$k->{additionalProperties}, 'unknown fields are refused' );
  is_deeply( $k->{properties}{name}, { type => 'string' }, 'string' );
  is_deeply( $k->{properties}{geburtstag}, { type => 'string', format => 'date' }, 'date' );
  is_deeply( $k->{properties}{tags}, { type => 'array', items => { type => 'string' } }, 'list' );
  is( $k->{properties}{firma}{type}, 'string', 'ref is a string' );
  like( $k->{properties}{firma}{description}, qr/"firma"/, 'ref names its target type' );
  is( $doc->{components}{schemas}{firma}{required}[0], 'name', 'firma required' );

  my $paths = $doc->{paths};
  is_deeply(
    [ sort keys %$paths ],
    [
      sort qw(
        /types /types/{name}
        /data/firma /data/firma/query /data/firma/{id}
        /data/kontakt /data/kontakt/query /data/kontakt/{id}
      ),
    ],
    'paths per type, no /search without an embedder',
  );
  is_deeply( [ sort grep { $_ ne 'parameters' } keys %{ $paths->{'/types/{name}'} } ],
    [qw( delete get put )], 'type routes' );
  is_deeply( [ sort keys %{ $paths->{'/data/kontakt'} } ], [qw( get post )], 'collection routes' );
  is_deeply( [ sort grep { $_ ne 'parameters' } keys %{ $paths->{'/data/kontakt/{id}'} } ],
    [qw( delete get patch put )], 'record routes' );

  ok( !$doc->{components}{securitySchemes}, 'no securitySchemes without auth' );
  ok( !$doc->{security}, 'no global security without auth' );
  ok( !$paths->{'/data/kontakt'}{get}{responses}{401}, 'no 401 without auth' );
};

subtest 'record id parameter: string with the id pattern of MCP::Data::Type' => sub {
  my ( $app ) = two_types();
  my $doc = doc_of( data => $app );
  my ($p) = grep { $_->{name} eq 'id' } @{ $doc->{paths}{'/data/kontakt/{id}'}{parameters} };
  is( $p->{in}, 'path', 'in path' );
  ok( $p->{required}, 'required' );
  is( $p->{schema}{type}, 'string', 'string' );
  is( $p->{schema}{pattern}, '^[a-z0-9][a-z0-9_-]{0,63}$', 'pattern is the id regex' );
  my $re = qr/$p->{schema}{pattern}/;
  ok( '0001' =~ $re && '../etc' !~ $re && '_type' !~ $re, 'pattern accepts ids, refuses paths' );
  my ($n) = grep { $_->{name} eq 'name' } @{ $doc->{paths}{'/types/{name}'}{parameters} };
  is( $n->{schema}{pattern}, '^[a-z][a-z0-9_]{0,63}$', 'type name pattern' );
};

subtest 'request and response schemas, error schema, status codes' => sub {
  my ( $app ) = two_types();
  my $doc = doc_of( data => $app );
  my $s   = $doc->{components}{schemas};
  is_deeply( [ sort keys %{ $s->{Error}{properties} } ], ['error'], 'Error has error' );
  is_deeply( [ sort keys %{ $s->{Error}{properties}{error}{properties} } ], [qw( code details message )],
    'error has code, message, details' );
  is_deeply( $s->{Error}{properties}{error}{required}, [qw( code message details )],
    'error requires code, message, details' );

  my $tput = $doc->{paths}{'/types/{name}'}{put};
  is_deeply( [ sort keys %{ $tput->{responses} } ], [qw( 200 400 403 409 500 )], 'type put status codes' );
  is_deeply( codes_of( $tput->{responses}{403} ), ['type_protected'], 'type put 403 names type_protected' );

  for my $m (qw( get patch delete )) {
    is_deeply( codes_of( $doc->{paths}{'/data/kontakt/{id}'}{$m}{responses}{404} ),
      [qw( unknown_type unknown_record not_found )], $m.' record: 404 names unknown_type, unknown_record, not_found' );
  }

  my $create = $doc->{paths}{'/data/kontakt'}{post};
  is_deeply( [ sort keys %{ $create->{responses} } ], [qw( 201 400 404 409 500 )], 'create status codes' );
  my $body = $create->{requestBody}{content}{'application/json'}{schema};
  is( $body->{properties}{data}{'$ref'}, '#/components/schemas/kontakt', 'create body data is the type' );
  is_deeply( $body->{required}, ['data'], 'create body requires data' );
  ok( $body->{properties}{id}, 'create body takes an optional id' );
  is( $create->{responses}{400}{content}{'application/json'}{schema}{'$ref'}, '#/components/schemas/Error',
    '400 carries Error' );
  like( $create->{responses}{409}{description}, qr/record_exists/, '409 names record_exists' );

  my $patch = $doc->{paths}{'/data/kontakt/{id}'}{patch};
  my $pdata = $patch->{requestBody}{content}{'application/json'}{schema}{properties}{data};
  is( $pdata->{'$ref'}, '#/components/schemas/kontakt.patch', 'patch body data is the patch schema' );
  my $ps = $s->{'kontakt.patch'};
  ok( !$ps->{required}, 'patch schema has no required' );
  is_deeply( $ps->{properties}{name}{type}, [ 'string', 'null' ], 'patch fields take null' );

  my $put = $doc->{paths}{'/data/kontakt/{id}'}{put};
  is_deeply( [ sort keys %{ $put->{responses} } ], [qw( 201 400 404 409 500 )], 'put record status codes' );
  my $get = $doc->{paths}{'/data/kontakt/{id}'}{get};
  is_deeply( [ sort keys %{ $get->{responses} } ], [qw( 200 400 404 500 )], 'get record status codes' );
  is( $get->{responses}{200}{content}{'application/json'}{schema}{properties}{record}{'$ref'},
    '#/components/schemas/kontakt.record', 'get returns the record envelope' );

  my $tdel = $doc->{paths}{'/types/{name}'}{delete};
  is_deeply( [ sort keys %{ $tdel->{responses} } ], [qw( 200 400 403 404 409 500 )],
    'type delete status codes' );
  like( $tdel->{responses}{409}{description}, qr/type_not_empty.*type_referenced/s, '409 names its codes' );

  my $p    = $doc->{paths};
  my $d500 = sub { $_[0]{responses}{500}{description} };
  for my $op (
    [ '/types/{name}', 'get' ],
    [ '/types/{name}', 'delete' ],
    [ '/types/{name}', 'put' ],
    [ '/data/kontakt', 'get' ],
    [ '/data/kontakt', 'post' ],
  ) {
    my ( $path, $method ) = @$op;
    like( $d500->( $p->{$path}{$method} ), qr/unreadable_type/, $method.' '.$path.': 500 names unreadable_type' );
  }
  for my $m (qw( get patch put delete )) {
    like( $d500->( $p->{'/data/kontakt/{id}'}{$m} ), qr/unreadable_type/, $m.' record: 500 names unreadable_type' );
    like( $d500->( $p->{'/data/kontakt/{id}'}{$m} ), qr/internal/, $m.' record: 500 names internal' );
  }
  like( $d500->( $p->{'/data/kontakt/query'}{post} ), qr/unreadable_type/, 'query: unreadable_type' );
  like( $d500->( $p->{'/data/kontakt/{id}'}{$_} ), qr/unreadable_record/, $_.' record: 500 names unreadable_record' )
    for qw( get patch );
  unlike( $d500->( $p->{'/data/kontakt/{id}'}{$_} ), qr/unreadable_record/, $_.' record: no unreadable_record' )
    for qw( put delete );
  unlike( $d500->( $p->{'/data/kontakt'}{post} ), qr/unreadable_record/, 'create: no unreadable_record' );
  unlike( $d500->( $p->{'/types'}{get} ), qr/unreadable/, 'type_list: unreadable types are warnings' );

  my $list = $doc->{paths}{'/data/kontakt'}{get};
  is_deeply( [ sort map { $_->{name} } @{ $list->{parameters} } ], [qw( filter limit offset sort )],
    'GET /data/{type} query parameters' );
  is( ( grep { $_->{name} eq 'filter' } @{ $list->{parameters} } )[0]{in}, 'query', 'filter in query' );
  my %qtype = map { $_->{name} => $_->{schema}{type} } @{ $list->{parameters} };
  is( $qtype{$_}, 'integer', $_.' is an integer' ) for qw( limit offset );
};

subtest 'auth: securitySchemes only for configured schemes, global alternatives' => sub {
  my ( $app ) = two_types();
  my $doc = doc_of( data => $app, auth => { bearer => 1, api_key_header => 1, basic => 1 } );
  openapi_valid( $doc, 'valid with auth' );
  my $ss = $doc->{components}{securitySchemes};
  is_deeply( $ss->{bearer},  { type => 'http',   scheme => 'bearer' }, 'bearer' );
  is_deeply( $ss->{api_key}, { type => 'apiKey', in => 'header', name => 'X-API-Key' }, 'api key header' );
  is_deeply( $ss->{basic},   { type => 'http',   scheme => 'basic' }, 'basic' );
  is_deeply( $doc->{security}, [ { api_key => [] }, { basic => [] }, { bearer => [] } ], 'alternatives' );
  ok( $doc->{paths}{'/data/kontakt'}{get}{responses}{401}, '401 with auth' );
  for my $op ( [ '/data/kontakt', 'get' ], [ '/data/kontakt', 'post' ], [ '/types/{name}', 'put' ], [ '/types', 'get' ] ) {
    is_deeply( codes_of( $doc->{paths}{ $op->[0] }{ $op->[1] }{responses}{401} ), ['unauthorized'],
      uc( $op->[1] ).' '.$op->[0].': 401 names unauthorized' );
  }
  is_deeply( codes_of( $doc->{paths}{'/data/kontakt'}{get}{responses}{404} ), [qw( unknown_type not_found )],
    '404 of a query names unknown_type and not_found' );
  ok( $doc->{paths}{'/data/kontakt'}{post}{responses}{403}, 'write gets 403 (access_denied) with auth' );
  ok( !$doc->{paths}{'/data/kontakt'}{get}{responses}{403}, 'read gets no 403' );

  my $one = doc_of( data => $app, auth => { bearer => 1, basic => 0 } );
  is_deeply( [ keys %{ $one->{components}{securitySchemes} } ], ['bearer'], 'only bearer configured' );
  is_deeply( $one->{security}, [ { bearer => [] } ], 'security lists bearer only' );

  my $none = doc_of( data => $app, auth => {} );
  ok( !$none->{components}{securitySchemes} && !$none->{security}, 'empty auth: no security' );

  ok( !eval { MCP::Data::OpenAPI->document( data => $app, auth => { bearr => 1 } ); 1 }, 'unknown auth key croaks' );
  like( $@, qr/bearr/, 'error names the key' );
  ok( !eval { MCP::Data::OpenAPI->document(); 1 }, 'missing data croaks' );
};

subtest 'no type_define/type_delete spec: no PUT/DELETE /types/{name}' => sub {
  my $dir   = tempdir( CLEANUP => 1 );
  my $setup = MCP::Data->new( backend => MCP::Data::Backend::YAML->new( dir => $dir ) );
  tool_ok( $setup, 'type_define', firma_definition() );
  my $app = Local::LockedData->new( backend => MCP::Data::Backend::YAML->new( dir => $dir ) );
  my $doc = doc_of( data => $app );
  is_deeply( [ sort grep { $_ ne 'parameters' } keys %{ $doc->{paths}{'/types/{name}'} } ], ['get'],
    'only GET /types/{name}' );
  ok( $doc->{paths}{'/data/firma'}, 'data paths stay' );
  openapi_valid( $doc, 'valid' );
};

subtest 'with an embedder: /search only for types with embed fields' => sub {
  my $dir = tempdir( CLEANUP => 1 );
  my $app = MCP::Data->new(
    backend  => MCP::Data::Backend::YAML->new( dir => $dir ),
    embedder => MCP::Data::Test::FakeEmbedder->new( vectors => {} ),
  );
  tool_ok( $app, 'type_define', firma_definition() );
  tool_ok( $app, 'type_define', kontakt_definition() );
  my $doc    = doc_of( data => $app );
  my $search = $doc->{paths}{'/data/kontakt/search'}{post};
  ok( $search, '/data/kontakt/search' );
  ok( !$doc->{paths}{'/data/firma/search'}, 'no search for a type without embed' );
  is_deeply( [ sort keys %{ $search->{responses} } ], [qw( 200 400 404 500 502 )], 'search status codes' );
  like( $search->{responses}{400}{description}, qr/not_searchable/, 'search 400 names not_searchable' );
  like( $search->{responses}{500}{description}, qr/unreadable_type/, 'search 500 names unreadable_type' );
  my $body = $search->{requestBody}{content}{'application/json'}{schema};
  is_deeply( $body->{required}, ['text'], 'search body requires text' );
  my $item = $search->{responses}{200}{content}{'application/json'}{schema}{properties}{records}{items};
  is( $item->{allOf}[0]{'$ref'}, '#/components/schemas/kontakt.record', 'search records are kontakt records' );
  is( $item->{allOf}[1]{properties}{score}{type}, 'number', 'with a score' );
  openapi_valid( $doc, 'valid' );
};

subtest 'unreadable type is left out, the live state counts' => sub {
  my ( $app, $dir ) = two_types();
  path($dir)->child('kaputt')->mkpath;
  path($dir)->child( 'kaputt', '_type.yaml' )->spew_utf8("name: [unclosed\n");
  is( scalar @{ $app->call_tool( 'type_list', {} )->{result}{warnings} }, 1, 'type_list warns' );
  my $doc = doc_of( data => $app );
  ok( !$doc->{components}{schemas}{kaputt}, 'no schema for the unreadable type' );
  ok( !$doc->{paths}{'/data/kaputt'}, 'no paths for it' );
  ok( $doc->{paths}{'/data/kontakt'}, 'readable types stay' );

  tool_ok( $app, 'type_define', { name => 'ort', fields => { plz => { type => 'integer', required => JSON->true } } } );
  my $after = doc_of( data => $app );
  is_deeply( $after->{components}{schemas}{ort}{properties}{plz}, { type => 'integer' }, 'a new type appears' );
  ok( $after->{paths}{'/data/ort/{id}'}, 'with its paths' );
};

subtest 'a type type_get cannot return (gone since type_list) is left out' => sub {
  my $dir = tempdir( CLEANUP => 1 );
  my $app = Local::RacyData->new( backend => MCP::Data::Backend::YAML->new( dir => $dir ) );
  tool_ok( $app, 'type_define', firma_definition() );
  tool_ok( $app, 'type_define', kontakt_definition() );
  my $doc = doc_of( data => $app );
  ok( !$doc->{components}{schemas}{firma} && !$doc->{paths}{'/data/firma'}, 'firma left out' );
  ok( $doc->{paths}{'/data/kontakt'}, 'kontakt stays' );
  is_deeply( [ sort grep { m{^/data/} } keys %{ $doc->{paths} } ],
    [ '/data/kontakt', '/data/kontakt/query', '/data/kontakt/{id}' ], 'only kontakt data paths' );
  openapi_valid( $doc, 'valid' );
};

subtest 'no types: still a valid document' => sub {
  my ( $app ) = new_app();
  my $doc = doc_of( data => $app );
  is_deeply( [ sort keys %{ $doc->{paths} } ], [ '/types', '/types/{name}' ], 'only type paths' );
  openapi_valid( $doc, 'valid' );
};

done_testing;
