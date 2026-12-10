use strict;
use warnings;
use Test::More;

use FindBin;
use JSON::MaybeXS qw( JSON );
use Path::Tiny qw( path );
use lib $FindBin::Bin.'/lib';

use MCP::Data::TestHelper qw(
  firma_definition
  json_text
  kontakt_definition
  new_app
  rpc
  rpc_request
  tool_ok
);

# k28: the isError text the client reads names every detail exactly once and
# starts with the code. A live client saw
# "invalid_data: title: is required\n- title: is required".
# A message that only joins the details gives way to their count
# ("invalid_data: 1 problem"); a message that says more stays.

sub error_text {
  my ( $app, $tool, $args ) = @_;
  my $response = rpc( $app, rpc_request( 'tools/call', { name => $tool, arguments => $args } ) );
  my $result   = $response->{result} // {};
  return ( $result->{isError}, join "\n", map { $_->{text} // '' } @{ $result->{content} // [] } );
}

# The text through MCP::Server->handle: "$code: $head", then one
# "- where: reason" line per detail of call_tool's error, each exactly once.
sub error_text_ok {
  my ( $app, $tool, $args, $code, $head, $label ) = @_;
  local $Test::Builder::Level = $Test::Builder::Level + 1;
  subtest $label => sub {
    my $res = $app->call_tool( $tool, $args );
    is( ( $res->{error} // {} )->{code}, $code, 'call_tool fails with '.$code ) or diag( json_text($res) );
    my @details = @{ ( $res->{error} // {} )->{details} // [] };
    ok( scalar @details, 'the error has details' );
    my @lines = map { ( $_->{field} // $_->{id} ).': '.$_->{reason} } @details;

    my ( $is_error, $text ) = error_text( $app, $tool, $args );
    ok( $is_error, 'isError is true' );
    like( $text, qr/\A\Q$code\E:/, 'text starts with '.$code.':' );
    for my $line (@lines) {
      my $count = () = $text =~ /\Q$line\E/g;
      is( $count, 1, 'once: '.$line ) or diag( 'text: '.$text );
    }
    is( ( split /\n/, $text )[0], $code.': '.$head, 'head line' );
    is( $text, join( "\n", $code.': '.$head, map { '- '.$_ } @lines ), 'head, then one line per detail' );
  };
}

my ( $app, $backend ) = new_app();
tool_ok( $app, 'type_define', firma_definition() );
tool_ok( $app, 'type_define', kontakt_definition() );
tool_ok( $app, 'type_define', { name => 'lieferant', fields => { firma => { type => 'ref', ref_type => 'firma' } } } );
tool_ok( $app, 'type_define', { name => 'buch', fields => { title => { type => 'string', required => JSON->true } } } );

#### invalid_data, invalid_argument, dangling_ref

error_text_ok( $app, 'record_create', { type => 'buch', data => {} },
  'invalid_data', '1 problem', 'invalid_data, one detail' );
error_text_ok( $app, 'record_create', { type => 'kontakt', data => { geburtstag => 'gestern', tags => 'x' } },
  'invalid_data', '3 problems', 'invalid_data, several details' );
error_text_ok( $app, 'type_define', { name => 'x', fields => {}, foo => 1, bar => 2 },
  'invalid_argument', '2 problems', 'invalid_argument' );
error_text_ok( $app, 'record_create', { type => 'kontakt', data => { name => 'Ada', firma => 'gibtsnicht' } },
  'dangling_ref', '1 problem', 'dangling_ref' );

#### invalid_filter

error_text_ok( $app, 'record_query', { type => 'kontakt', filter => { gibtsnicht => 'x' } },
  'invalid_filter', '1 problem', 'invalid_filter, one detail' );
error_text_ok( $app, 'record_query', { type => 'kontakt', filter => { gibtsnicht => 'x' }, limit => 501 },
  'invalid_filter', '2 problems', 'invalid_filter, two details' );

#### invalid_type (a wrong definition)

error_text_ok( $app, 'type_define', { name => 'neu', fields => { alter => { type => 'zahl' } } },
  'invalid_type', '1 problem', 'invalid_type, one detail' );
error_text_ok( $app, 'type_define', { name => 'neu', fields => { alter => { type => 'zahl' }, ort => { type => 'list' } } },
  'invalid_type', '2 problems', 'invalid_type, two details' );

#### Messages that say more than their details stay

error_text_ok( $app, 'type_delete', { name => 'firma' },
  'type_referenced', 'types "kontakt", "lieferant" refer to type "firma"', 'type_referenced keeps its message' );

{
  my ( $app, $backend ) = new_app();
  tool_ok( $app, 'type_define', kontakt_definition() );
  $backend->create_record( 'kontakt', undef, { name => 'Ada' } );
  $backend->create_record( 'kontakt', undef, { name => 'Grace' } );
  my $stricter = kontakt_definition();
  $stricter->{fields}{email} = { type => 'string', required => JSON->true };
  error_text_ok( $app, 'type_define', $stricter, 'type_incompatible',
    '2 existing record(s) of type "kontakt" do not fit the new definition', 'type_incompatible keeps its message' );
}

#### unreadable_record: the head names record and type, the details follow once

{
  my ( $app, undef, $dir ) = new_app();
  tool_ok( $app, 'type_define', { name => 'notiz', fields => {
    n     => { type => 'integer' },
    title => { type => 'string' },
  } } );
  tool_ok( $app, 'record_create', { type => 'notiz', id => '0001', data => { n => 1, title => 'gut' } } );
  my $file = path( $dir, 'notiz', '0001.yaml' );
  ok( $file->is_file, 'the record file exists' );
  $file->spew_utf8("n: x\ntitle:\n  - a\n  - b\n");
  error_text_ok( $app, 'record_get', { type => 'notiz', id => '0001' }, 'unreadable_record',
    'record "0001" does not fit type "notiz"', 'unreadable_record, two hand-edited fields' );
}

#### call_tool is unchanged

subtest 'call_tool keeps message and details unchanged' => sub {
  my $error = $app->call_tool( 'record_create', { type => 'buch', data => {} } )->{error};
  is( $error->{message}, 'title: is required', 'message' );
  is_deeply( $error->{details}, [ { field => 'title', reason => 'is required' } ], 'details' );
};

done_testing;
