use strict;
use warnings;
use Test::More;

use File::Temp qw( tempdir );
use FindBin;
use lib $FindBin::Bin.'/lib';

use MCP::Data;
use MCP::Data::Backend::YAML;
use MCP::Data::TestHelper qw(
  capture_stderr
  firma_definition
  json_text
  kontakt_definition
  new_app
  tool_error
  tool_ok
);
use MCP::Data::Test::FakeEmbedder;
use Path::Tiny qw( path );
use Scalar::Util qw( blessed );

# k36: what new accepts. (1) server, _tools and _search are built, never
# taken from new; (2) new refuses a backend that does not do
# MCP::Data::Role::Backend; (3) a subclass with its own error_class still
# sees the domain errors of Type, Filter and the backend as what they are.

#### Stand-ins

# Every backend method, but not the role: duck typing is not enough.
{
  package MCP::Data::Test::Backend::NoRole;
  use Moo;
  for my $method (qw(
    type_names load_type save_type delete_type count_records
    create_record get_record update_record delete_record find_records
  )) {
    no strict 'refs';
    *{$method} = sub { die 'backend called: '.$method."\n" };
  }
}

# Does the backend role, not the Vectors role.
{
  package MCP::Data::Test::Backend::NoVectors;
  use Moo;
  for my $method (qw(
    type_names load_type save_type delete_type count_records
    create_record get_record update_record delete_record find_records
  )) {
    no strict 'refs';
    *{$method} = sub { die 'backend called: '.$method."\n" };
  }
  with 'MCP::Data::Role::Backend';
}

# A subclass of MCP::Data with an error class of its own.
{
  package MCP::Data::Test::Error;
  use Moo;
  extends 'MCP::Data::Error';
}
{
  package MCP::Data::Test::Data;
  use Moo;
  extends 'MCP::Data';
  sub error_class { 'MCP::Data::Test::Error' }
}

# The MCP::Data::Error new throws for $args, or a diag and undef.
sub new_error {
  my ( $args, $label ) = @_;
  local $Test::Builder::Level = $Test::Builder::Level + 1;
  my $err = eval { MCP::Data->new(%$args); 1 } ? undef : $@;
  ok( blessed($err) && $err->isa('MCP::Data::Error'), $label.': new dies with an MCP::Data::Error' )
    or diag( defined $err ? 'got: '.$err : 'new did not die' );
  return blessed($err) && $err->isa('MCP::Data::Error') ? $err : undef;
}

sub yaml_backend { MCP::Data::Backend::YAML->new( dir => tempdir( CLEANUP => 1 ) ) }

#### (1) internal attributes are not constructor arguments

subtest '_search given to new does not switch search on' => sub {
  my $fake_search = bless {}, 'MCP::Data::Test::FakeSearch';

  my $app = eval { MCP::Data->new( backend => yaml_backend(), _search => $fake_search ) };
  ok( $app, 'new with _search and no embedder' ) or diag( 'error: '.$@ );
  ok( !grep( { $_->{name} eq 'record_search' } $app->tool_specs ), 'no record_search in tool_specs' );
  tool_error( $app, 'record_search', { type => 'kontakt', text => 'x' }, 'unknown_tool',
    'record_search is no tool' );
};

subtest '_search given to new does not bypass the Vectors check' => sub {
  my $backend     = MCP::Data::Test::Backend::NoVectors->new;
  my $fake_search = bless {}, 'MCP::Data::Test::FakeSearch';
  my $embedder    = MCP::Data::Test::FakeEmbedder->new( vectors => {} );

  my $err = new_error( { backend => $backend, embedder => $embedder, _search => $fake_search },
    'embedder, backend without Vectors, _search' );
  is( ( $err ? $err->code : '' ), 'invalid_argument', 'code invalid_argument' );

  my $app = eval { MCP::Data->new( backend => $backend, _search => $fake_search ) };
  ok( $app, 'without an embedder new accepts the backend' ) or diag( 'error: '.$@ );
  ok( !grep( { $_->{name} eq 'record_search' } $app->tool_specs ),
    'and offers no record_search on a backend without Vectors' );
};

subtest '_tools given to new is not the tool table' => sub {
  my $app = eval { MCP::Data->new( backend => yaml_backend(), _tools => [] ) };
  ok( $app, 'new with _tools => []' ) or diag( 'error: '.$@ );
  tool_ok( $app, 'type_list', {}, 'type_list is still a tool' );
};

subtest 'server given to new is not the server' => sub {
  my $app = eval { MCP::Data->new( backend => yaml_backend(), server => 'not a server' ) };
  ok( $app, 'new with server => "not a server"' ) or diag( 'error: '.$@ );
  my $server = $app->server;
  ok( blessed($server) && $server->isa('MCP::Server'), 'server is an MCP::Server built by MCP::Data' )
    or diag( 'got: '.( $server // 'undef' ) );
};

#### (2) the backend role

subtest 'new refuses a backend that does not do MCP::Data::Role::Backend' => sub {
  my @cases = (
    [ MCP::Data::Test::Backend::NoRole->new, 'an object with every method but not the role' ],
    [ {},                                    'a plain hash' ],
    [ bless( {}, 'MCP::Data::Test::Nothing' ), 'an object of a class that is no backend' ],
    # The class does the role, but a class name is no backend object.
    [ 'MCP::Data::Backend::YAML', 'the class name of a backend' ],
  );
  for my $case (@cases) {
    my ( $backend, $label ) = @$case;
    my $err = new_error( { backend => $backend }, $label ) or next;
    is( $err->code, 'invalid_argument', $label.': code invalid_argument' );
    my @fields = map { $_->{field} } @{ $err->details // [] };
    is_deeply( \@fields, ['backend'], $label.': one detail, field backend' )
      or diag( 'details: '.json_text( $err->details ) );
    like( $err->message, qr/\Abackend:/, $label.': the message starts with backend:' );
    like( $err->message, qr/MCP::Data::Role::Backend/, $label.': the message names the role' );
  }
};

subtest 'new accepts a backend that does the role' => sub {
  ok( eval { MCP::Data->new( backend => MCP::Data::Test::Backend::NoVectors->new ) },
    'a backend with the role and without Vectors' ) or diag( 'error: '.$@ );
  ok( eval { MCP::Data->new( backend => yaml_backend() ) }, 'MCP::Data::Backend::YAML' )
    or diag( 'error: '.$@ );
};

#### (3) a subclass with its own error_class

# ( $app, $dir ): MCP::Data::Test::Data on a fresh YAML backend with the types
# firma and kontakt.
sub sub_app {
  my $dir = tempdir( CLEANUP => 1 );
  my $app = MCP::Data::Test::Data->new( backend => MCP::Data::Backend::YAML->new( dir => $dir ) );
  tool_ok( $app, 'type_define', firma_definition() );
  tool_ok( $app, 'type_define', kontakt_definition() );
  return ( $app, $dir );
}

subtest 'subclass error_class: errors from Type and Filter keep their code' => sub {
  my ( $app ) = sub_app();
  tool_error( $app, 'type_define', { name => 'neu', fields => { x => { type => 'zahl' } } },
    'invalid_type', 'a wrong definition (Type)' );
  tool_error( $app, 'record_create', { type => 'kontakt', data => { geburtstag => 'gestern' } },
    'invalid_data', 'a record that does not fit (Type)' );
  tool_error( $app, 'record_query', { type => 'kontakt', filter => { schuhgroesse => 42 } },
    'invalid_filter', 'a filter on an unknown field (Filter)' );
};

subtest 'subclass error_class: errors of its own keep their code' => sub {
  my ( $app ) = sub_app();
  tool_error( $app, 'type_get', { name => 'gibtsnicht' }, 'unknown_type', 'type_get of an unknown type' );
  tool_error( $app, 'record_get', { type => 'firma', id => '0099' }, 'unknown_record',
    'record_get of an unknown record' );
};

subtest 'subclass error_class: errors from the backend keep their code' => sub {
  my ( $app, $dir ) = sub_app();
  path( $dir, 'kaputt', '_type.yaml' )->touchpath->spew_utf8("name: [nicht zu\n  : :\n");
  tool_error( $app, 'type_get', { name => 'kaputt' }, 'unreadable_type', 'type_get of a broken type' );

  my $list = tool_ok( $app, 'type_list', {}, 'type_list with a broken type is no error' );
  is_deeply( [ map { $_->{id} } @{ $list->{warnings} // [] } ], ['kaputt'], 'the broken type is a warning' )
    or diag( 'got: '.json_text($list) );
};

subtest 'subclass error_class: a record that does not fit its type is unreadable_record' => sub {
  my ( $app, $dir ) = sub_app();
  path( $dir, 'kontakt', '0001.yaml' )->spew_utf8("geburtstag: gestern\n");
  tool_error( $app, 'record_get', { type => 'kontakt', id => '0001' }, 'unreadable_record',
    'record_get of a record that does not fit' );
};

subtest 'subclass error_class: an unreadable ref target still exists' => sub {
  my ( $app, $dir ) = sub_app();
  path( $dir, 'firma', '0001.yaml' )->touchpath->spew_utf8("name: [nicht zu\n  : :\n");
  tool_ok( $app, 'record_create', { type => 'kontakt', data => { name => 'Ada', firma => '0001' } },
    'a ref to an unreadable record is accepted' );
};

subtest 'subclass error_class: anything else is still internal' => sub {
  my $app = MCP::Data::Test::Data->new( backend => MCP::Data::Test::Backend::NoVectors->new );
  my ( $stderr, $error ) = capture_stderr( sub { tool_error( $app, 'type_list', {}, 'internal' ) } );
  like( $stderr, qr/backend called: type_names/, 'the text goes to stderr' );
};

done_testing;
