use strict;
use warnings;
use Test::More;
use Path::Tiny qw( tempdir );

use MCP::Data::Backend::YAML;
use MCP::Data::Test::Backend qw( backend_ok );

# keep every temporary directory alive until the end: it vanishes with its object
my @dirs;

backend_ok(
  sub {
    push @dirs, tempdir();
    return MCP::Data::Backend::YAML->new( dir => $dirs[-1]->stringify );
  },
  'YAML',
  break_type => sub {
    my ( $backend, $type_name ) = @_;
    $backend->dir->child( $type_name, '_type.yaml' )->spew_raw("name: [kaputt\n");
  },
  break_record => sub {
    my ( $backend, $type_name, $id ) = @_;
    $backend->dir->child( $type_name, $id.'.yaml' )->spew_raw("name: [kaputt\n");
  },
);

done_testing;
