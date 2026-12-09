package MCP::Data::TestHelper;

# Shared helpers for the t/tools-*.t tests: an MCP::Data on a YAML backend in a
# temporary directory, call_tool assertions, and tools/call / tools/list
# requests sent through MCP::Server->handle the way MCP::Server::Transport::Stdio
# sends them.

use strict;
use warnings;

use Carp qw( croak );
use Exporter qw( import );
use File::Temp qw( tempdir );
use JSON::MaybeXS qw( JSON is_bool );
use MCP::Data;
use MCP::Data::Backend::YAML;
use MCP::Server::Context;
use MCP::Server::Legacy qw( legacy_request );
use Path::Tiny qw( path );
use Scalar::Util qw( blessed );
use Test::More;

our @EXPORT_OK = qw(
  annotations_ok
  capture_stderr
  firma_definition
  json_text
  kontakt_definition
  new_app
  plain
  rpc
  rpc_request
  tool_error
  tool_ok
  tools_by_name
);

#### Fixtures

# The type "kontakt" from the design ("Typen"), as type_define takes it.
sub kontakt_definition {
  return {
    name        => 'kontakt',
    description => 'Menschen, mit denen wir zu tun haben',
    fields      => {
      name       => { type => 'string', required => JSON->true },
      geburtstag => { type => 'date' },
      firma      => { type => 'ref', ref_type => 'firma' },
      tags       => { type => 'list', items => 'string' },
    },
    embed => [qw( name tags )],
  };
}

sub firma_definition {
  return {
    name   => 'firma',
    fields => {
      name => { type => 'string', required => JSON->true },
    },
  };
}

# ( $app, $backend, $dir ): a fresh MCP::Data on an empty YAML backend.
sub new_app {
  my ( %arg ) = @_;
  my $dir     = tempdir( CLEANUP => 1 );
  my $backend = $arg{backend} // MCP::Data::Backend::YAML->new( dir => $dir );
  my $app     = MCP::Data->new( backend => $backend );
  return ( $app, $backend, $dir );
}

#### call_tool assertions

# Asserts { ok => 1, result => {...} } and returns the result hash.
sub tool_ok {
  my ( $app, $name, $args, $label ) = @_;
  local $Test::Builder::Level = $Test::Builder::Level + 1;
  my $res = $app->call_tool( $name, $args );
  my $ok  = ref $res eq 'HASH' && $res->{ok} && ref $res->{result} eq 'HASH';
  ok( $ok, $label // $name.' succeeds' )
    or diag( 'got: '.json_text($res) );
  return $ok ? $res->{result} : {};
}

# Asserts { ok => 0, error => { code => $code, ... } } and returns the error hash.
sub tool_error {
  my ( $app, $name, $args, $code, $label ) = @_;
  local $Test::Builder::Level = $Test::Builder::Level + 1;
  my $res   = $app->call_tool( $name, $args );
  my $error = ref $res eq 'HASH' && !$res->{ok} && ref $res->{error} eq 'HASH' ? $res->{error} : undef;
  my $got   = $error ? $error->{code} // '' : '(no error) '.json_text($res);
  is( $got, $code, $label // $name.' fails with '.$code )
    or diag( 'got: '.json_text($res) );
  return $error // {};
}

#### Requests through MCP::Server->handle

# A JSON-RPC request of the current protocol. _meta carries the full key
# names; with other keys MCP 0.15 serves the request as legacy protocol
# (docs/research/mcp-spec.md §1.3, §2.1 gap 6).
sub rpc_request {
  my ( $method, $params, $id ) = @_;
  return {
    jsonrpc => '2.0',
    id      => $id // 1,
    method  => $method,
    params  => {
      %{ $params // {} },
      _meta => {
        'io.modelcontextprotocol/protocolVersion'    => '2026-07-28',
        'io.modelcontextprotocol/clientCapabilities' => {},
      },
    },
  };
}

# Sends a request through $app->server->handle with a context built like
# MCP::Server::Transport::Stdio->handle_requests builds it; returns the response.
sub rpc {
  my ( $app, $request ) = @_;
  my $legacy = legacy_request( undef, $request );
  croak __PACKAGE__.'->rpc request would be served as legacy '.$legacy if defined $legacy;
  my $context = MCP::Server::Context->new(
    legacy => $legacy,
    stream => sub { },
  );
  my $response = $app->server->handle( $request, $context );
  if ( blessed $response && $response->isa('Mojo::Promise') ) {
    my $resolved;
    $response->then( sub { $resolved = $_[0] } )->wait;
    $response = $resolved;
  }
  return $response;
}

# { $tool_name => $tool_info } from tools/list.
sub tools_by_name {
  my ( $app ) = @_;
  my $response = rpc( $app, rpc_request( 'tools/list', {} ) );
  my $tools    = ( ( $response // {} )->{result} // {} )->{tools} // [];
  return { map { $_->{name} => $_ } @$tools };
}

# Each expected hint is a JSON boolean with the given truth; an undef
# expectation only requires the hint to be set as a JSON boolean.
sub annotations_ok {
  my ( $tools, $name, $expected ) = @_;
  local $Test::Builder::Level = $Test::Builder::Level + 1;
  my $annotations = ( $tools->{$name} // {} )->{annotations} // {};
  for my $hint ( sort keys %$expected ) {
    my $value = $annotations->{$hint};
    ok( is_bool($value), $name.' '.$hint.' is a JSON boolean' )
      or diag( 'got: '.json_text($value) );
    next unless defined $expected->{$hint};
    is( ( $value ? 1 : 0 ), $expected->{$hint}, $name.' '.$hint.' is '.( $expected->{$hint} ? 'true' : 'false' ) );
  }
}

#### Data helpers

# Canonical JSON text, as a client would see the value.
sub json_text {
  my ( $data ) = @_;
  return JSON->new->canonical(1)->allow_nonref(1)->allow_blessed(1)->convert_blessed(1)->encode($data);
}

# A copy with JSON booleans turned into 1/0, for is_deeply on definitions
# (tests check truth, not the boolean class).
sub plain {
  my ( $data ) = @_;
  return $data ? 1 : 0 if is_bool($data);
  return [ map { plain($_) } @$data ] if ref $data eq 'ARRAY';
  return { map { $_ => plain( $data->{$_} ) } keys %$data } if ref $data eq 'HASH';
  return $data;
}

# ( $stderr_text, @return_of_code ): captures file descriptor 2, so warn,
# print STDERR and loggers writing to STDERR are all caught.
sub capture_stderr {
  my ( $code ) = @_;
  my $file = Path::Tiny->tempfile;
  open my $saved, '>&', \*STDERR or croak __PACKAGE__.'->capture_stderr cannot dup STDERR: '.$!;
  open STDERR, '>', "$file" or croak __PACKAGE__.'->capture_stderr cannot redirect STDERR: '.$!;
  my @ret = eval { $code->() };
  my $err = $@;
  open STDERR, '>&', $saved or croak __PACKAGE__.'->capture_stderr cannot restore STDERR: '.$!;
  die $err if $err;
  return ( path($file)->slurp_utf8, @ret );
}

1;
