use strict;
use warnings;
use Test::More;

use FindBin;
use Fcntl qw( :flock );
use Path::Tiny qw( path tempdir );
use Scalar::Util qw( blessed refaddr );
use lib $FindBin::Bin.'/lib';

use MCP::Data;
use MCP::Data::Backend::YAML;
use MCP::Data::Error;
use MCP::Data::TestHelper qw( firma_definition tool_ok );
use MCP::Data::Test::Fork qw( can_fork start_child wait_children wait_for );

# The YAML backend's write lock, plan Aufgabe 3 (k40): with_write_lock($code)
# runs $code under an exclusive flock on <dir>/.lock, re-entrant within one
# process, and gives back what $code returns.

if ( my $reason = can_fork() ) {
  plan skip_all => $reason;
}

# Every wait below is bounded on its own, and an ordinary run takes a few seconds. If
# several of them ran out, their bounds would add up to more than 30 s: this guard then
# ends the file, so a hung run is cut off whole.
alarm 30;

sub backend_on {
  my ( $dir ) = @_;
  return MCP::Data::Backend::YAML->new( dir => $dir );
}

# True when this process can take the lock file at once, i.e. nobody holds it.
sub lock_is_free {
  my ( $dir ) = @_;
  open my $fh, '>>', path( $dir, '.lock' )->stringify or return 0;
  my $free = flock( $fh, LOCK_EX | LOCK_NB ) ? 1 : 0;
  close $fh;
  return $free;
}

# Lets a child hold the lock until the parent creates $file (at most 20 s).
sub hold_until {
  my ( $file ) = @_;
  wait_for( 20, sub { -e $file } );
}

subtest 'with_write_lock returns what the code returns' => sub {
  my $dir     = tempdir;
  my $backend = backend_on($dir);
  can_ok( $backend, 'with_write_lock' ) or return;

  my $scalar = $backend->with_write_lock( sub { 42 } );
  is( $scalar, 42, 'scalar context: the value' );

  my @list = $backend->with_write_lock( sub { ( 'a', 'b', 'c' ) } );
  is_deeply( \@list, [qw( a b c )], 'list context: the whole list' );

  my @empty = $backend->with_write_lock( sub { return } );
  is_deeply( \@empty, [], 'a bare return gives an empty list' );

  my $ran = 0;
  $backend->with_write_lock( sub { $ran++ } );
  is( $ran, 1, 'the code runs exactly once' );

  ok( -f path( $dir, '.lock' ), 'the lock file is <dir>/.lock' );
  ok( lock_is_free($dir), 'the lock is free again afterwards' );
};

subtest 'an exception passes through unchanged and frees the lock' => sub {
  my $dir     = tempdir;
  my $backend = backend_on($dir);
  can_ok( $backend, 'with_write_lock' ) or return;

  my $ok = eval { $backend->with_write_lock( sub { die "boom\n" } ); 1 };
  ok( !$ok, 'with_write_lock dies when the code dies' );
  is( $@, "boom\n", 'with the same text' );
  ok( lock_is_free($dir), 'the lock is free after a die' );

  my $error = MCP::Data::Error->new( code => 'record_exists', message => 'record "0001" exists already' );
  eval { $backend->with_write_lock( sub { die $error } ) };
  ok( blessed $@ && refaddr $@ == refaddr $error, 'an error object comes out as the same object' );
  ok( lock_is_free($dir), 'the lock is free after an error object' );

  is( scalar $backend->with_write_lock( sub { 'again' } ), 'again', 'the lock can be taken again' );
};

subtest 'nested calls in one process' => sub {
  my $dir     = tempdir;
  my $backend = backend_on($dir);
  can_ok( $backend, 'with_write_lock' ) or return;
  my $marks = tempdir;

  # A second flock on a fresh handle in the same process would wait for itself:
  # run in a child, so a deadlock is a timeout, not a hanging test.
  my $pid = start_child( sub {
    my $got = $backend->with_write_lock( sub {
      my $inner = $backend->with_write_lock( sub { 'inner' } );
      $marks->child('after_inner')->spew($inner);
      hold_until( $marks->child('release') );
      return $inner.'+outer';
    } );
    $marks->child('result')->spew($got);
    return 0;
  } );

  ok( wait_for( 10, sub { -e $marks->child('after_inner') } ), 'the inner call returns inside the outer one' );
  ok( !lock_is_free($dir), 'the lock is still held after the inner call returned' );
  $marks->child('release')->touch;

  my $status = wait_children( 15, $pid );
  is( $status->{$pid}, 0, 'the child finished' );
  is( ( -e $marks->child('result') ? $marks->child('result')->slurp : undef ), 'inner+outer',
    'both calls give their results' );
  ok( lock_is_free($dir), 'the lock is free after the outer call' );
};

subtest 'a second process waits while the first holds the lock' => sub {
  my $dir = tempdir;
  can_ok( 'MCP::Data::Backend::YAML', 'with_write_lock' ) or return;
  my $marks = tempdir;

  # Each child builds its own backend, as a second server would.
  my $first = start_child( sub {
    backend_on($dir)->with_write_lock( sub {
      $marks->child('first_holds')->touch;
      hold_until( $marks->child('release') );
      $marks->child('first_done')->touch;
    } );
    return 0;
  } );
  ok( wait_for( 10, sub { -e $marks->child('first_holds') } ), 'the first process holds the lock' );
  ok( !lock_is_free($dir), 'the lock file is locked' );

  my $second = start_child( sub {
    backend_on($dir)->with_write_lock( sub {
      $marks->child('second_got')->spew( -e $marks->child('first_done') ? 'after' : 'before' );
    } );
    return 0;
  } );

  ok( !wait_for( 1.5, sub { -e $marks->child('second_got') } ), 'the second process does not get the lock meanwhile' );
  $marks->child('release')->touch;

  my $status = wait_children( 15, $first, $second );
  is( $status->{$first},  0, 'the first process finished' );
  is( $status->{$second}, 0, 'the second process finished' );
  is( ( -e $marks->child('second_got') ? $marks->child('second_got')->slurp : undef ), 'after',
    'the second process ran its code after the first released the lock' );
};

subtest 'after a die the next call locks again' => sub {
  my $dir = tempdir;
  can_ok( 'MCP::Data::Backend::YAML', 'with_write_lock' ) or return;
  my $marks = tempdir;

  # One backend object: its code dies once, then it takes the lock anew. Were
  # the re-entry flag left set by the die, the new call would run its code
  # without locking, and the second process would not have to wait.
  my $first = start_child( sub {
    my $backend = backend_on($dir);
    eval { $backend->with_write_lock( sub { die "boom\n" } ) };
    return 2 unless $@ eq "boom\n";
    $backend->with_write_lock( sub {
      $marks->child('first_holds')->touch;
      hold_until( $marks->child('release') );
      $marks->child('first_done')->touch;
    } );
    return 0;
  } );
  ok( wait_for( 10, sub { -e $marks->child('first_holds') } ), 'the first process is in its new call' );
  ok( !lock_is_free($dir), 'the new call holds the lock file' );

  my $second = start_child( sub {
    backend_on($dir)->with_write_lock( sub {
      $marks->child('second_got')->spew( -e $marks->child('first_done') ? 'after' : 'before' );
    } );
    return 0;
  } );

  ok( !wait_for( 1.5, sub { -e $marks->child('second_got') } ), 'the second process does not get the lock meanwhile' );
  $marks->child('release')->touch;

  my $status = wait_children( 15, $first, $second );
  is( $status->{$first},  0, 'the first process finished' );
  is( $status->{$second}, 0, 'the second process finished' );
  is( ( -e $marks->child('second_got') ? $marks->child('second_got')->slurp : undef ), 'after',
    'the second process ran its code after the first released the lock' );
};

subtest 'a lock held by a process that died is free' => sub {
  my $dir = tempdir;
  can_ok( 'MCP::Data::Backend::YAML', 'with_write_lock' ) or return;
  my $marks = tempdir;

  my $pid = start_child( sub {
    backend_on($dir)->with_write_lock( sub {
      $marks->child('holds')->touch;
      kill KILL => $$;
    } );
    return 0;
  } );
  wait_children( 15, $pid );
  ok( -e $marks->child('holds'), 'the child took the lock' );
  ok( lock_is_free($dir), 'the lock is free once the holder is gone' );
};

subtest 'without the lock the code does not run' => sub {
  my $dir     = tempdir;
  my $backend = backend_on($dir);
  can_ok( $backend, 'with_write_lock' ) or return;
  # A directory where the lock file belongs: it cannot be opened for locking.
  path( $dir, '.lock' )->mkpath;

  my $ran = 0;
  my $ok  = eval { $backend->with_write_lock( sub { $ran++ } ); 1 };
  ok( !$ok, 'with_write_lock dies' );
  is( $ran, 0, 'the code did not run' );
};

subtest 'the lock file is no type and no warning' => sub {
  my $dir     = tempdir;
  my $backend = backend_on($dir);
  can_ok( $backend, 'with_write_lock' ) or return;
  my $app = MCP::Data->new( backend => $backend );

  tool_ok( $app, 'type_define', firma_definition() );
  tool_ok( $app, 'record_create', { type => 'firma', data => { name => 'Analytical Engine' } } );
  $backend->with_write_lock( sub { 1 } );
  ok( -f path( $dir, '.lock' ), 'the lock file exists' );

  is_deeply( $backend->type_names, ['firma'], 'type_names lists only the type' );
  my $list = tool_ok( $app, 'type_list', {} );
  is_deeply( [ map { $_->{name} } @{ $list->{types} // [] } ], ['firma'], 'type_list shows only the type' );
  is_deeply( $list->{warnings} // [], [], 'type_list has no warning' );

  my $query = tool_ok( $app, 'record_query', { type => 'firma' } );
  is( scalar @{ $query->{records} // [] }, 1, 'record_query finds the record' );
  is_deeply( $query->{warnings} // [], [], 'record_query has no warning' );
};

done_testing;
