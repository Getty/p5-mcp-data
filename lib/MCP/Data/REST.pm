package MCP::Data::REST;
# ABSTRACT: REST API over an MCP::Data, a Mojolicious application

use Mojo::Base 'Mojolicious';
use Carp qw( croak );
use Digest::SHA qw( sha256 );
use Encode qw( encode );
use JSON::MaybeXS qw( JSON );
use Mojo::Util qw( b64_decode secure_compare );
use Scalar::Util qw( blessed );
use MCP::Data::OpenAPI;

our $VERSION = '0.001';

=synopsis

  use MCP::Data;
  use MCP::Data::Backend::YAML;
  use MCP::Data::REST;
  use Mojo::Server::Daemon;

  my $data = MCP::Data->new( backend => MCP::Data::Backend::YAML->new( dir => './data' ) );
  my $app  = MCP::Data::REST->new(
    data       => $data,
    auth       => {
      keys  => [ { name => 'reporting', key => $ENV{MCP_DATA_KEY}, access => 'read' } ],
      users => [ { name => 'frank', password => $ENV{MCP_DATA_PW}, access => 'write' } ],
    },
    openapi    => 1,
    swagger_ui => 0,
  );
  Mojo::Server::Daemon->new( app => $app, listen => ['http://127.0.0.1:3000'] )->run;

Most people do not write this code: L<mcp-data-api> does it from a configuration file.

=description

A L<Mojolicious> application that serves the tools of an L<MCP::Data> as a REST API,
one JSON document per response. Every route calls L<MCP::Data/call_tool> with the
arguments the MCP tool would get, so the same checks run and the same error codes come
back; this class checks nothing of the data itself.

  Method and path               Tool            Success
  ---------------------------   -------------   -------
  GET    /types                 type_list       200
  GET    /types/{name}          type_get        200
  PUT    /types/{name}          type_define     200
  DELETE /types/{name}          type_delete     200
  GET    /data/{type}           record_query    200
  POST   /data/{type}/query     record_query    200
  POST   /data/{type}           record_create   201
  GET    /data/{type}/{id}      record_get      200
  PATCH  /data/{type}/{id}      record_update   200
  PUT    /data/{type}/{id}      record_create   201
  DELETE /data/{type}/{id}      record_delete   200
  POST   /data/{type}/search    record_search   200
  GET    /openapi.json          -               200   with openapi
  GET    /docs                  -               200   with swagger_ui

A request body is a JSON object with the tool's arguments, without those the path
carries: C<POST /data/contact> takes C<< { "data": {...}, "id": "..." } >>, C<PATCH> and
C<PUT> on a record take C<< { "data": {...} } >>, C<PUT /types/{name}> takes C<fields>,
C<description> and C<embed>, C<POST .../query> takes C<filter>, C<sort>, C<limit> and
C<offset>, C<POST .../search> takes C<text>, C<limit> and C<filter>. An empty body counts
as C<{}>. A body needs C<Content-Type: application/json> (with parameters such as
C<charset>); with another type, a form or C<text/plain> that a page on another site can
send without asking, it is C<invalid_argument>. A body that is no JSON object, and a body
that names an argument the path carries, are C<invalid_argument>. A request with
C<?_method=...> is C<invalid_argument> too: Mojolicious would run a C<POST> as the method
named there. C<GET /data/{type}> takes C<filter> and C<sort> as JSON
text and C<limit> and C<offset> in the query string; C<filter> or C<sort> that is no JSON
text is C<invalid_argument>, any other query parameter goes to the tool, which refuses
it.

The routes are told apart by method, so the record ids C<query> and C<search> stay
reachable: C<GET>, C<PATCH>, C<PUT> and C<DELETE> on C</data/{type}/query> are the
record C<query>; only C<POST> there runs a query. C<POST /data/{type}/search> exists only
when the L</data> offers C<record_search>.

=head2 Responses

On success the body is the tool's result as it is. On failure it is

  { "error": { "code": "unknown_type", "message": "no such type \"x\"", "details": [] } }

with the status by code:

  400   invalid_*, dangling_ref, not_searchable
  401   unauthorized: no valid credentials
  403   access_denied, schema_locked, type_protected
  404   unknown_type, unknown_record, not_found (no such route)
  409   record_exists, type_not_empty, type_referenced, type_incompatible
  413   request_too_large: the request is over the size limit, 16 MiB
  502   embedding_failed
  500   unreadable_type, unreadable_record, internal and any other code

C<internal> has a fixed message; its full text goes to stderr, never to the client. An
exception in this class itself is handled the same way.

=head2 Authentication

With L</auth> empty every request is allowed with write access; L<mcp-data-api> then
listens only on a loopback address, and a request is served only when its C<Host> header
names C<localhost>, an address of C<127.0.0.0/8> or C<[::1]>, so that a page cannot reach
the server through DNS rebinding; any other C<Host> is C<403> C<access_denied>. Otherwise each request needs one of:

  Authorization: Bearer <key>      a key of auth.keys
  X-API-Key: <key>                 a key of auth.keys
  Authorization: Basic ...         a user and password of auth.users

The scheme name is matched without regard to case. An C<Authorization> header wins over
C<X-API-Key>. Secrets are compared as SHA-256 digests with
L<Mojo::Util/secure_compare>, so neither the time nor the length gives them away.
Without valid credentials the answer is C<401> with code C<unauthorized> and one
C<WWW-Authenticate> header per kind configured: C<Bearer realm="mcp-data"> for keys
(with C<error="invalid_token"> when a token was sent), C<Basic realm="mcp-data",
charset="UTF-8"> for users. Access C<read> allows C<GET> and C<POST> on C<query> and
C<search>; any other request is C<403> C<access_denied>. C</openapi.json> and C</docs>
need the same credentials as the data. An unknown route is C<404> without asking for credentials.

=head2 Access log

One line per request on stderr:

  mcp-data-api: GET /data/contact/0001 200 reporting

method, path (URL-encoded, without the query string), status and the name of the key or
user, C<-> without one. Never a secret.

=cut

has 'data';

=attr data

Required. The L<MCP::Data> to serve; C<new> croaks without an object that can
C<call_tool> and C<tool_specs>.

=cut

has auth => sub { {} };

=attr auth

Optional, default none. A hash with C<keys>, a list of
C<< { name, key, access } >>, and C<users>, a list of C<< { name, password, access } >>,
C<access> C<read> or C<write>; the form L<MCP::Data::Config/api> gives. C<new> croaks on
another form. The secrets are hashed when the application is built.

=cut

has openapi => 1;

=attr openapi

Optional, default 1. Serves C<GET /openapi.json>, the document of
L<MCP::Data::OpenAPI/document>, built for each request from the current types, with the
configured authentication and the base URL of the request as its server.

=cut

has swagger_ui => 0;

=attr swagger_ui

Optional, default 0. Serves C<GET /docs>, a Swagger UI page that loads
C<swagger-ui-dist> 5.36.0 from jsDelivr with Subresource Integrity and shows
C</openapi.json>; it needs L</openapi>, or C<new> croaks. The browser needs access to
jsDelivr.

=cut

has _credentials => sub { {} };

has _json => sub { JSON->new->utf8(1)->canonical(1)->convert_blessed(1) };

# For JSON text that is characters already, such as a decoded query parameter.
has _json_text => sub { JSON->new->canonical(1) };

sub openapi_class { 'MCP::Data::OpenAPI' }

=method openapi_class

Returns C<MCP::Data::OpenAPI>, the class whose C<document> C</openapi.json> serves. A
subclass overrides it.

=cut

use constant REALM => 'mcp-data';

# Swagger UI from jsDelivr, pinned, with the SRI values of
# docs/research/rest-api.md §3.1.
use constant {
  SWAGGER_BASE => 'https://cdn.jsdelivr.net/npm/swagger-ui-dist@5.36.0/',
  SWAGGER_CSS  => 'sha384-z/AtSaOHGn5MJ5auAHXUypohywlIWLBZo1jeGmhdpVIbCnFhxAH92cwdV41oyINc',
  SWAGGER_JS   => 'sha384-fUpRgC19yPykTqzdrUbdAg8NTiu16NEKf9U12J+IJWCg8/1mEI8f2+PEIz60Wyd+',
};

# Error code => HTTP status (design, "REST-API"); every other code is 500.
my %STATUS = (
  dangling_ref      => 400,
  not_searchable    => 400,
  unauthorized      => 401,
  access_denied     => 403,
  schema_locked     => 403,
  type_protected    => 403,
  unknown_type      => 404,
  unknown_record    => 404,
  not_found         => 404,
  request_too_large => 413,
  record_exists     => 409,
  type_not_empty    => 409,
  type_referenced   => 409,
  type_incompatible => 409,
  embedding_failed  => 502,
);

# The tools a read key may call.
my %READ_TOOL = map { $_ => 1 } qw( type_list type_get record_get record_query record_search );

sub startup {
  my ( $self ) = @_;
  my $data = $self->data;
  croak __PACKAGE__.'->new needs data, an MCP::Data'
    unless blessed $data && $data->can('call_tool') && $data->can('tool_specs');
  croak __PACKAGE__.'->new swagger_ui needs openapi' if $self->swagger_ui && !$self->openapi;
  $self->_credentials( $self->_hash_credentials( $self->auth ) );

  # Nothing but the routes below: no static files (Mojolicious serves its own
  # favicon.ico and mojo/ files otherwise), no templates, no HTML error pages.
  $self->static->paths( [] );
  $self->static->classes( [] );
  $self->static->extra( {} );
  $self->renderer->paths( [] );
  $self->renderer->classes( [] );
  $self->log->level('info') unless $ENV{MOJO_LOG_LEVEL};
  # Every callback reaches the application through its controller, so none
  # holds $self: no reference cycle between the application and its routes.
  $self->helper( 'reply.exception' => sub { my ( $c, $err ) = @_; $c->app->_exception( $c, $err ) } );
  $self->helper( 'reply.not_found' => sub {
    my ( $c ) = @_;
    $c->app->_error( $c, { code => 'not_found', message => 'no such route', details => [] } );
  } );
  $self->hook( before_routes  => sub { my ( $c ) = @_; $c->app->_check_request($c) } );
  $self->hook( after_dispatch => sub { my ( $c ) = @_; $c->app->_access_log($c) } );

  my $r    = $self->routes->under( '/' => sub { my ( $c ) = @_; $c->app->_authenticate($c) } );
  my %tool = map { $_->{name} => 1 } $data->tool_specs;
  my $call = sub {
    my ( @how ) = @_;
    return ( cb => sub { my ( $c ) = @_; $c->app->_call( $c, @how ) } );
  };

  $r->get('/types')->to( $call->( 'type_list', 200 ) );
  $r->get('/types/#name')->to( $call->( 'type_get', 200, ['name'] ) );
  $r->put('/types/#name')->to( $call->( 'type_define', 200, ['name'], 'body' ) );
  $r->delete('/types/#name')->to( $call->( 'type_delete', 200, ['name'] ) );

  # POST .../query and .../search before .../{id}: they differ by method, so
  # the record ids query and search stay reachable with GET, PATCH, PUT, DELETE.
  $r->get('/data/#type')->to( $call->( 'record_query', 200, ['type'], 'query' ) );
  $r->post('/data/#type/query')->to( $call->( 'record_query', 200, ['type'], 'body' ) );
  $r->post('/data/#type/search')->to( $call->( 'record_search', 200, ['type'], 'body' ) )
    if $tool{record_search};
  $r->post('/data/#type')->to( $call->( 'record_create', 201, ['type'], 'body' ) );
  $r->get('/data/#type/#id')->to( $call->( 'record_get', 200, [qw( type id )] ) );
  $r->patch('/data/#type/#id')->to( $call->( 'record_update', 200, [qw( type id )], 'body' ) );
  $r->put('/data/#type/#id')->to( $call->( 'record_create', 201, [qw( type id )], 'body' ) );
  $r->delete('/data/#type/#id')->to( $call->( 'record_delete', 200, [qw( type id )] ) );

  $r->get('/openapi.json')->to( cb => sub { my ( $c ) = @_; $c->app->_openapi($c) } ) if $self->openapi;
  $r->get('/docs')->to( cb => sub { my ( $c ) = @_; $c->app->_docs($c) } ) if $self->swagger_ui;
  return;
}

#### Before the routes

# A request over a size limit, and the method override of Mojolicious
# (POST ?_method=DELETE), are answered before any route: a browser on another
# site could otherwise send a DELETE as a simple POST (CSRF).
sub _check_request {
  my ( $self, $c ) = @_;
  my $req = $c->req;
  if ( $req->is_limit_exceeded ) {
    my $max = $req->max_message_size;
    return $self->_error( $c, {
      code    => 'request_too_large',
      message => 'request too large'.( $max ? ', the limit for a whole request is '.$max.' bytes' : '' ),
      details => [],
    } );
  }
  return $self->_invalid( $c,
    { field => '_method', reason => 'method override is not supported, send the method itself' } )
    if defined $req->url->query->param('_method');
  return;
}

#### Authentication

sub is_loopback_host {
  my ( $self, $host ) = @_;
  return 0 unless defined $host && !ref $host;
  $host = lc $host;
  return $host eq 'localhost' || $host eq '[::1]' || $host eq '::1'
    || $host =~ /\A127(?:\.(?:25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])){3}\z/ ? 1 : 0;
}

=method is_loopback_host

  my $yes = MCP::Data::REST->is_loopback_host('127.0.0.1');

Returns 1 for C<localhost>, an address of C<127.0.0.0/8> and C<::1> (also as
C<[::1]>), without a port, else 0. Without L</auth> only requests whose C<Host> names
such a host are served; L<mcp-data-api> asks it for the listen address.

=cut

# The host of a Host header, without its port.
sub _host_of {
  my ( $self, $header ) = @_;
  return unless defined $header;
  my ($host) = $header =~ /\A\s*(\[[^\]]*\]|[^:\s]+)(?::[0-9]*)?\s*\z/;
  return $host;
}

# { keys => [ { name, access, digest } ], users => [ { name, access, digest } ] };
# the digest of a user covers name and password.
sub _hash_credentials {
  my ( $self, $auth ) = @_;
  croak __PACKAGE__.'->new auth must be a hash with keys and users' unless ref $auth eq 'HASH';
  my %hashed;
  for my $kind (qw( keys users )) {
    my $list   = $auth->{$kind} // [];
    my $secret = $kind eq 'keys' ? 'key' : 'password';
    croak __PACKAGE__.'->new auth.'.$kind.' must be a list' unless ref $list eq 'ARRAY';
    $hashed{$kind} = [
      map {
        croak __PACKAGE__.'->new auth.'.$kind.' entries need name, '.$secret.' and access read or write'
          unless ref $_ eq 'HASH' && $self->_is_text( $_->{name} ) && $self->_is_text( $_->{$secret} )
          && defined $_->{access} && $_->{access} =~ /\A(?:read|write)\z/;
        {
          name   => $_->{name},
          access => $_->{access},
          digest => $kind eq 'keys' ? $self->_digest( $_->{key} ) : $self->_digest( $_->{name}.':'.$_->{password} ),
        }
      } @$list
    ];
  }
  return \%hashed;
}

sub _is_text {
  my ( $self, $value ) = @_;
  return defined $value && !ref $value && length $value ? 1 : 0;
}

# Header values are bytes; a secret from the configuration may be characters.
sub _digest {
  my ( $self, $value ) = @_;
  return sha256( utf8::is_utf8($value) ? encode( 'UTF-8', $value ) : $value );
}

# The entry whose digest matches, or undef. Every entry is compared.
sub _match {
  my ( $self, $list, $given ) = @_;
  my $digest = $self->_digest($given);
  my $found;
  for my $entry (@$list) {
    $found //= $entry if secure_compare( $digest, $entry->{digest} );
  }
  return $found;
}

sub _authenticate {
  my ( $self, $c ) = @_;
  my $creds = $self->_credentials;
  unless ( @{ $creds->{keys} } || @{ $creds->{users} } ) {
    # Without credentials the server is for this machine only. A Host that is no
    # loopback name means a page reached it by DNS rebinding.
    unless ( $self->is_loopback_host( $self->_host_of( $c->req->headers->host ) ) ) {
      $self->_error( $c, {
        code    => 'access_denied',
        message => 'without credentials configured only requests to localhost, 127.0.0.1 or [::1] are served',
        details => [],
      } );
      return;
    }
    $c->stash( 'mcp_data.access' => 'write' );
    return 1;
  }
  my $headers = $c->req->headers;
  my ( $scheme, $value );
  if ( defined( my $auth = $headers->authorization ) ) {
    ( $scheme, $value ) = $auth =~ /\A\s*(\S+)\s+(\S+)\s*\z/ ? ( lc $1, $2 ) : ( 'malformed', undef );
  }
  elsif ( defined( my $key = $headers->header('X-API-Key') ) ) {
    ( $scheme, $value ) = ( 'bearer', $key );
  }

  my $entry = !defined $value ? undef
    : $scheme eq 'bearer' ? $self->_match( $creds->{keys}, $value )
    : $scheme eq 'basic' ? $self->_basic( $creds->{users}, $value )
    : undef;
  if ($entry) {
    $c->stash( 'mcp_data.access' => $entry->{access}, 'mcp_data.who' => $entry->{name} );
    return 1;
  }

  my $res = $c->res->headers;
  $res->add( 'WWW-Authenticate' => 'Bearer realm="'.REALM.'"'
    .( defined $scheme && $scheme eq 'bearer' ? ', error="invalid_token"' : '' ) ) if @{ $creds->{keys} };
  $res->add( 'WWW-Authenticate' => 'Basic realm="'.REALM.'", charset="UTF-8"' ) if @{ $creds->{users} };
  $self->_error( $c, { code => 'unauthorized', message => 'no valid credentials', details => [] } );
  return;
}

# user:password, the password after the first colon (RFC 7617 §2).
sub _basic {
  my ( $self, $users, $value ) = @_;
  my $pair = b64_decode($value);
  return unless defined $pair && $pair =~ /:/;
  return $self->_match( $users, $pair );
}

#### Calling a tool

# Runs a tool with the arguments of the path, plus those of the body or the
# query, and renders its outcome.
sub _call {
  my ( $self, $c, $tool, $status, $from_path, $from ) = @_;
  return $self->_error( $c, {
    code    => 'access_denied',
    message => 'read access only, '.$tool.' needs write access',
    details => [],
  } ) unless $READ_TOOL{$tool} || $c->stash('mcp_data.access') eq 'write';

  my %path = map { $_ => $c->stash($_) } @{ $from_path // [] };
  my ( $args, $problem ) = !$from ? ( {} )
    : $from eq 'body' ? $self->_body_args($c)
    : $self->_query_args($c);
  return $self->_error( $c, $problem ) if $problem;
  my @twice = sort grep { exists $args->{$_} } keys %path;
  return $self->_invalid( $c, map { { field => $_, reason => 'comes from the path, leave it out' } } @twice )
    if @twice;

  my $res = $self->data->call_tool( $tool => { %$args, %path } );
  return $self->_render( $c, $status, $res->{result} ) if $res->{ok};
  return $self->_error( $c, $res->{error} );
}

sub _body_args {
  my ( $self, $c ) = @_;
  my $body = $c->req->body;
  return {} unless length $body || $c->req->content->is_multipart;
  # Only JSON: a form or text/plain body is what a page on another site can
  # send without asking (CSRF).
  my $type = $c->req->headers->content_type // '';
  return ( undef, $self->_invalid_error( { field => 'content_type', reason => 'must be application/json' } ) )
    unless $type =~ m{\A\s*application/json\s*(?:;.*)?\z}is;
  my $args = eval { $self->_json->decode($body) };
  return $args if ref $args eq 'HASH';
  return ( undef, $self->_invalid_error( { field => 'body', reason => 'must be a JSON object' } ) );
}

# filter and sort come as JSON text; every other parameter goes as it is.
sub _query_args {
  my ( $self, $c ) = @_;
  my $params = $c->req->query_params->to_hash;
  my @details;
  for my $name ( grep { exists $params->{$_} } qw( filter sort ) ) {
    my $value = ref $params->{$name} ? undef : eval { $self->_json_text->decode( $params->{$name} ) };
    if ( ref $value ) { $params->{$name} = $value }
    else { push @details, { field => $name, reason => 'must be JSON text of an '.( $name eq 'sort' ? 'array' : 'object' ) } }
  }
  return ( undef, $self->_invalid_error(@details) ) if @details;
  return $params;
}

sub _invalid_error {
  my ( $self, @details ) = @_;
  return {
    code    => 'invalid_argument',
    message => join( '; ', map { $_->{field}.': '.$_->{reason} } @details ),
    details => \@details,
  };
}

sub _invalid {
  my ( $self, $c, @details ) = @_;
  return $self->_error( $c, $self->_invalid_error(@details) );
}

sub _render {
  my ( $self, $c, $status, $body ) = @_;
  $c->res->headers->content_type('application/json');
  return $c->render( data => $self->_json->encode($body), status => $status );
}

sub _error {
  my ( $self, $c, $error ) = @_;
  my $code   = $error->{code};
  my $status = $STATUS{$code} // ( $code =~ /\Ainvalid_/ ? 400 : 500 );
  return $self->_render( $c, $status, { error => $error } );
}

# An exception in a route: the client gets the fixed text of internal, the
# full text, which may carry a path, goes to stderr only.
sub _exception {
  my ( $self, $c, $err ) = @_;
  my $text = ''.$err;
  $text .= "\n" unless $text =~ /\n\z/;
  print STDERR 'mcp-data-api: '.$c->req->method.' request failed: '.$text;
  return $self->_error( $c, {
    code    => 'internal',
    message => 'internal error, the server log has the details',
    details => [],
  } );
}

sub _access_log {
  my ( $self, $c ) = @_;
  my $req = $c->req;
  print STDERR 'mcp-data-api: '.join( ' ',
    $req->method,
    $req->url->path->to_string,
    $c->res->code // '-',
    $c->stash('mcp_data.who') // '-',
  )."\n";
  return;
}

#### OpenAPI and Swagger UI

sub _openapi {
  my ( $self, $c ) = @_;
  my $creds = $self->_credentials;
  my $doc   = $self->openapi_class->document(
    data       => $self->data,
    auth       => {
      @{ $creds->{keys} }  ? ( bearer => 1, api_key_header => 1 ) : (),
      @{ $creds->{users} } ? ( basic  => 1 ) : (),
    },
    server_url => $c->req->url->to_abs->base->to_string =~ s{/\z}{}r,
  );
  return $self->_render( $c, 200, $doc );
}

sub _docs {
  my ( $self, $c ) = @_;
  my $url = $c->url_for('/openapi.json');
  my $html = <<'HTML';
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>MCP::Data REST API</title>
<link rel="stylesheet" href="%BASE%swagger-ui.css" integrity="%CSS%" crossorigin="anonymous">
</head>
<body>
<div id="swagger-ui"></div>
<script src="%BASE%swagger-ui-bundle.js" integrity="%JS%" crossorigin="anonymous"></script>
<script>
window.onload = function () {
  window.ui = SwaggerUIBundle({ url: "%URL%", dom_id: "#swagger-ui" });
};
</script>
</body>
</html>
HTML
  my %fill = ( BASE => SWAGGER_BASE, CSS => SWAGGER_CSS, JS => SWAGGER_JS, URL => $url );
  $html =~ s/%([A-Z]+)%/$fill{$1}/g;
  $c->res->headers->content_type('text/html; charset=utf-8');
  return $c->render( data => $html, status => 200 );
}

=seealso

L<mcp-data-api>, L<MCP::Data>, L<MCP::Data::OpenAPI>, L<MCP::Data::Config>, L<Mojolicious>

=cut

1;
