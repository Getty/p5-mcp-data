use strict;
use warnings;
use Test::More;

use FindBin;
use JSON::MaybeXS qw( JSON );
use Path::Tiny qw( path tempdir );
use YAML::PP;
use lib $FindBin::Bin.'/lib';

use MCP::Data;
use MCP::Data::Backend::YAML;
use MCP::Data::TestHelper qw( firma_definition json_text tool_ok );
use MCP::Data::Test::Fork qw( can_fork start_child wait_children wait_for );

# Several server processes on one YAML directory, plan Aufgabe 3 (k40): with
# the write lock around every writing tool no record is lost or overwritten.

if ( my $reason = can_fork() ) {
  plan skip_all => $reason;
}

my $PROCESSES = 4;
my $CREATES   = 150;
my $FIELDS    = 60;

sub app_on {
  my ( $dir ) = @_;
  return MCP::Data->new( backend => MCP::Data::Backend::YAML->new( dir => $dir ) );
}

# Starts one child per code ref; all wait for a common start signal, so their
# work overlaps. Returns { $pid => $status } once all are done.
sub run_together {
  my ( $marks, $timeout, @codes ) = @_;
  my @pids;
  for my $n ( 0 .. $#codes ) {
    push @pids, start_child( sub {
      $marks->child( 'ready_'.$n )->touch;
      wait_for( 20, sub { -e $marks->child('go') } ) or return 3;
      return $codes[$n]->();
    } );
  }
  wait_for( 20, sub { !grep { !-e $marks->child( 'ready_'.$_ ) } 0 .. $#codes } );
  $marks->child('go')->touch;
  return wait_children( $timeout, @pids );
}

# The record files of a type directory: <id>.yaml without _type and _index.
sub record_files {
  my ( $dir ) = @_;
  return grep { $_->basename =~ /\A[^._].*\.yaml\z/ } path($dir)->children;
}

subtest 'record_create without id from '.$PROCESSES.' processes' => sub {
  my $dir   = tempdir;
  my $marks = tempdir;
  tool_ok( app_on($dir), 'type_define', firma_definition() );

  my @codes = map {
    my $n = $_;
    sub {
      my $app = app_on($dir);
      my ( %ids, @errors );
      for my $i ( 1 .. $CREATES ) {
        my $name = 'p'.$n.'-'.$i;
        my $res  = $app->call_tool( record_create => { type => 'firma', data => { name => $name } } );
        if ( $res->{ok} ) { $ids{$name} = $res->{result}{record}{id} }
        else              { push @errors, $res->{error} }
      }
      $marks->child( 'result_'.$n )->spew( json_text( { ids => \%ids, errors => \@errors } ) );
      return 0;
    };
  } 1 .. $PROCESSES;

  my $status = run_together( $marks, 120, @codes );
  is_deeply( [ sort values %$status ], [ (0) x $PROCESSES ], 'every process finished' )
    or diag( json_text($status) );

  my ( %created, @errors );
  for my $n ( 1 .. $PROCESSES ) {
    my $file   = $marks->child( 'result_'.$n );
    my $result = -e $file ? JSON->new->decode( $file->slurp ) : { ids => {}, errors => ['no result'] };
    push @errors, @{ $result->{errors} };
    %created = ( %created, %{ $result->{ids} } );
  }
  is_deeply( \@errors, [], 'no record_create failed' ) or diag( json_text( [ @errors[ 0 .. 2 ] ] ) );

  my $total = $PROCESSES * $CREATES;
  my %by_id;
  push @{ $by_id{ $created{$_} } }, $_ for keys %created;
  is( scalar keys %created, $total, $total.' records reported as created' );
  is( scalar keys %by_id,   $total, 'every one got its own id' )
    or diag( 'ids given more than once: '.scalar( grep { @{ $by_id{$_} } > 1 } keys %by_id ) );
  is( scalar( record_files( path( $dir, 'firma' ) ) ), $total, $total.' record files' );

  my $app  = app_on($dir);
  my @lost = grep {
    my $res = $app->call_tool( record_get => { type => 'firma', id => $created{$_} } );
    !( $res->{ok} && $res->{result}{record}{data}{name} eq $_ );
  } sort keys %created;
  is( scalar @lost, 0, 'every record reads back with the data it was created with' )
    or diag( 'lost or overwritten: '.scalar(@lost).', e.g. '.join( ', ', @lost[ 0 .. ( $#lost < 4 ? $#lost : 4 ) ] ) );
};

subtest 'record_update of one record from two processes' => sub {
  my $dir   = tempdir;
  my $marks = tempdir;
  my @a     = map { 'a'.$_ } 1 .. $FIELDS;
  my @b     = map { 'b'.$_ } 1 .. $FIELDS;
  my $app   = app_on($dir);
  tool_ok( $app, 'type_define', {
    name   => 'zaehler',
    fields => {
      name => { type => 'string', required => JSON->true },
      map { $_ => { type => 'integer' } } @a, @b,
    },
  } );
  tool_ok( $app, 'record_create', { type => 'zaehler', id => 'eins', data => { name => 'eins' } } );

  # Each process sets its own fields one by one: a field is set once, so a
  # read-merge-write that overtakes another one loses that field for good.
  my @codes = map {
    my $fields = $_;
    sub {
      my $app = app_on($dir);
      my $failed = 0;
      for my $i ( 0 .. $#$fields ) {
        my $res = $app->call_tool( record_update => { type => 'zaehler', id => 'eins', data => { $fields->[$i] => $i + 1 } } );
        $failed++ unless $res->{ok};
      }
      return $failed ? 1 : 0;
    };
  } \@a, \@b;

  my $status = run_together( $marks, 120, @codes );
  is_deeply( [ sort values %$status ], [ 0, 0 ], 'both processes finished, every update succeeded' )
    or diag( json_text($status) );

  my $file = path( $dir, 'zaehler', 'eins.yaml' );
  my @docs = eval { YAML::PP->new->load_string( $file->slurp_utf8 ) };
  is( $@, '', 'the record file is valid YAML' );
  is( scalar @docs, 1, 'with one document' );
  my $data = $docs[0] // {};
  ok( eval { MCP::Data::Backend::YAML->new( dir => $dir )->load_type('zaehler')->check_record($data); 1 },
    'the record fits its type' ) or diag($@);

  my %want = ( name => 'eins', map( { $a[$_] => $_ + 1 } 0 .. $#a ), map( { $b[$_] => $_ + 1 } 0 .. $#b ) );
  my @missing = grep { ( $data->{$_} // '' ) ne $want{$_} } sort keys %want;
  is( scalar @missing, 0, 'no update was lost' )
    or diag( 'lost: '.join( ', ', @missing ) );
};

done_testing;
