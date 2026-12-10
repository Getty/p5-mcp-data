package MCP::Data::Test::Fork;

# Child processes for the lock and concurrency tests (k40), each with a time
# limit so a test that would deadlock fails instead of hanging.

use strict;
use warnings;

use Carp qw( croak );
use Config;
use Exporter qw( import );
use POSIX qw( WNOHANG _exit );
use Time::HiRes qw( sleep time );

our @EXPORT_OK = qw(
  can_fork
  start_child
  wait_children
  wait_for
);

# A reason to skip, or undef when fork and a real flock are there.
sub can_fork {
  return 'fork is not available' unless $Config{d_fork};
  return 'flock is not available' unless $Config{d_flock};
  return;
}

# Forks a child that runs $code; its return value (a number) becomes the exit
# status, an exception exits with 255 and prints it to stderr. Returns the pid.
sub start_child {
  my ( $code ) = @_;
  my $pid = fork;
  croak __PACKAGE__.'->start_child cannot fork: '.$! unless defined $pid;
  return $pid if $pid;
  my $status = eval { $code->() };
  unless ( defined $status ) {
    print STDERR 'child '.$$.' died: '.( $@ // 'no status' );
    $status = 255;
  }
  # _exit: no END blocks, no File::Temp cleanup of the parent's directories.
  _exit( $status =~ /\A[0-9]+\z/ ? $status : 254 );
}

# { $pid => $exit_status } for every pid; a child still running after
# $timeout seconds is killed and gets the status 'timeout'.
sub wait_children {
  my ( $timeout, @pids ) = @_;
  my %open     = map { $_ => 1 } @pids;
  my %status;
  my $deadline = time + $timeout;
  while ( %open && time < $deadline ) {
    for my $pid ( keys %open ) {
      my $got = waitpid( $pid, WNOHANG );
      next unless $got == $pid || $got == -1;
      $status{$pid} = $got == -1 ? 'lost' : $? >> 8;
      delete $open{$pid};
    }
    sleep 0.02 if %open;
  }
  for my $pid ( keys %open ) {
    kill KILL => $pid;
    waitpid( $pid, 0 );
    $status{$pid} = 'timeout';
  }
  return \%status;
}

# True once $check returns true, false after $timeout seconds.
sub wait_for {
  my ( $timeout, $check ) = @_;
  my $deadline = time + $timeout;
  while ( time < $deadline ) {
    return 1 if $check->();
    sleep 0.02;
  }
  return $check->() ? 1 : 0;
}

1;
