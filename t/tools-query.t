use strict;
use warnings;
use Test::More;

use FindBin;
use Path::Tiny qw( path );
use lib $FindBin::Bin.'/lib';

use MCP::Data::TestHelper qw(
  annotations_ok
  firma_definition
  kontakt_definition
  new_app
  tool_error
  tool_ok
  tools_by_name
);

# record_query and the full tool list, plan Task 7 (k9) Step 2.

sub ids {
  my ( $result ) = @_;
  return [ map { $_->{id} } @{ $result->{records} // [] } ];
}

# kontakt and firma from the design; five people, created in this order
# (ids 0001 to 0005), so that name order differs from id order.
sub setup {
  my ( $app, $backend, $dir ) = new_app();
  tool_ok( $app, 'type_define', firma_definition() );
  tool_ok( $app, 'type_define', kontakt_definition() );
  for my $firma (qw( analytical bletchley )) {
    tool_ok( $app, 'record_create', { type => 'firma', id => $firma, data => { name => ucfirst $firma } } );
  }
  my @people = (
    { name => 'Charles Babbage', geburtstag => '1791-12-26', firma => 'analytical', tags => [qw( london mechanik )] },
    { name => 'Ada Lovelace',    geburtstag => '1815-12-10', firma => 'analytical', tags => [qw( mathematik london )] },
    { name => 'Grace Hopper',    geburtstag => '1906-12-09', firma => 'analytical', tags => ['navy'] },
    { name => 'Alan Turing',     geburtstag => '1912-06-23', firma => 'bletchley',  tags => ['london'] },
    { name => 'Mary Somerville', geburtstag => '1780-12-26', firma => 'analytical', tags => ['edinburgh'] },
  );
  tool_ok( $app, 'record_create', { type => 'kontakt', data => $_ } ) for @people;
  return ( $app, $backend, $dir );
}

# The query from the design, "Abfrage".
my %example = (
  type   => 'kontakt',
  filter => {
    firma      => 'analytical',
    geburtstag => { lt => '1900-01-01' },
    tags       => { contains => 'london' },
  },
  sort   => [ { field => 'name', dir => 'asc' } ],
  limit  => 50,
  offset => 0,
);

subtest 'the example from the design' => sub {
  my ( $app ) = setup();
  my $result = tool_ok( $app, 'record_query', \%example );
  is_deeply( ids($result), [qw( 0002 0001 )], 'Ada Lovelace, then Charles Babbage' );
  is( $result->{total}, 2, 'total' );
  is_deeply( $result->{warnings}, [], 'no warnings' );
  is_deeply(
    $result->{records}[0],
    { type => 'kontakt', id => '0002', data => {
      name => 'Ada Lovelace', geburtstag => '1815-12-10', firma => 'analytical', tags => [qw( mathematik london )],
    } },
    'records are { type, id, data }',
  );

  my $page = tool_ok( $app, 'record_query', { %example, limit => 1 } );
  is_deeply( ids($page), ['0002'], 'limit 1' );
  is( $page->{total}, 2, 'total counts before limit' );

  # k17 (1): offset reaches the query through the tool.
  my $skipped = tool_ok( $app, 'record_query', { %example, offset => 1 } );
  is_deeply( ids($skipped), ['0001'], 'offset 1 skips Ada Lovelace' );
  is( $skipped->{total}, 2, 'total counts before offset' );
};

subtest 'invalid filter' => sub {
  my ( $app ) = setup();
  my $error = tool_error( $app, 'record_query', { type => 'kontakt', filter => { gibtsnicht => 'x' } },
    'invalid_filter', 'unknown field' );
  is_deeply( [ map { $_->{field} } @{ $error->{details} // [] } ], ['gibtsnicht'], 'details name the field' );

  $error = tool_error( $app, 'record_query', { type => 'kontakt', limit => 501 }, 'invalid_filter', 'limit 501' );
  is_deeply( [ map { $_->{field} } @{ $error->{details} // [] } ], ['limit'], 'details name limit' );
};

subtest 'a broken file is a warning, the rest are records' => sub {
  my ( $app, undef, $dir ) = setup();
  path( $dir, 'kontakt', 'kaputt.yaml' )->spew_utf8("name: [nicht geschlossen\n");

  my $result = tool_ok( $app, 'record_query', { type => 'kontakt' } );
  is_deeply( ids($result), [qw( 0001 0002 0003 0004 0005 )], 'all valid records, by id' );
  is( $result->{total}, 5, 'the broken file does not count' );
  is_deeply( [ map { $_->{id} } @{ $result->{warnings} // [] } ], ['kaputt'], 'warning names the id' );
  ok( length( ( $result->{warnings}[0] // {} )->{reason} // '' ), 'warning has a reason' );
};

# k20: a .yaml file named after no valid record id is no longer left out silently.
subtest 'a file with an invalid id as name is a warning' => sub {
  my ( $app, undef, $dir ) = setup();
  path( $dir, 'kontakt', 'Ada.yaml' )->spew_utf8("name: Ada\n");
  path( $dir, 'kontakt', 'x y.yaml' )->spew_utf8("name: X Y\n");

  my $result = tool_ok( $app, 'record_query', { type => 'kontakt' } );
  is_deeply( ids($result), [qw( 0001 0002 0003 0004 0005 )], 'all valid records, by id' );
  is( $result->{total}, 5, 'the misnamed files do not count' );
  is_deeply(
    [ sort { ( $a->{id} // '' ) cmp( $b->{id} // '' ) } @{ $result->{warnings} // [] } ],
    [
      { id => 'Ada', reason => 'file name is not a valid record id' },
      { id => 'x y', reason => 'file name is not a valid record id' },
    ],
    'record_query passes the warnings on',
  ) or diag( explain( $result->{warnings} ) );
};

subtest 'tools/list names nine tools with their annotations' => sub {
  my ( $app ) = new_app();
  my $tools = tools_by_name($app);
  is_deeply(
    [ sort keys %$tools ],
    [qw( record_create record_delete record_get record_query record_update type_define type_delete type_get type_list )],
    'nine tools, no record_search',
  );

  my %read_only = ( readOnlyHint => 1, destructiveHint => 0, idempotentHint => 1, openWorldHint => 0 );
  annotations_ok( $tools, $_, \%read_only ) for qw( type_list type_get record_get record_query );
  annotations_ok( $tools, 'type_define',
    { readOnlyHint => 0, destructiveHint => 0, idempotentHint => 1, openWorldHint => 0 } );
  annotations_ok( $tools, 'type_delete',
    { readOnlyHint => 0, destructiveHint => 1, idempotentHint => 0, openWorldHint => 0 } );
  annotations_ok( $tools, 'record_create',
    { readOnlyHint => 0, destructiveHint => 0, idempotentHint => 0, openWorldHint => 0 } );
  annotations_ok( $tools, 'record_update',
    { readOnlyHint => 0, destructiveHint => 0, idempotentHint => 1, openWorldHint => 0 } );
  # The plan leaves idempotentHint of record_delete open: it only has to be set.
  annotations_ok( $tools, 'record_delete',
    { readOnlyHint => 0, destructiveHint => 1, idempotentHint => undef, openWorldHint => 0 } );

  my $description = ( $tools->{record_query} // {} )->{description} // '';
  like( $description, qr/\b\Q$_\E\b/, 'record_query description names '.$_ )
    for qw( eq ne gt gte lt lte in contains exists );
};

subtest 'a ref to a deleted record is no warning' => sub {
  my ( $app ) = setup();
  tool_ok( $app, 'record_delete', { type => 'firma', id => 'bletchley' } );

  my $result = tool_ok( $app, 'record_query', { type => 'kontakt', filter => { firma => 'bletchley' } } );
  is_deeply( ids($result), ['0004'], 'record_query still returns Alan Turing' );
  is_deeply( $result->{warnings}, [], 'without a warning' );

  my $got = tool_ok( $app, 'record_get', { type => 'kontakt', id => '0004' } );
  is( $got->{record}{data}{firma}, 'bletchley', 'record_get returns it too' );
};

subtest 'type_define checks all 60 records' => sub {
  my ( $app ) = new_app();
  tool_ok( $app, 'type_define', { name => 'zahl', fields => { n => { type => 'string' } } } );
  tool_ok( $app, 'record_create', { type => 'zahl', data => { n => "$_" } }, 'record '.$_ ) for 1 .. 59;
  tool_ok( $app, 'record_create', { type => 'zahl', data => { n => 'x' } }, 'record 60' );

  my $error = tool_error( $app, 'type_define', { name => 'zahl', fields => { n => { type => 'integer' } } },
    'type_incompatible', 'the 60th record does not fit integer' );
  is_deeply( [ map { $_->{id} } @{ $error->{details} // [] } ], ['0060'], 'details name 0060' );
};

done_testing;
