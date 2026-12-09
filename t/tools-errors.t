use strict;
use warnings;
use Test::More;

use File::Temp qw( tempdir );
use FindBin;
use JSON::MaybeXS qw( JSON );
use lib $FindBin::Bin.'/lib';

use MCP::Data::TestHelper qw(
  annotations_ok
  capture_stderr
  json_text
  kontakt_definition
  new_app
  rpc
  rpc_request
  tool_error
  tool_ok
  tools_by_name
);

# Errors as tool results and the tool list, plan Task 6 (k8) Step 2.

#### A backend whose type_names dies

{
  package MCP::Data::TestHelper::BrokenBackend;
  use Moo;
  extends 'MCP::Data::Backend::YAML';
  sub type_names { die "kaputt at /geheim/pfad line 3\n" }
}

# A tools/call result with isError true whose text starts with "$code:" and
# names $param; never a JSON-RPC -32602/-32603 error.
sub is_error_result {
  my ( $response, $code, $param, $label ) = @_;
  local $Test::Builder::Level = $Test::Builder::Level + 1;
  subtest $label => sub {
    ok( !exists $response->{error}, 'no JSON-RPC error' )
      or diag( 'error: '.json_text( $response->{error} ) );
    my $result = $response->{result} // {};
    ok( $result->{isError}, 'isError is true' );
    my $text = join "\n", map { $_->{text} // '' } @{ $result->{content} // [] };
    like( $text, qr/\A\Q$code\E:/, 'text starts with '.$code.':' );
    like( $text, qr/\b\Q$param\E\b/, 'text names the parameter '.$param );
  };
}

subtest 'invalid arguments are isError results through MCP::Server->handle' => sub {
  my ( $app ) = new_app();
  my $fields = kontakt_definition()->{fields};
  my $id     = 0;
  my @cases  = (
    [ 'type_define', { fields => $fields },                'name',   'type_define without name' ],
    [ 'type_define', { name => 5, fields => $fields },     'name',   'type_define with name => 5' ],
    [ 'type_define', { name => 'kontakt', fields => 'x' }, 'fields', 'type_define with fields => "x"' ],
    [ 'type_get',    {},                                   'name',   'type_get with arguments {}' ],
  );
  for my $case (@cases) {
    my ( $tool, $args, $param, $label ) = @$case;
    my $response = rpc( $app, rpc_request( 'tools/call', { name => $tool, arguments => $args }, ++$id ) );
    is_error_result( $response, 'invalid_argument', $param, $label );
  }
};

subtest 'tools/list: besides the record tools only the four type tools, with their annotations' => sub {
  my ( $app ) = new_app();
  my $tools = tools_by_name($app);

  # Task 7 (k9) adds the record tools; t/tools-query.t checks the full list.
  my @record_tools = qw( record_create record_delete record_get record_query record_update );
  my %others       = %$tools;
  delete @others{@record_tools};
  is_deeply( [ sort keys %others ], [qw( type_define type_delete type_get type_list )], 'the four type tools' );
  ok( !exists $tools->{record_search}, 'no record_search without an embedder' );

  my %read_only = ( readOnlyHint => 1, destructiveHint => 0, idempotentHint => 1, openWorldHint => 0 );
  annotations_ok( $tools, 'type_list', \%read_only );
  annotations_ok( $tools, 'type_get',  \%read_only );
  annotations_ok( $tools, 'type_define',
    { readOnlyHint => 0, destructiveHint => 0, idempotentHint => 1, openWorldHint => 0 } );
  annotations_ok( $tools, 'type_delete',
    { readOnlyHint => 0, destructiveHint => 1, idempotentHint => 0, openWorldHint => 0 } );
};

subtest 'an unexpected exception becomes internal without paths' => sub {
  my ( $app ) = new_app( backend => MCP::Data::TestHelper::BrokenBackend->new(
    dir => tempdir( CLEANUP => 1 ),
  ) );

  my ( $stderr, $error ) = capture_stderr( sub {
    tool_error( $app, 'type_list', {}, 'internal' );
  } );
  unlike( $error->{message} // '', qr{/geheim}, 'message holds no path' );
  like( $stderr, qr{kaputt at /geheim/pfad line 3}, 'stderr holds the full text' );

  my ( undef, $response ) = capture_stderr( sub {
    rpc( $app, rpc_request( 'tools/call', { name => 'type_list', arguments => {} } ) );
  } );
  ok( !exists $response->{error}, 'through handle: no JSON-RPC -32603' );
  ok( ( $response->{result} // {} )->{isError}, 'through handle: isError is true' );
  my $text = join "\n", map { $_->{text} // '' } @{ ( $response->{result} // {} )->{content} // [] };
  like( $text, qr/\Ainternal:/, 'through handle: text starts with internal:' );
  unlike( $text, qr{/geheim}, 'through handle: text holds no path' );
};

subtest 'unknown tool' => sub {
  my ( $app ) = new_app();
  tool_error( $app, 'gibtsnicht', {}, 'unknown_tool' );
};

subtest 'type_incompatible details are [{ id, reason }]' => sub {
  my ( $app, $backend ) = new_app();
  tool_ok( $app, 'type_define', kontakt_definition() );
  $backend->create_record( 'kontakt', undef, { name => 'Ada' } );
  $backend->create_record( 'kontakt', undef, { name => 'Grace' } );

  my $stricter = kontakt_definition();
  $stricter->{fields}{email} = { type => 'string', required => JSON->true };
  my $error   = tool_error( $app, 'type_define', $stricter, 'type_incompatible' );
  my $details = $error->{details};
  is( ref $details, 'ARRAY', 'details is a list' );
  is( scalar @{ $details // [] }, 2, 'one entry per record' );
  for my $detail ( @{ $details // [] } ) {
    is_deeply( [ sort keys %$detail ], [qw( id reason )], 'entry has exactly id and reason' );
    ok( length( $detail->{reason} // '' ), 'reason is not empty' );
  }
};

sub result_text {
  my ( $response ) = @_;
  return join "\n", map { $_->{text} // '' } @{ ( ( $response // {} )->{result} // {} )->{content} // [] };
}

subtest 'the isError text carries details as "- field: reason" lines' => sub {
  my ( $app ) = new_app();
  my $response = rpc( $app, rpc_request( 'tools/call', {
    name      => 'type_define',
    arguments => {
      name   => 'kontakt',
      fields => {
        alter => { type => 'zahl' },
        ort   => { type => 'list' },
      },
    },
  } ) );
  ok( ( $response->{result} // {} )->{isError}, 'isError is true' );
  my $text = result_text($response);
  like( $text, qr/^- alter: \S/m, 'a line for field alter' );
  like( $text, qr/^- ort: \S/m,   'a line for field ort' );
};

subtest 'unknown arguments are refused with invalid_argument naming them' => sub {
  my ( $app ) = new_app();
  my $error = tool_error( $app, 'type_define', { %{ kontakt_definition() }, foo => 1 }, 'invalid_argument',
    'type_define with foo' );
  ok( ( grep { ( $_->{field} // '' ) eq 'foo' } @{ $error->{details} // [] } ), 'details name foo' )
    or diag( 'got: '.json_text($error) );
  like( $error->{message} // '', qr/\bfoo\b/, 'message names foo' );

  $error = tool_error( $app, 'record_get', { type => 'kontakt', id => '0001', bar => 1 }, 'invalid_argument',
    'record_get with bar' );
  ok( ( grep { ( $_->{field} // '' ) eq 'bar' } @{ $error->{details} // [] } ), 'details name bar' )
    or diag( 'got: '.json_text($error) );
};

#### A backend that must not be called

{
  package MCP::Data::TestHelper::UntouchableBackend;
  use Moo;
  extends 'MCP::Data::Backend::YAML';
  our $CALLED = 0;
  sub load_type  { $CALLED++; die "load_type must not be called\n" }
  sub type_names { $CALLED++; die "type_names must not be called\n" }
  sub get_record { $CALLED++; die "get_record must not be called\n" }
}

subtest 'an invalid type name is refused before the backend' => sub {
  my ( $app ) = new_app( backend => MCP::Data::TestHelper::UntouchableBackend->new(
    dir => tempdir( CLEANUP => 1 ),
  ) );
  local $MCP::Data::TestHelper::UntouchableBackend::CALLED = 0;
  my ( $stderr ) = capture_stderr( sub {
    tool_error( $app, 'type_get', { name => '../x' }, 'invalid_name' );
  } );
  is( $MCP::Data::TestHelper::UntouchableBackend::CALLED, 0, 'backend not called' );
  is( $stderr, '', 'nothing logged' );
};

done_testing;
