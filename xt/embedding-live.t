use strict;
use warnings;
use Test::More;

# Live embedding through a real Langertha engine (plan Task 11, k13).
# MCP_DATA_LIVE_EMBEDDING_ENGINE names the engine (e.g. Ollama, OpenAI);
# MCP_DATA_LIVE_EMBEDDING_MODEL and MCP_DATA_LIVE_EMBEDDING_URL are optional.
# Keys come from the engine's own environment variables.

BEGIN {
  plan skip_all => 'set MCP_DATA_LIVE_EMBEDDING_ENGINE to run the live embedding test'
    unless $ENV{MCP_DATA_LIVE_EMBEDDING_ENGINE};
}

use Scalar::Util qw( looks_like_number );
use MCP::Data::Embedder;

my $embedder = MCP::Data::Embedder->from_options(
  engine => $ENV{MCP_DATA_LIVE_EMBEDDING_ENGINE},
  defined $ENV{MCP_DATA_LIVE_EMBEDDING_MODEL} ? ( model => $ENV{MCP_DATA_LIVE_EMBEDDING_MODEL} ) : (),
  defined $ENV{MCP_DATA_LIVE_EMBEDDING_URL}   ? ( url   => $ENV{MCP_DATA_LIVE_EMBEDDING_URL} )   : (),
);

my @vectors = map { $embedder->embed($_) } (
  'name: Ada Lovelace',
  'tags: mathematik, london',
);

for my $i ( 0, 1 ) {
  my $v = $vectors[$i];
  ok( ref $v eq 'ARRAY' && @$v, 'text '.$i.': non-empty vector' );
  is( scalar( grep { !looks_like_number($_) } @{ $v // [] } ), 0, 'text '.$i.': only numbers' );
}
is( scalar @{ $vectors[0] }, scalar @{ $vectors[1] }, 'both vectors have the same length' );
diag('model: '.$embedder->model.', dimensions: '.scalar @{ $vectors[0] });

done_testing;
