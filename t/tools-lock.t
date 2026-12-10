use strict;
use warnings;
use Test::More;

use FindBin;
use JSON::MaybeXS qw( JSON );
use Path::Tiny qw( tempdir );
use lib $FindBin::Bin.'/lib';

use MCP::Data;
use MCP::Data::Test::FakeEmbedder;
use MCP::Data::TestHelper qw( tool_ok );

# record_search brings the vector index up to date before it searches, so it
# writes: it runs under the backend's write lock like every writing tool (k40,
# test gap from its review, k47).

#### A backend that logs its lock and its index writes

{
  package MCP::Data::Test::Backend::LockLog;
  use Moo;
  extends 'MCP::Data::Backend::YAML';

  # Each entry: [ $what, $lock_depth ] in the order they happened.
  has log => (
    is      => 'ro',
    default => sub { [] },
  );

  has _depth => (
    is      => 'rw',
    default => 0,
  );

  around with_write_lock => sub {
    my ( $orig, $self, $code ) = @_;
    push @{ $self->log }, [ 'lock', $self->_depth ];
    $self->_depth( $self->_depth + 1 );
    my @result = eval { $self->$orig($code) };
    my $err = $@;
    $self->_depth( $self->_depth - 1 );
    die $err if $err;
    return wantarray ? @result : $result[0];
  };

  for my $method (qw( put_vector reset_vectors delete_vector )) {
    around $method => sub {
      my ( $orig, $self, @args ) = @_;
      push @{ $self->log }, [ $method, $self->_depth ];
      return $self->$orig(@args);
    };
  }
}

my %VECTORS = (
  'title: Apfel' => [ 1, 0, 0 ],
  'title: Auto'  => [ 0, 0, 1 ],
  'obst'         => [ 1, 0, 0 ],
);

my $NOTIZ = {
  name   => 'notiz',
  fields => {
    title => { type => 'string', required => JSON->true },
  },
  embed => ['title'],
};

subtest 'record_search writes its index only under the write lock' => sub {
  my $dir      = tempdir;
  my $backend  = MCP::Data::Test::Backend::LockLog->new( dir => "$dir" );
  my $embedder = MCP::Data::Test::FakeEmbedder->new( vectors => \%VECTORS );
  my $app      = MCP::Data->new( backend => $backend, embedder => $embedder );

  tool_ok( $app, 'type_define', $NOTIZ );
  tool_ok( $app, 'record_create', { type => 'notiz', data => { title => 'Apfel' } } );
  # Written past MCP::Data, as by hand or by another program: not indexed yet,
  # so record_search has to put its vector into the index.
  $backend->create_record( 'notiz', undef, { title => 'Auto' } );

  @{ $backend->log } = ();
  my $found = tool_ok( $app, 'record_search', { type => 'notiz', text => 'obst' } );
  is( scalar @{ $found->{records} // [] }, 2, 'both records are found' );

  my @log    = @{ $backend->log };
  my @locks  = grep { $_->[0] eq 'lock' } @log;
  my @writes = grep { $_->[0] ne 'lock' } @log;
  is( scalar @locks, 1, 'record_search takes the write lock once' ) or diag explain \@log;
  ok( scalar @writes, 'record_search writes to the index' ) or diag explain \@log;
  is( scalar( grep { $_->[1] < 1 } @writes ), 0, 'every index write happens inside the lock' )
    or diag explain \@log;
};

done_testing;
