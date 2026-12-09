use strict;
use warnings;
use Test::More;
use JSON::MaybeXS qw( JSON );
use Scalar::Util qw( blessed );
use B ();

use MCP::Data::Type;
use MCP::Data::Filter;

# Typ "kontakt" aus dem Entwurf, dazu alter (integer) und aktiv (boolean).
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
  },
  embed => [qw( name tags )],
});

my $json = JSON->new->canonical(1)->allow_nonref(1);

sub build { MCP::Data::Filter->build( $type, $_[0] ) }

# Stirbt build() mit invalid_filter und nennt details das Feld? Mit $reason_re
# muss der Grund fuer dieses Feld zusaetzlich auf das Muster passen.
sub rejects {
  my ( $args, $field, $name, $reason_re ) = @_;
  my $f = eval { build($args) };
  my $err = $@;
  subtest $name => sub {
    ok !defined $f, 'no filter object';
    ok blessed($err) && $err->isa('MCP::Data::Error'), 'throws MCP::Data::Error'
      or return diag 'got: '.( defined $err ? $err : 'undef' );
    is $err->code, 'invalid_filter', 'code invalid_filter';
    ok ref $err->details eq 'ARRAY', 'details is a list'
      or return;
    ok( ( grep { ref $_ eq 'HASH' && defined $_->{field} && $_->{field} eq $field && defined $_->{reason} } @{ $err->details } ),
      'details names field '.$field )
      or diag explain $err->details;
    ok( ( grep { $_->{field} eq $field && $_->{reason} =~ $reason_re } @{ $err->details } ),
      'reason for '.$field.' matches '.$reason_re )
      or diag explain $err->details
      if defined $reason_re;
  };
}

#### Gleichheit

{
  my $f = build({ filter => { firma => 'analytical' } });
  is_deeply $f->conditions, [ { field => 'firma', op => 'eq', value => 'analytical' } ],
    '{ firma => analytical } is one eq condition';
}

#### Mehrere Operatoren, Werte auf den Feldtyp normalisiert

{
  my $f = build({ filter => { alter => { gte => '18', lt => 65 } } });
  my @c = sort { $a->{op} cmp $b->{op} } @{ $f->conditions };
  is scalar @c, 2, 'two conditions';
  is_deeply [ map { [ $_->{field}, $_->{op} ] } @c ], [ [ 'alter', 'gte' ], [ 'alter', 'lt' ] ],
    'gte and lt on alter';
  is $json->encode( $c[0]{value} ), '18', 'gte "18" normalized to number 18';
  is $json->encode( $c[1]{value} ), '65', 'lt 65 stays number 65';
}

#### Abgelehnte Filter

rejects({ filter => { foo => 'x' } }, 'foo', 'unknown field');
rejects({ filter => { name => { like => 'A%' } } }, 'name', 'unknown operator like');
rejects({ filter => { aktiv => { gt => 0 } } }, 'aktiv', 'gt on boolean');
rejects({ filter => { tags => { gt => 'a' } } }, 'tags', 'gt on list');
rejects({ filter => { firma => { gt => 'a' } } }, 'firma', 'gt on ref');
rejects({ filter => { tags => 'london' } }, 'tags', 'plain equality on list');
rejects({ filter => { tags => { eq => 'london' } } }, 'tags', 'eq on list');
rejects({ filter => { tags => { ne => 'london' } } }, 'tags', 'ne on list');
rejects({ filter => { tags => { in => ['london'] } } }, 'tags', 'in on list');
rejects({ filter => { firma => { in => 'analytical' } } }, 'firma', 'in with a non-list');
rejects({ filter => { alter => { contains => 1 } } }, 'alter', 'contains on integer');
rejects({ filter => { id => { contains => '00' } } }, 'id', 'contains on id');
rejects({ filter => { id => { exists => 1 } } }, 'id', 'exists on id');
rejects({ filter => { alter => { gt => 'abc' } } }, 'alter', 'gt "abc" on integer');

rejects({ sort => [ { field => 'foo' } ] }, 'sort', 'sort on unknown field');
rejects({ sort => [ { field => 'name', dir => 'up' } ] }, 'sort', 'sort dir up');
rejects({ sort => [ { field => 'tags' } ] }, 'sort', 'sort on list field');

#### Sortierung

{
  is_deeply build({})->sort, [ { field => 'id', dir => 'asc' } ], 'no sort: id asc';
  is_deeply build({ sort => [ { field => 'name' } ] })->sort, [ { field => 'name', dir => 'asc' } ],
    'sort dir defaults to asc';
  is_deeply build({ sort => [ { field => 'geburtstag', dir => 'desc' }, { field => 'id', dir => 'asc' } ] })->sort,
    [ { field => 'geburtstag', dir => 'desc' }, { field => 'id', dir => 'asc' } ],
    'explicit sort kept in order';
}

#### limit / offset (Review Focus 3)

{
  my $f = build({});
  is $f->limit, 50, 'limit defaults to 50';
  is $f->offset, 0, 'offset defaults to 0';
  is_deeply $f->conditions, [], 'no filter: no conditions';
  is build({ limit => 500 })->limit, 500, 'limit 500 accepted';
}

rejects({ limit => $_ }, 'limit', 'limit '.$_) for 501, 0, -1, 1.5, 'viele';
rejects({ offset => $_ }, 'offset', 'offset '.$_) for -1, 1.5, 'viele';

#### Review 1 (k5): Ueberlauf, Strings, Sort-Schluessel, leere in-Liste

# Riesige Zahlen duerfen nicht als Inf/1e+20 durchrutschen.
for my $big ( '9' x 400, '99999999999999999999' ) {
  my $label = length($big).' digits';
  rejects({ offset => $big }, 'offset', 'offset with '.$label);
  rejects({ limit  => $big }, 'limit',  'limit with '.$label);
}

{
  my $f = build({ limit => '50' });
  # Flags auf einer Kopie, bevor ein Vergleich hier sie veraendert: eine Zahl
  # ohne String-Teil, sonst wurde der String nur nebenbei numifiziert.
  # Vor 5.36 setzt schon das "$n" in _build_count POK auf der Zahl.
  my $flags = B::svref_2object( \( my $copy = $f->limit ) )->FLAGS;
  SKIP: {
    skip 'number/string flags only distinguishable on perl 5.36+', 1 if $] < 5.036;
    ok( ( $flags & ( B::SVf_IOK | B::SVf_NOK ) ) && !( $flags & B::SVf_POK ),
      'limit "50" stored as number, not as string' )
      or diag sprintf 'flags 0x%x', $flags;
  }
  is $f->limit, 50, 'limit "50" (string) accepted as 50';
}

rejects({ sort => [ { field => 'name', dir => 'asc', foo => 1 } ] }, 'sort', 'unknown key in sort entry');

{
  my $f = build({ filter => { firma => { in => [] } } });
  is_deeply $f->conditions, [ { field => 'firma', op => 'in', value => [] } ], 'in => [] accepted';
  my $records = [
    { id => 'k1', data => { name => 'Anna', firma => 'analytical' } },
    { id => 'k2', data => { name => 'Ben' } },
  ];
  ok !$f->matches( $records->[0]{id}, $records->[0]{data} ), 'in => [] does not match a record with the field';
  my ( $page, $total ) = $f->apply($records);
  is_deeply $page, [], 'in => [] applies to no records';
  is $total, 0, 'in => [] total 0';
}

# Gueltige Werte, damit der Operatorcheck ablehnt und nicht der Wertcheck.
my $contains_not_allowed = qr/\Aoperator contains is not allowed on /;
rejects({ filter => { aktiv      => { contains => 1 } } },            'aktiv',      'contains on boolean', $contains_not_allowed);
rejects({ filter => { firma      => { contains => 'x' } } },          'firma',      'contains on ref',     $contains_not_allowed);
rejects({ filter => { geburtstag => { contains => '1815-12-10' } } }, 'geburtstag', 'contains on date',    $contains_not_allowed);

# Unbekannte Schluessel oberhalb von filter werden ignoriert (Entscheidung;
# die Tippfehlerpruefung im Server ist eine eigene Karte).
{
  my $f = eval { build({ type => 'x', filters => { foo => 1 }, filter => {} }) };
  ok defined $f, 'unknown top-level keys (type, filters) are ignored'
    or diag $@;
}

done_testing;
