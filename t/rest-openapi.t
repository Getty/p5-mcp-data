use strict;
use warnings;
use Test::More;
use FindBin;
use lib $FindBin::Bin.'/lib';

use MCP::Data::TestHelper qw( firma_definition );
use MCP::Data::TestREST qw( basic_header error_is notiz_definition rest_app );

# The routes /openapi.json and /docs (plan docs/superpowers/plans/2026-12-10-config-and-rest-api.md,
# Aufgabe 5, k42; design docs/superpowers/specs/2026-12-10-config-and-rest-api-design.md,
# "OpenAPI"; Swagger UI pin and SRI from docs/research/rest-api.md §3.1). The document
# itself is t/openapi.t; here: served as JSON, built per request from the live types,
# its security schemes follow the configured credentials, /docs only when switched on.

delete $ENV{MOJO_MCP_VERSION};

my $VALIDATOR = eval { require OpenAPI::Modern; require JSON::Schema::Modern::Document::OpenAPI; 1 };

my $CDN        = 'https://cdn.jsdelivr.net/npm/swagger-ui-dist@5.36.0/';
my $CSS_SRI    = 'sha384-z/AtSaOHGn5MJ5auAHXUypohywlIWLBZo1jeGmhdpVIbCnFhxAH92cwdV41oyINc';
my $BUNDLE_SRI = 'sha384-fUpRgC19yPykTqzdrUbdAg8NTiu16NEKf9U12J+IJWCg8/1mEI8f2+PEIz60Wyd+';

my $KEY = 'k-OpenapiSecret-4Rt6';
my $PW  = 'p-OpenapiSecret-8Gh2';

sub valid_document {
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

subtest 'GET /openapi.json' => sub {
  my $s = rest_app( embedder => 1 );
  my $t = $s->{t};
  $s->{data}->call_tool( type_define => $_ ) for firma_definition(), notiz_definition();

  $t->get_ok('/openapi.json')->status_is(200)
    ->content_type_like(qr{\Aapplication/json})
    ->json_is( '/openapi' => '3.1.0' )
    ->json_has('/paths/~1types')
    ->json_has('/paths/~1data~1firma')
    ->json_has('/paths/~1data~1notiz~1search')
    ->json_hasnt('/paths/~1data~1firma~1search')
    ->json_has('/components/schemas/firma')
    ->json_is( '/components/schemas/firma/required' => ['name'] )
    ->json_hasnt('/components/securitySchemes');
  my $doc = $t->tx->res->json;
  ok( ref $doc eq 'HASH', 'body is a JSON object' );
  valid_document( $doc, 'valid OpenAPI 3.1 document' );
};

subtest 'the document follows the types' => sub {
  my $s = rest_app();
  my $t = $s->{t};
  $t->get_ok('/openapi.json')->status_is(200)->json_hasnt('/paths/~1data~1ort');

  $t->put_ok( '/types/ort' => json => { fields => { name => { type => 'string', required => Mojo::JSON->true } } } )->status_is(200);
  $t->get_ok('/openapi.json')->status_is(200)
    ->json_has('/paths/~1data~1ort')
    ->json_has('/paths/~1data~1ort~1{id}')
    ->json_is( '/components/schemas/ort/required' => ['name'] );

  $t->put_ok( '/types/ort' => json => { fields => { name => { type => 'string' }, plz => { type => 'string', required => Mojo::JSON->true } } } )
    ->status_is(200);
  $t->get_ok('/openapi.json')->json_is( '/components/schemas/ort/required' => ['plz'] );

  $t->delete_ok('/types/ort')->status_is(200);
  $t->get_ok('/openapi.json')->status_is(200)
    ->json_hasnt('/paths/~1data~1ort')
    ->json_hasnt('/components/schemas/ort');
};

subtest 'locked schema: no PUT or DELETE on /types/{name} in the document' => sub {
  my $s = rest_app( schema => 'locked' );
  my $t = $s->{t};
  $t->get_ok('/openapi.json')->status_is(200)
    ->json_has('/paths/~1types~1{name}/get')
    ->json_hasnt('/paths/~1types~1{name}/put')
    ->json_hasnt('/paths/~1types~1{name}/delete');
};

subtest 'security schemes follow the configured credentials' => sub {
  my %cases = (
    keys  => [ { keys  => [ { name => 'k', key => $KEY, access => 'read' } ] },     [qw( api_key bearer )] ],
    users => [ { users => [ { name => 'u', password => $PW, access => 'read' } ] }, [qw( basic )] ],
    both  => [ {
      keys  => [ { name => 'k', key => $KEY, access => 'read' } ],
      users => [ { name => 'u', password => $PW, access => 'read' } ],
    }, [qw( api_key basic bearer )] ],
  );
  for my $case ( sort keys %cases ) {
    my ( $auth, $schemes ) = @{ $cases{$case} };
    my $t = rest_app( auth => $auth )->{t};
    my $h = $auth->{keys} ? { 'X-API-Key' => $KEY } : { Authorization => basic_header( u => $PW ) };
    $t->get_ok( '/openapi.json' => $h )->status_is( 200, $case.': 200' );
    is_deeply( [ sort keys %{ $t->tx->res->json('/components/securitySchemes') // {} } ], $schemes, $case.': schemes' );
    my $body = $t->tx->res->body;
    unlike( $body, qr/\Q$KEY\E|\Q$PW\E/, $case.': no secret in the document' );

    $t->get_ok('/openapi.json');
    error_is( $t, 401, undef, $case.': /openapi.json needs credentials' );
  }
};

subtest 'openapi off: no /openapi.json' => sub {
  my $t = rest_app( openapi => 0 )->{t};
  $t->get_ok('/openapi.json');
  error_is( $t, 404, undef, 'GET /openapi.json with openapi off' );
  $t->get_ok('/types')->status_is( 200, 'the data routes stay' );
};

subtest '/docs only when swagger_ui is on' => sub {
  my $off = rest_app()->{t};
  $off->get_ok('/docs');
  error_is( $off, 404, undef, 'GET /docs by default' );

  my $off2 = rest_app( swagger_ui => 0 )->{t};
  $off2->get_ok('/docs');
  error_is( $off2, 404, undef, 'GET /docs with swagger_ui off' );

  my $on = rest_app( swagger_ui => 1 )->{t};
  $on->get_ok('/docs')->status_is(200)->content_type_like(qr{\Atext/html});
  my $html = $on->tx->res->body;
  like( $html, qr/swagger-ui-dist\@5\.36\.0/, 'pinned to swagger-ui-dist@5.36.0' );
  like( $html, qr{\Q${CDN}swagger-ui.css\E}, 'css from jsDelivr' );
  like( $html, qr{\Q${CDN}swagger-ui-bundle.js\E}, 'bundle from jsDelivr' );
  like( $html, qr{integrity="\Q$CSS_SRI\E"}, 'SRI of swagger-ui.css' );
  like( $html, qr{integrity="\Q$BUNDLE_SRI\E"}, 'SRI of swagger-ui-bundle.js' );
  my @tags = $html =~ m{(<(?:link|script)\b[^>]*swagger-ui-dist[^>]*>)}g;
  is( scalar @tags, 2, 'two tags load from the CDN' );
  like( $_, qr/crossorigin="anonymous"/, 'crossorigin="anonymous" on '.( $_ =~ /(swagger-ui[\w.-]*)/ )[0] ) for @tags;
  like( $_, qr/integrity="sha384-/, 'integrity on '.( $_ =~ /(swagger-ui[\w.-]*)/ )[0] ) for @tags;
  like( $html, qr{openapi\.json}, 'loads /openapi.json' );
  unlike( $html, qr{unpkg\.com|swagger-ui-dist\@(?!5\.36\.0)}, 'no other CDN, no other version' );
};

subtest '/docs needs credentials' => sub {
  my $t = rest_app( swagger_ui => 1, auth => { users => [ { name => 'u', password => $PW, access => 'read' } ] } )->{t};
  $t->get_ok('/docs');
  error_is( $t, 401, undef, 'GET /docs without credentials' );
  $t->get_ok( '/docs' => { Authorization => basic_header( u => $PW ) } )->status_is(200);
};

done_testing;
