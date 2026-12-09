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
);

done_testing;
