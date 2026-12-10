package MCP::Data::TestREST;
# Shared helpers for the t/rest-*.t tests: an MCP::Data::REST app on a YAML
# backend in a temporary directory, driven by Test::Mojo, and assertions on
# the error form of the REST API (design docs/superpowers/specs/
# 2026-12-10-config-and-rest-api-design.md, "REST-API").
use strict;
use warnings;
use Exporter qw( import );
use Mojo::Util qw( b64_encode );
use Path::Tiny qw( tempdir );
use Test::Mojo;
use Test::More;

use MCP::Data;
use MCP::Data::Backend::YAML;
use MCP::Data::REST;
use MCP::Data::Test::FakeEmbedder;

our @EXPORT_OK = qw(
  basic_header
  error_is
  notiz_definition
  rest_app
  VECTORS
);

# Texts as MCP::Data::Search->text_for builds them for notiz (embed: [title]).
use constant VECTORS => {
  'title: Apfel' => [ 1, 0, 0 ],
  'title: Auto'  => [ 0, 0, 1 ],
  'obst'         => [ 1, 0, 0 ],
};

sub notiz_definition {
  return {
    name   => 'notiz',
    fields => { title => { type => 'string', required => Mojo::JSON->true } },
    embed  => ['title'],
  };
}

# { t => Test::Mojo, data => MCP::Data, dir => Path::Tiny, app => MCP::Data::REST }.
# Options: auth, openapi, swagger_ui (passed to MCP::Data::REST when given),
# embedder (true: a FakeEmbedder with VECTORS), schema, protected_types,
# backend_class (a subclass of MCP::Data::Backend::YAML).
# Each temporary directory lives until the test ends, also when a test keeps
# only the Test::Mojo of rest_app.
my @KEEP;

sub rest_app {
  my ( %arg ) = @_;
  my $dir     = tempdir;
  push @KEEP, $dir;
  my $class   = $arg{backend_class} // 'MCP::Data::Backend::YAML';
  my $backend = $class->new( dir => "$dir" );
  my $data    = MCP::Data->new(
    backend => $backend,
    $arg{embedder} ? ( embedder => MCP::Data::Test::FakeEmbedder->new( vectors => VECTORS ) ) : (),
    defined $arg{schema}          ? ( schema          => $arg{schema} )          : (),
    defined $arg{protected_types} ? ( protected_types => $arg{protected_types} ) : (),
  );
  my $app = MCP::Data::REST->new(
    data => $data,
    map { exists $arg{$_} ? ( $_ => $arg{$_} ) : () } qw( auth openapi swagger_ui ),
  );
  return {
    t    => Test::Mojo->new($app),
    app  => $app,
    data => $data,
    dir  => $dir,
  };
}

# Asserts the status and the error body { error: { code, message, details } }
# with details a list; $code undef only checks that code is a non-empty text.
sub error_is {
  my ( $t, $status, $code, $label ) = @_;
  local $Test::Builder::Level = $Test::Builder::Level + 1;
  my $res = $t->tx->res;
  is( $res->code, $status, $label.': status '.$status )
    or diag( 'body: '.( $res->body // '' ) );
  like( $res->headers->content_type // '', qr{\Aapplication/json}, $label.': JSON body' );
  my $error = ( $res->json // {} );
  $error = ref $error eq 'HASH' ? $error->{error} : undef;
  ok( ref $error eq 'HASH', $label.': body has an error object' )
    or return diag( 'body: '.( $res->body // '' ) );
  if ( defined $code ) {
    is( $error->{code}, $code, $label.': code '.$code );
  }
  else {
    ok( defined $error->{code} && !ref $error->{code} && length $error->{code}, $label.': code is a text' );
  }
  ok( defined $error->{message} && !ref $error->{message}, $label.': message is a text' );
  is( ref $error->{details}, 'ARRAY', $label.': details is a list' );
  return $error;
}

sub basic_header {
  my ( $user, $password ) = @_;
  return 'Basic '.b64_encode( $user.':'.$password, '' );
}

1;
