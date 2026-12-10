use strict;
use warnings;
use Test::More;
use FindBin;
use lib $FindBin::Bin.'/lib';

use Mojo::JSON qw( decode_json encode_json );
use Path::Tiny qw( path );

use MCP::Data::TestHelper qw( capture_stderr firma_definition kontakt_definition );
use MCP::Data::TestREST qw( error_is notiz_definition rest_app );

# The routes of the REST API (plan docs/superpowers/plans/2026-12-10-config-and-rest-api.md,
# Aufgabe 4, k41; design docs/superpowers/specs/2026-12-10-config-and-rest-api-design.md,
# "REST-API"): every route once with success and once with an error, the status code of
# each error code, the body of a success (the tool's result as it is) and of an error
# ({ error: { code, message, details } }), and no file path in any 500 answer. No
# authentication configured here: t/rest-auth.t covers that.

delete $ENV{MOJO_MCP_VERSION};

# The body of a success is the tool's result, unchanged (design, "REST-API").
sub same_as_tool {
  my ( $t, $data, $tool, $args, $label ) = @_;
  local $Test::Builder::Level = $Test::Builder::Level + 1;
  my $res = $data->call_tool( $tool, $args );
  ok( $res->{ok}, $label.': tool '.$tool.' succeeds' ) or diag explain $res;
  is_deeply( $t->tx->res->json, decode_json( encode_json( $res->{result} ) ), $label.': body is the result of '.$tool );
}

sub firma_and_kontakt {
  my ( %arg ) = @_;
  my $s = rest_app(%arg);
  for my $def ( firma_definition(), kontakt_definition() ) {
    my $res = $s->{data}->call_tool( type_define => $def );
    die 'type_define '.$def->{name}.' failed' unless $res->{ok};
  }
  return $s;
}

#### Type routes ##############################################################

subtest 'GET /types' => sub {
  my $s = firma_and_kontakt();
  my $t = $s->{t};
  $t->get_ok('/types')->status_is(200)->content_type_like(qr{\Aapplication/json});
  same_as_tool( $t, $s->{data}, type_list => {}, 'GET /types' );
  is_deeply( [ sort map { $_->{name} } @{ $t->tx->res->json('/types') // [] } ], [qw( firma kontakt )], 'both types listed' );
};

subtest 'GET /types/{name}' => sub {
  my $s = firma_and_kontakt();
  my $t = $s->{t};
  $t->get_ok('/types/firma')->status_is(200);
  same_as_tool( $t, $s->{data}, type_get => { name => 'firma' }, 'GET /types/firma' );

  $t->get_ok('/types/nope');
  error_is( $t, 404, 'unknown_type', 'GET /types/nope' );
  $t->get_ok('/types/Nope');
  error_is( $t, 400, 'invalid_name', 'GET /types/Nope' );
};

subtest 'PUT /types/{name}' => sub {
  my $s = rest_app();
  my $t = $s->{t};
  $t->put_ok( '/types/ort' => json => {
    description => 'Orte',
    fields      => { name => { type => 'string', required => Mojo::JSON->true } },
  } )->status_is(200)->json_is( '/type/name' => 'ort' )->json_is( '/type/description' => 'Orte' );
  my $get = $s->{data}->call_tool( type_get => { name => 'ort' } );
  ok( $get->{ok}, 'type ort is stored' );
  same_as_tool( $t, $s->{data}, type_get => { name => 'ort' }, 'PUT /types/ort' );

  $t->put_ok( '/types/ort2' => json => { fields => { name => { type => 'nope' } } } );
  my $error = error_is( $t, 400, 'invalid_type', 'PUT with a wrong field type' );
  ok( ( grep { ( $_->{field} // '' ) =~ /name/ } @{ $error->{details} // [] } ), 'details name the field' );
  ok( !$s->{data}->call_tool( type_get => { name => 'ort2' } )->{ok}, 'ort2 not stored' );
};

subtest 'DELETE /types/{name}' => sub {
  my $s = firma_and_kontakt();
  my $t = $s->{t};
  $s->{data}->call_tool( record_create => { type => 'firma', data => { name => 'ACME' } } );

  $t->delete_ok('/types/firma');
  error_is( $t, 409, 'type_not_empty', 'DELETE a type with records' );

  $t->delete_ok('/types/kontakt')->status_is(200)->json_is( '/deleted' => 'kontakt' );
  ok( !$s->{data}->call_tool( type_get => { name => 'kontakt' } )->{ok}, 'kontakt is gone' );

  $t->delete_ok('/types/kontakt');
  error_is( $t, 404, 'unknown_type', 'DELETE a type that is gone' );
};

subtest 'type errors with status 409' => sub {
  my $s = firma_and_kontakt();
  my $t = $s->{t};

  # firma is the ref_type of kontakt.firma.
  $t->delete_ok('/types/firma');
  error_is( $t, 409, 'type_referenced', 'DELETE a referenced type' );

  # A stored record lacks the new required field.
  $s->{data}->call_tool( record_create => { type => 'firma', data => { name => 'ACME' } } );
  $t->put_ok( '/types/firma' => json => {
    fields => {
      name  => { type => 'string', required => Mojo::JSON->true },
      sitz  => { type => 'string', required => Mojo::JSON->true },
    },
  } );
  error_is( $t, 409, 'type_incompatible', 'PUT a definition the records do not fit' );
};

#### Record routes ############################################################

subtest 'POST /data/{type}' => sub {
  my $s = firma_and_kontakt();
  my $t = $s->{t};
  $t->post_ok( '/data/firma' => json => { data => { name => 'ACME' } } )
    ->status_is(201)
    ->json_is( '/record/type' => 'firma' )
    ->json_is( '/record/id'   => '0001' )
    ->json_is( '/record/data' => { name => 'ACME' } );
  $t->post_ok( '/data/firma' => json => { id => 'globex', data => { name => 'Globex' } } )
    ->status_is(201)->json_is( '/record/id' => 'globex' );
  same_as_tool( $t, $s->{data}, record_get => { type => 'firma', id => 'globex' }, 'POST with an id' );

  $t->post_ok( '/data/firma' => json => { data => {} } );
  my $error = error_is( $t, 400, 'invalid_data', 'POST without a required field' );
  ok( ( grep { ( $_->{field} // '' ) eq 'name' } @{ $error->{details} // [] } ), 'details name the field' );

  $t->post_ok( '/data/kontakt' => json => { data => { name => 'Ada', firma => '0099' } } );
  error_is( $t, 400, 'dangling_ref', 'POST with a ref to a missing record' );

  $t->post_ok( '/data/firma' => json => { id => 'Bad Id', data => { name => 'X' } } );
  error_is( $t, 400, 'invalid_name', 'POST with an invalid id' );

  $t->post_ok( '/data/firma' => json => { id => 'globex', data => { name => 'X' } } );
  error_is( $t, 409, 'record_exists', 'POST with an id that exists' );

  $t->post_ok( '/data/nope' => json => { data => { name => 'X' } } );
  error_is( $t, 404, 'unknown_type', 'POST to an unknown type' );
};

subtest 'GET /data/{type}/{id}' => sub {
  my $s = firma_and_kontakt();
  my $t = $s->{t};
  $s->{data}->call_tool( record_create => { type => 'firma', data => { name => 'ACME' } } );
  $t->get_ok('/data/firma/0001')->status_is(200)->json_is( '/record/data/name' => 'ACME' );
  same_as_tool( $t, $s->{data}, record_get => { type => 'firma', id => '0001' }, 'GET /data/firma/0001' );

  $t->get_ok('/data/firma/0099');
  error_is( $t, 404, 'unknown_record', 'GET a missing record' );
  $t->get_ok('/data/nope/0001');
  error_is( $t, 404, 'unknown_type', 'GET in an unknown type' );
};

subtest 'PATCH /data/{type}/{id}' => sub {
  my $s = firma_and_kontakt();
  my $t = $s->{t};
  $s->{data}->call_tool( record_create => { type => 'kontakt', data => { name => 'Ada', tags => ['x'] } } );
  $t->patch_ok( '/data/kontakt/0001' => json => { data => { geburtstag => '1815-12-10', tags => undef } } )
    ->status_is(200)
    ->json_is( '/record/data' => { name => 'Ada', geburtstag => '1815-12-10' } );
  same_as_tool( $t, $s->{data}, record_get => { type => 'kontakt', id => '0001' }, 'PATCH result is stored' );

  $t->patch_ok( '/data/kontakt/0099' => json => { data => { name => 'X' } } );
  error_is( $t, 404, 'unknown_record', 'PATCH a missing record' );
  $t->patch_ok( '/data/kontakt/0001' => json => { data => { geburtstag => '2023-02-30' } } );
  error_is( $t, 400, 'invalid_data', 'PATCH with a wrong date' );
};

subtest 'PUT /data/{type}/{id}' => sub {
  my $s = firma_and_kontakt();
  my $t = $s->{t};
  $t->put_ok( '/data/firma/acme' => json => { data => { name => 'ACME' } } )
    ->status_is(201)->json_is( '/record/id' => 'acme' )->json_is( '/record/data/name' => 'ACME' );
  same_as_tool( $t, $s->{data}, record_get => { type => 'firma', id => 'acme' }, 'PUT stores the record' );

  $t->put_ok( '/data/firma/acme' => json => { data => { name => 'Other' } } );
  error_is( $t, 409, 'record_exists', 'PUT on an id that exists' );
  is( $s->{data}->call_tool( record_get => { type => 'firma', id => 'acme' } )->{result}{record}{data}{name},
    'ACME', 'the stored record is unchanged' );
};

subtest 'DELETE /data/{type}/{id}' => sub {
  my $s = firma_and_kontakt();
  my $t = $s->{t};
  $s->{data}->call_tool( record_create => { type => 'firma', data => { name => 'ACME' } } );
  $t->delete_ok('/data/firma/0001')->status_is(200)
    ->json_is( '/deleted' => { type => 'firma', id => '0001' } );
  ok( !$s->{data}->call_tool( record_get => { type => 'firma', id => '0001' } )->{ok}, 'record is gone' );

  $t->delete_ok('/data/firma/0001');
  error_is( $t, 404, 'unknown_record', 'DELETE a missing record' );
};

subtest 'POST /data/{type}/query' => sub {
  my $s = firma_and_kontakt();
  my $t = $s->{t};
  $s->{data}->call_tool( record_create => { type => 'firma', data => { name => $_ } } ) for qw( Beta Alpha Gamma );
  $t->post_ok( '/data/firma/query' => json => {
    filter => { name => { ne => 'Gamma' } },
    sort   => [ { field => 'name', dir => 'asc' } ],
  } )->status_is(200)->json_is( '/total' => 2 );
  is_deeply( [ map { $_->{data}{name} } @{ $t->tx->res->json('/records') // [] } ], [qw( Alpha Beta )], 'filtered and sorted' );
  same_as_tool( $t, $s->{data}, record_query => {
    type   => 'firma',
    filter => { name => { ne => 'Gamma' } },
    sort   => [ { field => 'name', dir => 'asc' } ],
  }, 'POST query' );

  $t->post_ok( '/data/firma/query' => json => { filter => { nope => 'x' } } );
  my $error = error_is( $t, 400, 'invalid_filter', 'POST query on an unknown field' );
  ok( ( grep { ( $_->{field} // '' ) eq 'nope' } @{ $error->{details} // [] } ), 'details name the field' );

  $t->post_ok( '/data/nope/query' => json => {} );
  error_is( $t, 404, 'unknown_type', 'POST query on an unknown type' );
};

subtest 'GET /data/{type} with filter, sort, limit, offset' => sub {
  my $s = firma_and_kontakt();
  my $t = $s->{t};
  $s->{data}->call_tool( record_create => { type => 'firma', data => { name => $_ } } ) for qw( Beta Alpha Gamma Delta );

  $t->get_ok('/data/firma')->status_is(200)->json_is( '/total' => 4 );
  same_as_tool( $t, $s->{data}, record_query => { type => 'firma' }, 'GET without parameters' );

  $t->get_ok( '/data/firma' => form => {
    filter => encode_json( { name => { ne => 'Gamma' } } ),
    sort   => encode_json( [ { field => 'name', dir => 'desc' } ] ),
    limit  => 2,
    offset => 1,
  } )->status_is(200)->json_is( '/total' => 3 );
  is_deeply( [ map { $_->{data}{name} } @{ $t->tx->res->json('/records') // [] } ], [qw( Beta Alpha )],
    'filter, sort desc, offset 1, limit 2' );

  $t->get_ok( '/data/firma' => form => { filter => '{"name":' } );
  my $error = error_is( $t, 400, undef, 'GET with a filter that is no JSON' );
  like( $error->{code} // '', qr/\Ainvalid_(?:argument|filter)\z/, 'code invalid_argument or invalid_filter' );
  ok( ( grep { ( $_->{field} // '' ) eq 'filter' } @{ $error->{details} // [] } ), 'details name filter' );

  $t->get_ok( '/data/firma' => form => { sort => 'name' } );
  $error = error_is( $t, 400, undef, 'GET with a sort that is no JSON' );
  ok( ( grep { ( $_->{field} // '' ) eq 'sort' } @{ $error->{details} // [] } ), 'details name sort' );

  $t->get_ok( '/data/firma' => form => { limit => 'abc' } );
  $error = error_is( $t, 400, 'invalid_filter', 'GET with a limit that is no number' );
  ok( ( grep { ( $_->{field} // '' ) eq 'limit' } @{ $error->{details} // [] } ), 'details name limit' );

  $t->get_ok( '/data/firma' => form => { filter => encode_json( { nope => 1 } ) } );
  error_is( $t, 400, 'invalid_filter', 'GET with a filter on an unknown field' );

  $t->get_ok('/data/nope');
  error_is( $t, 404, 'unknown_type', 'GET an unknown type' );
};

subtest 'record ids "query" and "search" are reachable' => sub {
  my $s = rest_app( embedder => 1 );
  my $t = $s->{t};
  $s->{data}->call_tool( type_define => notiz_definition() );
  $s->{data}->call_tool( record_create => { type => 'notiz', data => { title => 'Apfel' } } );
  for my $id (qw( query search )) {
    $t->put_ok( '/data/notiz/'.$id => json => { data => { title => 'Apfel' } } )
      ->status_is(201)->json_is( '/record/id' => $id );
    $t->get_ok( '/data/notiz/'.$id )->status_is(200)->json_is( '/record/id' => $id );
    $t->patch_ok( '/data/notiz/'.$id => json => { data => { title => 'Auto' } } )
      ->status_is(200)->json_is( '/record/id' => $id )->json_is( '/record/data/title' => 'Auto' );
    $t->delete_ok( '/data/notiz/'.$id )->status_is(200)->json_is( '/deleted/id' => $id );
  }
  $t->post_ok( '/data/notiz/query' => json => {} )->status_is(200)->json_is( '/total' => 1 );
  $t->post_ok( '/data/notiz/search' => json => { text => 'obst' } )->status_is(200)
    ->json_is( '/records/0/id' => '0001' );
};

#### Search ###################################################################

subtest 'POST /data/{type}/search' => sub {
  my $s = firma_and_kontakt( embedder => 1 );
  my $t = $s->{t};
  $s->{data}->call_tool( type_define => notiz_definition() );
  $s->{data}->call_tool( record_create => { type => 'notiz', data => { title => $_ } } ) for qw( Apfel Auto );

  $t->post_ok( '/data/notiz/search' => json => { text => 'obst', limit => 1 } )
    ->status_is(200)
    ->json_is( '/records/0/id' => '0001' )
    ->json_is( '/records/0/data/title' => 'Apfel' )
    ->json_has('/records/0/score');
  is( scalar @{ $t->tx->res->json('/records') // [] }, 1, 'limit 1' );

  $t->post_ok( '/data/firma/search' => json => { text => 'obst' } );
  error_is( $t, 400, 'not_searchable', 'search a type without embed' );

  $t->post_ok( '/data/notiz/search' => json => { text => 'kein vektor' } );
  my $error = error_is( $t, 502, 'embedding_failed', 'the embedder fails' );
  unlike( $t->tx->res->body, qr{\Q$s->{dir}\E}, 'no data dir in the 502 body' );

  $t->post_ok( '/data/notiz/search' => json => { text => 'obst', limit => 0 } );
  error_is( $t, 400, 'invalid_filter', 'search with limit 0' );

  $t->post_ok( '/data/notiz/search' => json => {} );
  error_is( $t, 400, 'invalid_argument', 'search without text' );
};

subtest 'no search route without an embedder' => sub {
  my $s = firma_and_kontakt();
  my $t = $s->{t};
  $t->post_ok( '/data/firma/search' => json => { text => 'obst' } );
  error_is( $t, 404, undef, 'POST search without an embedder' );
};

#### Bodies ###################################################################

subtest 'a body that is no JSON object' => sub {
  my $s = firma_and_kontakt();
  my $t = $s->{t};
  my @cases = (
    [ 'no JSON'            => [ { 'Content-Type' => 'application/json' }, '{"data":' ] ],
    [ 'a JSON list'        => [ json => [ { name => 'X' } ] ] ],
    [ 'JSON null'          => [ { 'Content-Type' => 'application/json' }, 'null' ] ],
    [ 'a form body'        => [ form => { name => 'X' } ] ],
    [ 'an empty body'      => [] ],
  );
  for my $case (@cases) {
    my ( $label, $args ) = @$case;
    $t->post_ok( '/data/firma' => @$args );
    error_is( $t, 400, 'invalid_argument', 'POST /data/firma with '.$label );
    $t->patch_ok( '/data/firma/0001' => @$args );
    error_is( $t, 400, 'invalid_argument', 'PATCH with '.$label );
    $t->put_ok( '/types/ort' => @$args );
    error_is( $t, 400, 'invalid_argument', 'PUT /types with '.$label );
  }
  is( $s->{data}->call_tool( record_query => { type => 'firma' } )->{result}{total}, 0, 'nothing was created' );

  $t->post_ok( '/data/firma' => json => { data => { name => 'X' }, color => 'red' } );
  my $error = error_is( $t, 400, 'invalid_argument', 'POST with an unknown key' );
  ok( ( grep { ( $_->{field} // '' ) eq 'color' } @{ $error->{details} // [] } ), 'details name the key' );

  # What the path names, the body cannot change.
  $t->put_ok( '/data/firma/acme' => json => { id => 'other', data => { name => 'X' } } );
  error_is( $t, 400, 'invalid_argument', 'PUT a record with another id in the body' );
  $t->post_ok( '/data/firma' => json => { type => 'kontakt', data => { name => 'X' } } );
  error_is( $t, 400, 'invalid_argument', 'POST with another type in the body' );
  $t->put_ok( '/types/ort' => json => { name => 'anders', fields => { name => { type => 'string' } } } );
  error_is( $t, 400, 'invalid_argument', 'PUT a type with another name in the body' );
  is( $s->{data}->call_tool( record_query => { type => 'firma' } )->{result}{total}, 0, 'no firma record' );
  is( $s->{data}->call_tool( record_query => { type => 'kontakt' } )->{result}{total}, 0, 'no kontakt record' );
  ok( !$s->{data}->call_tool( type_get => { name => 'anders' } )->{ok}, 'no type anders' );
  ok( !$s->{data}->call_tool( type_get => { name => 'ort' } )->{ok}, 'no type ort' );
};

subtest 'unknown route' => sub {
  my $s = rest_app();
  my $t = $s->{t};
  $t->get_ok('/nothing/here');
  error_is( $t, 404, undef, 'GET /nothing/here' );
  $t->get_ok('/');
  error_is( $t, 404, undef, 'GET /' );
};

#### Protected types and a locked schema ######################################

subtest 'protected type: 403 type_protected' => sub {
  my $s = rest_app( protected_types => { firma => { fields => { name => { type => 'string', required => 1 } } } } );
  my $t = $s->{t};
  $t->get_ok('/types/firma')->status_is(200)->json_is( '/type/protected' => Mojo::JSON->true );

  $t->put_ok( '/types/firma' => json => { fields => { name => { type => 'string' } } } );
  error_is( $t, 403, 'type_protected', 'PUT a protected type' );
  $t->delete_ok('/types/firma');
  error_is( $t, 403, 'type_protected', 'DELETE a protected type' );
  ok( $s->{data}->call_tool( type_get => { name => 'firma' } )->{ok}, 'firma still there' );

  $t->post_ok( '/data/firma' => json => { data => { name => 'ACME' } } )->status_is( 201, 'its records stay writable' );
};

subtest 'locked schema: no type_define, no type_delete' => sub {
  my $s = rest_app( schema => 'locked', protected_types => { firma => { fields => { name => { type => 'string' } } } } );
  my $t = $s->{t};
  $t->get_ok('/types')->status_is(200);
  $t->get_ok('/types/firma')->status_is(200);

  # Design, "schema: locked": over the API 403 with code schema_locked (the
  # routes stay, call_tool refuses).
  for my $req ( [ put_ok => '/types/ort', json => { fields => { name => { type => 'string' } } } ], [ delete_ok => '/types/firma' ] ) {
    my ( $method, $url, @rest ) = @$req;
    $t->$method( $url => @rest );
    error_is( $t, 403, 'schema_locked', $method.' '.$url.' on a locked schema' );
  }
  ok( !$s->{data}->call_tool( type_get => { name => 'ort' } )->{ok}, 'ort not created' );
  ok( $s->{data}->call_tool( type_get => { name => 'firma' } )->{ok}, 'firma not deleted' );
};

#### 500: unreadable files and internal errors ################################

{
  # load_type of "boom" dies with a plain error that carries a file path.
  package Local::Backend::Boom;
  use Moo;
  use Carp qw( croak );
  extends 'MCP::Data::Backend::YAML';

  sub load_type {
    my ( $self, $name ) = @_;
    croak 'cannot open /srv/secret-k41/boom/_type.yaml: Permission denied' if $name eq 'boom';
    return $self->SUPER::load_type($name);
  }
}

{
  # type_names dies: type_list fails as a whole, and so does the OpenAPI document.
  package Local::Backend::NoNames;
  use Moo;
  use Carp qw( croak );
  extends 'MCP::Data::Backend::YAML';

  sub type_names { croak 'cannot read /srv/secret-k41/names: Permission denied' }
}

subtest 'unreadable type and record: 500 with the message' => sub {
  my $s = firma_and_kontakt();
  my $t = $s->{t};
  my $dir = $s->{dir};
  $dir->child('broken')->mkpath;
  $dir->child( 'broken', '_type.yaml' )->spew_utf8("fields: [ not: closed\n");
  $dir->child( 'firma', '0009.yaml' )->spew_utf8("name: [ not: closed\n");

  # Requests inside capture_stderr, assertions outside, so a failing
  # assertion's diagnostics are not swallowed.
  my ( undef, $type_tx, $record_tx ) = capture_stderr( sub {
    ( $t->get_ok('/types/broken')->tx, $t->get_ok('/data/firma/0009')->tx );
  } );

  $t->tx($type_tx);
  my $error = error_is( $t, 500, 'unreadable_type', 'GET a broken type' );
  like( $error->{message} // '', qr/broken/, 'message names the type' );
  unlike( $t->tx->res->body, qr{\Q$dir\E}, 'no data dir in the body' );

  $t->tx($record_tx);
  $error = error_is( $t, 500, 'unreadable_record', 'GET a broken record' );
  like( $error->{message} // '', qr/0009/, 'message names the record' );
  unlike( $t->tx->res->body, qr{\Q$dir\E}, 'no data dir in the body' );
};

subtest 'internal error: 500, fixed text, no path' => sub {
  my $s = rest_app( backend_class => 'Local::Backend::Boom' );
  my $t = $s->{t};
  my ( $log ) = capture_stderr( sub {
    $t->get_ok('/types/boom');
  } );
  my $error = error_is( $t, 500, 'internal', 'GET a type whose backend dies' );
  my $body = $t->tx->res->body;
  unlike( $body, qr{/srv/secret-k41}, 'no path of the error in the body' );
  unlike( $body, qr{\Q$s->{dir}\E}, 'no data dir in the body' );
  unlike( $body, qr{\.pm\b|line \d+}, 'no source file or line in the body' );
  like( $log, qr{/srv/secret-k41}, 'the full text goes to stderr' );
};

subtest 'an error outside the tools: 500 JSON, no path, no stack' => sub {
  my $s = rest_app( backend_class => 'Local::Backend::NoNames', openapi => 1 );
  my $t = $s->{t};
  # MCP::Data::OpenAPI->document croaks when type_list fails as a whole: on
  # /openapi.json the REST layer itself meets an exception.
  my ( undef, $types_tx, $openapi_tx ) = capture_stderr( sub {
    ( $t->get_ok('/types')->tx, $t->get_ok('/openapi.json')->tx );
  } );

  $t->tx($types_tx);
  error_is( $t, 500, 'internal', 'GET /types when type_names dies' );
  unlike( $t->tx->res->body, qr{/srv/secret-k41|\.pm\b|line \d+}, 'GET /types: no path in the body' );

  $t->tx($openapi_tx);
  my $body = $t->tx->res->body;
  error_is( $t, 500, 'internal', 'GET /openapi.json when type_names dies' );
  unlike( $body, qr{/srv/secret-k41}, 'no path of the error in the body' );
  unlike( $body, qr{\.pm\b|line \d+}, 'no source file or line in the body' );
  unlike( $body, qr{\Q$FindBin::Bin\E|\Q${\ path($FindBin::Bin)->parent }\E/lib}, 'no path of the program in the body' );
  unlike( $body, qr{<html}i, 'no HTML exception page' );
};

done_testing;
