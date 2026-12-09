use strict;
use warnings;
use Test::More;

use MCP::Data::Type;
use MCP::Data::Filter;

# Typ "kontakt" aus dem Entwurf, dazu alter (integer), aktiv (boolean) und
# ort (string, für contains auf Text).
my $type = MCP::Data::Type->from_definition({
  name        => 'kontakt',
  description => 'Menschen, mit denen wir zu tun haben',
  fields      => {
    name       => { type => 'string', required => 1 },
    geburtstag => { type => 'date' },
    firma      => { type => 'ref', ref_type => 'firma' },
    tags       => { type => 'list', items => 'string' },
    alter      => { type => 'integer' },
    aktiv      => { type => 'boolean' },
    ort        => { type => 'string' },
  },
  embed => [qw( name tags )],
});

# Fünf feste Datensätze; 0004 ohne geburtstag, 0005 ohne tags.
# alter 9 und 10: numerisch 9 < 10, als Text "10" lt "9".
# Absichtlich nicht nach Id geordnet, damit die Sortierung etwas zu tun hat.
my %raw = (
  '0001' => {
    name => 'Ada Lovelace', geburtstag => '1815-12-10', firma => 'analytical',
    tags => [qw( mathematik london )], alter => 36, aktiv => 1, ort => 'london',
  },
  '0002' => {
    name => 'Charles Babbage', geburtstag => '1791-12-26', firma => 'analytical',
    tags => [qw( mathematik erfinder )], alter => 79, aktiv => 0, ort => 'Teignmouth',
  },
  '0003' => {
    name => 'Grace Hopper', geburtstag => '1906-12-09', firma => 'navy',
    tags => [qw( informatik )], alter => 9, aktiv => 1, ort => 'New York',
  },
  '0004' => {
    name => 'Alan Turing', firma => 'bletchley',
    tags => [qw( informatik london )], alter => 10, aktiv => 0, ort => 'Greater London',
  },
  '0005' => {
    name => 'Konrad Zuse', geburtstag => '1910-06-22', firma => 'zuse_kg',
    alter => 85, aktiv => 1, ort => 'Berlin',
  },
);

# Daten so, wie ein Backend sie liefert: normalisiert durch den Typ.
my @records = map { { id => $_, data => $type->check_record( $raw{$_} ) } }
  qw( 0003 0005 0001 0004 0002 );

sub run_filter {
  my ( $args ) = @_;
  my $f = MCP::Data::Filter->build( $type, $args );
  my ( $page, $total ) = $f->apply( [@records] );
  return ( [ map { $_->{id} } @$page ], $total );
}

sub ids_for {
  my ( $filter, $expect, $name ) = @_;
  my ( $ids ) = run_filter({ filter => $filter });
  is_deeply $ids, $expect, $name
    or diag explain $ids;
}

#### Je Operator

ids_for({ firma => 'analytical' },                  [qw( 0001 0002 )],           'plain equality');
ids_for({ firma => { eq => 'analytical' } },        [qw( 0001 0002 )],           'eq');
ids_for({ firma => { ne => 'analytical' } },        [qw( 0003 0004 0005 )],      'ne');
ids_for({ alter => { gt => 36 } },                  [qw( 0002 0005 )],           'gt');
ids_for({ alter => { gte => 36 } },                 [qw( 0001 0002 0005 )],      'gte');
ids_for({ alter => { lt => 36 } },                  [qw( 0003 0004 )],           'lt');
ids_for({ alter => { lte => 36 } },                 [qw( 0001 0003 0004 )],      'lte');
ids_for({ firma => { in => [qw( navy bletchley )] } }, [qw( 0003 0004 )],        'in');
ids_for({ ort => { contains => 'LOND' } },          [qw( 0001 0004 )],           'contains on string: substring, case-insensitive');
ids_for({ tags => { contains => 'london' } },       [qw( 0001 0004 )],           'contains on list: element equal');
ids_for({ tags => { contains => 'lond' } },         [],                          'contains on list: no substring match');
ids_for({ geburtstag => { exists => 1 } },          [qw( 0001 0002 0003 0005 )], 'exists true');
ids_for({ geburtstag => { exists => 0 } },          [qw( 0004 )],                'exists false');

#### Mehrere Bedingungen gelten gemeinsam

ids_for({ alter => { gte => 10, lt => 80 } },       [qw( 0001 0002 0004 )],      'two operators on one field');
ids_for({ firma => 'analytical', tags => { contains => 'london' } }, [qw( 0001 )], 'two fields: AND');

#### Fehlendes Feld: nur exists false trifft

ids_for({ geburtstag => { ne => '1815-12-10' } },   [qw( 0002 0003 0005 )],      'missing field: ne does not match');
ids_for({ geburtstag => { lt => '1900-01-01' } },   [qw( 0001 0002 )],           'missing field: lt does not match');
ids_for({ geburtstag => { in => [qw( 1815-12-10 1906-12-09 )] } }, [qw( 0001 0003 )], 'missing field: in does not match');
ids_for({ tags => { contains => 'mathematik' } },   [qw( 0001 0002 )],           'missing list field: contains does not match');
ids_for({ tags => { exists => 0 } },                [qw( 0005 )],                'missing list field: exists false matches');

#### Pseudofeld id

ids_for({ id => { in => [qw( 0001 0003 )] } },      [qw( 0001 0003 )],           'id in');
ids_for({ id => { gt => '0002' } },                 [qw( 0003 0004 0005 )],      'id gt');

#### Vergleich nach Feldtyp

ids_for({ alter => { lt => 10 } },                  [qw( 0003 )],                'integer compared numerically: 9 < 10');
ids_for({ alter => { gt => 9 } },                   [qw( 0001 0002 0004 0005 )], 'integer compared numerically: 10 > 9');
ids_for({ geburtstag => { gt => '1900-01-01' } },   [qw( 0003 0005 )],           'date compared as text');

#### matches

{
  my $f = MCP::Data::Filter->build( $type, { filter => { alter => { lt => 10 } } } );
  ok $f->matches( '0003', $type->check_record( $raw{'0003'} ) ), 'matches: hit';
  ok !$f->matches( '0004', $type->check_record( $raw{'0004'} ) ), 'matches: miss';
  my $by_id = MCP::Data::Filter->build( $type, { filter => { id => '0002' } } );
  ok $by_id->matches( '0002', $type->check_record( $raw{'0002'} ) ), 'matches: id taken from argument';
  ok !$by_id->matches( '0001', $type->check_record( $raw{'0001'} ) ), 'matches: other id misses';
}

#### Sortierung

{
  my ( $ids ) = run_filter({});
  is_deeply $ids, [qw( 0001 0002 0003 0004 0005 )], 'no sort: id ascending';

  ( $ids ) = run_filter({ sort => [ { field => 'geburtstag', dir => 'desc' } ] });
  is_deeply $ids, [qw( 0005 0003 0001 0002 0004 )], 'geburtstag desc: record without it last';

  ( $ids ) = run_filter({ sort => [ { field => 'geburtstag', dir => 'asc' } ] });
  is_deeply $ids, [qw( 0002 0001 0003 0005 0004 )], 'geburtstag asc: record without it last';

  ( $ids ) = run_filter({ sort => [ { field => 'firma' } ] });
  is_deeply $ids, [qw( 0001 0002 0004 0003 0005 )], 'firma asc: tie broken by id ascending';

  ( $ids ) = run_filter({ sort => [ { field => 'firma', dir => 'desc' } ] });
  is_deeply $ids, [qw( 0005 0003 0004 0001 0002 )], 'firma desc: tie still broken by id ascending';

  ( $ids ) = run_filter({ sort => [ { field => 'alter' } ] });
  is_deeply $ids, [qw( 0003 0004 0001 0002 0005 )], 'integer sorted numerically';
}

#### limit / offset

{
  my ( $ids, $total ) = run_filter({
    filter => { geburtstag => { exists => 1 } },
    limit  => 2,
    offset => 1,
  });
  is_deeply $ids, [qw( 0002 0003 )], 'limit 2 offset 1: two records after the first';
  is $total, 4, 'total counts hits before limit/offset';

  ( $ids, $total ) = run_filter({ limit => 2, offset => 4 });
  is_deeply $ids, [qw( 0005 )], 'offset near the end: rest only';
  is $total, 5, 'total unaffected by offset';
}

done_testing;
