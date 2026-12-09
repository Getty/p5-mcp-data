use strict;
use warnings;
use Test::More;
use IPC::Run qw( run timeout );
use Path::Tiny qw( tempdir );

# Embedding start options of bin/mcp-data (plan Task 11, k13). Every run gets a
# valid --dir, so exit code 2 can only come from the embedding options.

my $BIN     = 'bin/mcp-data';
my $TIMEOUT = 30;

sub run_bin {
  my ( @args ) = @_;
  my ( $in, $out, $err ) = ( '', '', '' );
  my $finished = eval {
    run [ $^X, '-Ilib', $BIN, @args ], \$in, \$out, \$err, timeout($TIMEOUT);
    1;
  };
  diag('mcp-data did not finish: '.$@) unless $finished;
  return { finished => $finished, exit => ( $finished ? $? >> 8 : undef ), out => $out, err => $err };
}

ok( -f $BIN, $BIN.' exists' );

subtest '--embedding-model without --embedding-engine' => sub {
  my $dir = tempdir;
  my $run = run_bin('--dir', "$dir", '--embedding-model', 'x');
  ok( $run->{finished}, 'process ends' );
  is( $run->{exit}, 2, 'exit code 2' );
  is( $run->{out}, '', 'stdout empty' );
  like( $run->{err}, qr/--embedding-engine/, 'stderr names --embedding-engine' );
};

subtest '--embedding-url without --embedding-engine' => sub {
  my $dir = tempdir;
  my $run = run_bin('--dir', "$dir", '--embedding-url', 'http://localhost:1');
  ok( $run->{finished}, 'process ends' );
  is( $run->{exit}, 2, 'exit code 2' );
  is( $run->{out}, '', 'stdout empty' );
  like( $run->{err}, qr/--embedding-engine/, 'stderr names --embedding-engine' );
};

subtest '--embedding-engine ../Evil' => sub {
  my $dir = tempdir;
  my $run = run_bin('--dir', "$dir", '--embedding-engine', '../Evil');
  ok( $run->{finished}, 'process ends' );
  is( $run->{exit}, 2, 'exit code 2' );
  is( $run->{out}, '', 'stdout empty' );
  like( $run->{err}, qr/engine/i, 'stderr has a message about the engine' );
  unlike( $run->{err}, qr/Can't open perl script/, 'the program itself ran' );
};

done_testing;
