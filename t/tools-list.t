use strict;
use warnings;
use Test::More;

use FindBin;
use File::Temp qw( tempdir );
use lib $FindBin::Bin.'/lib';

use MCP::Data;
use MCP::Data::Backend::YAML;
use MCP::Data::Test::FakeEmbedder;
use MCP::Data::TestHelper qw(
  new_app
  tools_by_name
);

# tools/list tells a client which parameters are required (in the
# description, since the schema carries no required list) and what
# record_delete does to refs from other records (k30).

my ( $plain )     = new_app();
my $with_search = MCP::Data->new(
  backend  => MCP::Data::Backend::YAML->new( dir => tempdir( CLEANUP => 1 ) ),
  embedder => MCP::Data::Test::FakeEmbedder->new( vectors => {} ),
);

sub param_description {
  my ( $tools, $tool, $param ) = @_;
  my $properties = ( ( $tools->{$tool} // {} )->{inputSchema} // {} )->{properties} // {};
  return ( $properties->{$param} // {} )->{description} // '';
}

# Every parameter of every tool the server offers: "Required. " in front
# exactly when its spec marks it required.
sub required_marks_ok {
  my ( $app, $label ) = @_;
  my $tools = tools_by_name($app);
  my @specs = $app->tool_specs;
  is_deeply( [ sort keys %$tools ], [ sort map { $_->{name} } @specs ], $label.': tools/list lists every spec' );
  for my $spec (@specs) {
    for my $param ( @{ $spec->{parameters} } ) {
      my $text = param_description( $tools, $spec->{name}, $param->{name} );
      # The comparisons below build on the spec description, so a spec
      # description already starting with "Required" would pass them as
      # "Required. Required. ..." (k31): check the text on its own too.
      unlike( $param->{description}, qr/^\s*Required\b/i, $label.': '.$spec->{name}.' '.$param->{name}.' spec description does not start with Required' );
      unlike( $text, qr/Required\.\s*Required\b/i, $label.': '.$spec->{name}.' '.$param->{name}.' says Required. at most once' );
      if ( $param->{required} ) {
        is( $text, 'Required. '.$param->{description}, $label.': '.$spec->{name}.' '.$param->{name}.' starts with Required.' );
      }
      else {
        is( $text, $param->{description}, $label.': '.$spec->{name}.' '.$param->{name}.' is unmarked' );
      }
    }
  }
}

subtest 'required parameters say Required., optional ones do not' => sub {
  my $tools = tools_by_name($plain);
  like( param_description( $tools, 'record_create', 'data' ),          qr/^Required\. /, 'record_create data' );
  like( param_description( $tools, 'record_create', 'type' ),          qr/^Required\. /, 'record_create type' );
  like( param_description( $tools, 'type_define',   'fields' ),        qr/^Required\. /, 'type_define fields' );
  like( param_description( $tools, 'record_delete', 'id' ),            qr/^Required\. /, 'record_delete id' );
  unlike( param_description( $tools, 'record_create', 'id' ),          qr/^Required\b/, 'record_create id is optional' );
  unlike( param_description( $tools, 'record_query',  'filter' ),      qr/^Required\b/, 'record_query filter is optional' );
  unlike( param_description( $tools, 'type_define',   'description' ), qr/^Required\b/, 'type_define description is optional' );
};

subtest 'record_search with an embedder: type and text are required' => sub {
  my $tools = tools_by_name($with_search);
  ok( exists $tools->{record_search}, 'record_search is listed' );
  like( param_description( $tools, 'record_search', 'type' ),     qr/^Required\. /, 'record_search type' );
  like( param_description( $tools, 'record_search', 'text' ),     qr/^Required\. /, 'record_search text' );
  unlike( param_description( $tools, 'record_search', 'limit' ),  qr/^Required\b/, 'record_search limit is optional' );
  unlike( param_description( $tools, 'record_search', 'filter' ), qr/^Required\b/, 'record_search filter is optional' );
};

subtest 'every parameter: Required. exactly when the spec says required' => sub {
  required_marks_ok( $plain,       'without embedder' );
  required_marks_ok( $with_search, 'with embedder' );
};

subtest 'the schema still has no required list and no parameter types' => sub {
  for my $app ( $plain, $with_search ) {
    my $tools = tools_by_name($app);
    for my $name ( sort keys %$tools ) {
      my $schema = $tools->{$name}{inputSchema} // {};
      ok( !exists $schema->{required}, $name.': no required list' );
      for my $param ( sort keys %{ $schema->{properties} // {} } ) {
        is_deeply( [ sort keys %{ $schema->{properties}{$param} } ], ['description'], $name.' '.$param.': description only' );
      }
    }
  }
};

subtest 'record_delete says refs from other records stay' => sub {
  my $text = ( tools_by_name($plain)->{record_delete} // {} )->{description} // '';
  like( $text, qr/\brefer/i,                'names refs to the record' );
  like( $text, qr/\bnot checked\b/i,        'says they are not checked' );
  like( $text, qr/\b(?:stay|kept|keep)\b/i, 'says they stay' );
};

subtest 'no tool text names a file format of one backend' => sub {
  for my $case ( [ 'without search', $plain ], [ 'with search', $with_search ] ) {
    my ( $label, $app ) = @$case;
    my $tools = tools_by_name($app);
    for my $tool ( sort keys %$tools ) {
      my @texts = ( $tools->{$tool}{description} // '',
        map { $_->{description} // '' } values %{ $tools->{$tool}{inputSchema}{properties} // {} } );
      unlike( join( ' ', @texts ), qr/\.ya?ml\b|\bYAML\b/i, $label.': '.$tool.' says nothing of .yaml files' );
    }
  }
};

done_testing;
