use strict;
use warnings;
use Test::More;
use Scalar::Util qw( blessed );
use JSON::MaybeXS;
use Storable qw( dclone );

use MCP::Data::Type;

# One row per line of the design's table "Wie streng geprüft wird".
# Values are checked through canonical JSON, so "stored as number/text/boolean"
# is what a client would see, not a Perl class or SV flag.
my $json = JSON::MaybeXS->new( canonical => 1 );

my $type = MCP::Data::Type->from_definition( $json->decode(<<'JSON') );
{
  "name": "kontakt",
  "fields": {
    "name":       { "type": "string", "required": true },
    "geburtstag": { "type": "date" },
    "firma":      { "type": "ref", "ref_type": "firma" },
    "tags":       { "type": "list", "items": "string" },
    "alter":      { "type": "integer" },
    "wert":       { "type": "number" },
    "aktiv":      { "type": "boolean" },
    "zahlen":     { "type": "list", "items": "integer" }
  }
}
JSON

sub error_of {
  my ( $code ) = @_;
  my $err;
  eval { $code->(); 1 } or $err = $@;
  return $err;
}

sub details_of {
  my ( $err ) = @_;
  return blessed($err) && ref $err->details eq 'ARRAY' ? @{ $err->details } : ();
}

sub detail_for {
  my ( $err, $field ) = @_;
  my ($d) = grep { ref $_ eq 'HASH' && defined $_->{field} && $_->{field} eq $field } details_of($err);
  return $d;
}

sub show {
  my ( $v ) = @_;
  my $s = ref $v ? $json->encode($v) : defined $v ? '"'.$v.'"' : 'undef';
  return length $s > 40 ? substr( $s, 0, 30 ).'...('.length($s).' chars)' : $s;
}

# Every record accepted below, for the round trip at the end.
my @accepted;

# Valid value: check_record keeps it, and the stored value encodes as $want_json.
sub valid_as {
  my ( $field, $in, $want_json ) = @_;
  my $label = $field.' '.show($in);
  push @accepted, [ $label, { name => 'A', $field => $in } ];
  my $out;
  my $err = error_of( sub { $out = $type->check_record( { name => 'A', $field => $in } ) } );
  ok( !$err, $label.' valid' ) or diag( "$err" );
  is( $json->encode( [ $out->{$field} ] ), '['.$want_json.']', $label.' stored as '.$want_json ) if $out;
  return $out ? $out->{$field} : undef;
}

# Invalid value: invalid_data with a detail for $field; returns that detail.
sub invalid {
  my ( $field, $in ) = @_;
  my $label = $field.' '.show($in);
  my $err = error_of( sub { $type->check_record( { name => 'A', $field => $in } ) } );
  is( blessed($err) ? $err->code : $err, 'invalid_data', $label.' invalid_data' );
  my $d = detail_for( $err, $field );
  ok( $d && length( $d->{reason} // '' ), $label.' details name the field with a reason' )
    or diag explain [ details_of($err) ];
  return $d;
}

#### integer

valid_as( alter => 5,   '5' );
valid_as( alter => '5', '5' );
valid_as( alter => -3,  '-3' );
invalid( alter => '5.0' );
invalid( alter => 'abc' );
invalid( alter => [1] );
# Overflow: no Inf, no float that stands in for a different integer.
invalid( alter => '9' x 400 );
invalid( alter => '99999999999999999999' );
invalid( zahlen => [ 1, '9' x 400 ] );

#### number

valid_as( wert => 1.5,  '1.5' );
valid_as( wert => '2',  '2' );
valid_as( wert => -0.5, '-0.5' );
invalid( wert => 'NaN' );
invalid( wert => 'Inf' );
invalid( wert => '1,5' );
valid_as( wert => '1e3', '1000' );
# Overflow: 1e999 would become Inf, which JSON cannot carry.
invalid( wert => '1e999' );
invalid( wert => '-1e999' );

#### boolean

for my $case ( [ JSON::MaybeXS::true, 'JSON true' ], [ 1, '1' ], [ 'true', '"true"' ] ) {
  my $v = valid_as( aktiv => $case->[0], 'true' );
  ok( $v, 'aktiv '.$case->[1].' is true' );
}
for my $case ( [ JSON::MaybeXS::false, 'JSON false' ], [ 0, '0' ], [ 'false', '"false"' ] ) {
  push @accepted, [ 'aktiv '.$case->[1], { name => 'A', aktiv => $case->[0] } ];
  my $out = eval { $type->check_record( { name => 'A', aktiv => $case->[0] } ) };
  ok( $out && exists $out->{aktiv}, 'aktiv '.$case->[1].' valid' ) or diag("$@");
  ok( $out && !$out->{aktiv}, 'aktiv '.$case->[1].' is false' );
  is( $out && $json->encode( [ $out->{aktiv} ] ), '[false]', 'aktiv '.$case->[1].' stored as false' );
}
invalid( aktiv => 'yes' );
invalid( aktiv => 2 );

#### date

valid_as( geburtstag => '2024-02-29', '"2024-02-29"' );
invalid( geburtstag => '2023-02-30' );
invalid( geburtstag => '2023-2-3' );
invalid( geburtstag => 'gestern' );

#### string

valid_as( name => 'x', '"x"' );
valid_as( name => 5,   '"5"' );
valid_as( name => JSON::MaybeXS::true, '"true"' );
invalid( name => ['x'] );
invalid( name => { a => 1 } );

#### list of integer

valid_as( zahlen => [ 1, '2' ], '[1,2]' );
invalid( zahlen => 'x' );
my $d = invalid( zahlen => [ 1, 'a' ] );
like( $d && $d->{reason}, qr/\b1\b/, 'zahlen [1,"a"]: reason names index 1' );
$d = invalid( zahlen => [ 7, 8, 'a' ] );
like( $d && $d->{reason}, qr/\b2\b/, 'zahlen [7,8,"a"]: reason names index 2' );

#### ref

valid_as( firma => 'analytical', '"analytical"' );
invalid( firma => 'A/B' );
valid_as( firma => 'gibtsnicht', '"gibtsnicht"' );    # only the form is checked here

#### whole record

{
  my $err = error_of( sub { $type->check_record( { alter => 5 } ) } );
  is( blessed($err) ? $err->code : $err, 'invalid_data', 'missing required field: invalid_data' );
  ok( detail_for( $err, 'name' ), 'missing required field: details contain field "name"' )
    or diag explain [ details_of($err) ];
}

{
  my $out = eval { $type->check_record( { name => 'A', geburtstag => undef } ) };
  ok( $out, 'optional field undef: valid' ) or diag("$@");
  ok( $out && !exists $out->{geburtstag}, 'optional field undef: dropped from the record' );
}

{
  my $err = error_of( sub { $type->check_record( { name => undef } ) } );
  is( blessed($err) ? $err->code : $err, 'invalid_data', 'required field undef: invalid_data' );
  ok( detail_for( $err, 'name' ), 'required field undef: details contain field "name"' )
    or diag explain [ details_of($err) ];
}

for my $case ( [ 'a list', [ name => 'A' ] ], [ 'a string', 'A' ], [ 'undef', undef ] ) {
  my ( $label, $data ) = @$case;
  my $err = error_of( sub { $type->check_record($data) } );
  is( blessed($err) ? $err->code : $err, 'invalid_data', 'record '.$label.': invalid_data' );
  ok( detail_for( $err, 'data' ), 'record '.$label.': details contain field "data"' )
    or diag explain [ details_of($err) ];
}

{
  my $err = error_of( sub { $type->check_record( { name => 'A', foo => 1 } ) } );
  is( blessed($err) ? $err->code : $err, 'invalid_data', 'unknown field: invalid_data' );
  ok( detail_for( $err, 'foo' ), 'unknown field: details contain field "foo"' )
    or diag explain [ details_of($err) ];
}

{
  my $err = error_of( sub { $type->check_record( { name => 'A', alter => 'abc', foo => 1 } ) } );
  is( blessed($err) ? $err->code : $err, 'invalid_data', 'two problems: invalid_data' );
  ok( detail_for( $err, 'alter' ) && detail_for( $err, 'foo' ), 'two problems: both in details' )
    or diag explain [ details_of($err) ];
  like( blessed($err) ? $err->message : '', qr/alter/, 'two problems: message names "alter"' );
  like( blessed($err) ? $err->message : '', qr/foo/,   'two problems: message names "foo"' );
}

{
  my $d = invalid( alter => 'abc' );
  like( $d && $d->{reason}, qr/integer/, 'reason names the expected type' );
  like( $d && $d->{reason}, qr/abc/,     'reason names the received value' );
}

{
  # "true" must not be replaced by a boolean object in the caller's hash.
  # (A string merely read in numeric context is not checked: the JSON encoder
  # would then print it as a number, which says nothing about the input hash.)
  my $in = {
    name   => 'A',
    alter  => '5',
    aktiv  => 'true',
    zahlen => [ 1, '2' ],
  };
  my $before = dclone($in);
  my $out = $type->check_record($in);
  is_deeply( $in, $before, 'check_record leaves its input hash unchanged' );
  isnt( $out, $in, 'check_record returns a new hash' );
}

#### merge_record

{
  my $out = $type->merge_record(
    { name => 'A', tags => ['x'] },
    { tags => undef, geburtstag => '2000-01-01' },
  );
  is_deeply( $out, { name => 'A', geburtstag => '2000-01-01' }, 'merge_record: undef removes, new field added' );

  my $err = error_of( sub { $type->merge_record( { name => 'A', tags => ['x'] }, { name => undef } ) } );
  is( blessed($err) ? $err->code : $err, 'invalid_data', 'merge_record removing a required field: invalid_data' );
  ok( detail_for( $err, 'name' ), 'merge_record removing a required field: details name "name"' )
    or diag explain [ details_of($err) ];

  # Removing a field the type does not have is a mistake, not a no-op.
  $err = error_of( sub { $type->merge_record( { name => 'A' }, { foo => undef } ) } );
  is( blessed($err) ? $err->code : $err, 'invalid_data', 'merge_record removing an unknown field: invalid_data' );
  ok( detail_for( $err, 'foo' ), 'merge_record removing an unknown field: details name "foo"' )
    or diag explain [ details_of($err) ];
}

#### check_value

# Public check of one present value against a field spec (the filter uses it):
# ( $normalized ) when valid, ( undef, $reason ) when not, never a throw for data.
{
  my $class = 'MCP::Data::Type';
  my ( $v, $reason ) = $class->check_value( { type => 'integer' }, '5' );
  is( $json->encode( [$v] ), '[5]', 'check_value integer "5" -> 5' );
  ok( !defined $reason, 'check_value integer "5": no reason' );

  ( $v, $reason ) = $class->check_value( { type => 'list', items => 'integer' }, [ 1, '2' ] );
  is( $json->encode( [$v] ), '[[1,2]]', 'check_value list of integer [1,"2"] -> [1,2]' );

  ( $v, $reason ) = eval { $class->check_value( { type => 'integer' }, 'abc' ) };
  ok( !defined $v && defined $reason, 'check_value integer "abc": rejected with a reason, no throw' )
    or diag("$@");
  like( $reason // '', qr/integer/, 'check_value reason names the expected type' );

  ( $v, $reason ) = eval { $class->check_value( { type => 'integer' }, '9' x 400 ) };
  ok( defined $reason, 'check_value integer overflow: rejected' );

  ( $v, $reason ) = eval { $class->check_value( { type => 'string' }, undef ) };
  ok( defined $reason, 'check_value undef: rejected, null is not "absent" here' );

  ok( !eval { $class->check_value( { type => 'text' }, 'x' ); 1 }, 'check_value with an unknown spec type dies' );
}

#### round trip

# A stored record checked again must come back the same: normalizing is idempotent.
for my $case (@accepted) {
  my ( $label, $in ) = @$case;
  my $once  = eval { $type->check_record($in) };
  my $twice = $once && eval { $type->check_record($once) };
  ok( $twice, 'round trip '.$label.': accepted again' ) or diag("$@");
  is( $twice && $json->encode($twice), $once && $json->encode($once), 'round trip '.$label.': unchanged' );
}

done_testing;
