use strict;
use warnings;
use Test::More;
use Scalar::Util qw( blessed );
use JSON::MaybeXS;

use MCP::Data::Type;

# Definitions arrive as JSON from a client; build them the same way, so
# `required: true` is a JSON boolean as in the design's "Typen" example.
my $json = JSON::MaybeXS->new( canonical => 1 );

my $kontakt_json = <<'JSON';
{
  "name": "kontakt",
  "description": "Menschen, mit denen wir zu tun haben",
  "fields": {
    "name":       { "type": "string", "required": true },
    "geburtstag": { "type": "date" },
    "firma":      { "type": "ref", "ref_type": "firma" },
    "tags":       { "type": "list", "items": "string" }
  },
  "embed": ["name", "tags"]
}
JSON

sub kontakt { $json->decode($kontakt_json) }

sub error_of {
  my ( $code ) = @_;
  my $err;
  eval { $code->(); 1 } or $err = $@;
  return $err;
}

#### accepted

my $type = MCP::Data::Type->from_definition( kontakt() );
ok( blessed($type) && $type->isa('MCP::Data::Type'), 'kontakt definition accepted' );
is( $type->name, 'kontakt', 'name' );
# Compared as canonical JSON strings: is_deeply would let `required => 1`
# pass for `required: true`, the encoded text does not.
is(
  $json->encode( $type->to_definition ),
  $json->encode( kontakt() ),
  'to_definition returns the definition unchanged (required stays JSON true)',
);
is_deeply( $type->ref_fields, { firma => 'firma' }, 'ref_fields' );

#### invalid_name

for my $bad ( 'Kontakt', '1a', 'a-b', '../x', '', 'a' x 65 ) {
  my $def = kontakt();
  $def->{name} = $bad;
  my $err = error_of( sub { MCP::Data::Type->from_definition($def) } );
  ok( blessed($err) && $err->isa('MCP::Data::Error'), 'type name "'.$bad.'" rejected with an error object' );
  is( blessed($err) ? $err->code : $err, 'invalid_name', 'type name "'.$bad.'" is invalid_name' );
  ok( !MCP::Data::Type->valid_name($bad), 'valid_name false for "'.$bad.'"' );
}
ok( MCP::Data::Type->valid_name('kontakt'), 'valid_name true for "kontakt"' );
ok( MCP::Data::Type->valid_name( 'a' x 64 ), 'valid_name true for 64 characters' );

#### invalid_type

my @invalid_type = (
  [ 'field name "Name"', 'Name', sub { $_[0]{fields}{Name} = { type => 'string' } } ],
  [ 'field name "../x"', '../x', sub { $_[0]{fields}{'../x'} = { type => 'string' } } ],
  [ 'field name "id"', 'id', sub { $_[0]{fields}{id} = { type => 'string' } } ],
  [ 'type: text', 'geburtstag', sub { $_[0]{fields}{geburtstag} = { type => 'text' } } ],
  [ 'missing type', 'geburtstag', sub { $_[0]{fields}{geburtstag} = { description => 'x' } } ],
  [ 'list without items', 'tags', sub { $_[0]{fields}{tags} = { type => 'list' } } ],
  [ 'items: list', 'tags', sub { $_[0]{fields}{tags} = { type => 'list', items => 'list' } } ],
  [ 'items: ref', 'tags', sub { $_[0]{fields}{tags} = { type => 'list', items => 'ref' } } ],
  [ 'ref without ref_type', 'firma', sub { $_[0]{fields}{firma} = { type => 'ref' } } ],
  [ 'ref_type: A/B', 'firma', sub { $_[0]{fields}{firma} = { type => 'ref', ref_type => 'A/B' } } ],
  [ 'embed: [gibtsnicht]', 'embed', sub { $_[0]{embed} = ['gibtsnicht'] } ],
  [ 'fields not a hash', 'fields', sub { $_[0]{fields} = [ 'name' ]; delete $_[0]{embed} } ],
  [ 'fields empty', 'fields', sub { $_[0]{fields} = {}; delete $_[0]{embed} } ],
  [ 'unknown top-level key', 'foo', sub { $_[0]{foo} = 1 } ],
  [ 'unknown field key', 'geburtstag', sub { $_[0]{fields}{geburtstag} = { type => 'date', format => 'x' } } ],
  [ 'embed: [name, name]', 'embed', sub { $_[0]{embed} = [ 'name', 'name' ] } ],
);

for my $case (@invalid_type) {
  my ( $label, $field, $mutate ) = @$case;
  my $def = kontakt();
  $mutate->($def);
  my $err = error_of( sub { MCP::Data::Type->from_definition($def) } );
  ok( blessed($err) && $err->isa('MCP::Data::Error'), $label.': rejected with an error object' );
  is( blessed($err) ? $err->code : $err, 'invalid_type', $label.': invalid_type' );
  my @details = blessed($err) && ref $err->details eq 'ARRAY' ? @{ $err->details } : ();
  ok(
    ( grep { ref $_ eq 'HASH' && defined $_->{field} && $_->{field} eq $field && length( $_->{reason} // '' ) } @details ),
    $label.': details name field "'.$field.'" with a reason',
  ) or diag explain \@details;
}

for my $case ( [ 'a list', [ kontakt() ] ], [ 'a string', 'kontakt' ], [ 'undef', undef ] ) {
  my ( $label, $def ) = @$case;
  my $err = error_of( sub { MCP::Data::Type->from_definition($def) } );
  is( blessed($err) ? $err->code : $err, 'invalid_type', 'definition '.$label.': invalid_type' );
  my @details = blessed($err) && ref $err->details eq 'ARRAY' ? @{ $err->details } : ();
  ok(
    ( grep { ref $_ eq 'HASH' && ( $_->{field} // '' ) eq 'definition' } @details ),
    'definition '.$label.': details name field "definition"',
  ) or diag explain \@details;
}

#### embed: every detail once

for my $case (
  [ 'unknown name twice', [ 'x', 'x' ], 1 ],
  [ 'unknown name three times', [ 'x', 'x', 'x' ], 1 ],
  [ 'two different unknown names', [ 'x', 'y', 'x' ], 2 ],
  [ 'repeated known name', [ 'name', 'name', 'name' ], 1 ],
) {
  my ( $label, $embed, $want ) = @$case;
  my $def = kontakt();
  $def->{embed} = $embed;
  my $err = error_of( sub { MCP::Data::Type->from_definition($def) } );
  my @details = blessed($err) && ref $err->details eq 'ARRAY' ? @{ $err->details } : ();
  is( scalar @details, $want, 'embed '.$label.': '.$want.' detail(s)' ) or diag explain \@details;
  my %reasons;
  $reasons{ $_->{reason} }++ for @details;
  is_deeply( [ grep { $reasons{$_} > 1 } keys %reasons ], [], 'embed '.$label.': no reason repeated' );
}

#### valid_id

for my $good ( '0001', 'analytical', 'a_b-c', 'a' x 64 ) {
  ok( MCP::Data::Type->valid_id($good), 'valid_id true for "'.$good.'"' );
}
for my $bad ( '_type', '-a', 'A', 'a/b', '..', '', 'a.yaml', 'a' x 65 ) {
  ok( !MCP::Data::Type->valid_id($bad), 'valid_id false for "'.$bad.'"' );
}

done_testing;
