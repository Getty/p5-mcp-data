package MCP::Data::Type;
# ABSTRACT: A data type definition that checks and normalizes records

use Moo;
use Carp qw( croak );
use JSON::MaybeXS qw( JSON is_bool );
use MCP::Data::Error;
use namespace::clean;

our $VERSION = '0.001';

use constant {
  NAME_RE => qr/\A[a-z][a-z0-9_]{0,63}\z/,
  ID_RE   => qr/\A[a-z0-9][a-z0-9_-]{0,63}\z/,
};

my %FIELD_TYPE = map { $_ => 1 } qw( string integer number boolean date list ref );
my %ITEM_TYPE  = map { $_ => 1 } qw( string integer number boolean date );
my %FIELD_KEY  = map { $_ => 1 } qw( type required description items ref_type );
my %DEF_KEY    = map { $_ => 1 } qw( name description fields embed );

=synopsis

  use JSON::PP ();
  use MCP::Data::Type;

  my $type = MCP::Data::Type->from_definition({
    name        => 'contact',
    description => 'People we deal with',
    fields      => {
      name    => { type => 'string', required => JSON::PP::true },
      born    => { type => 'date' },
      company => { type => 'ref',  ref_type => 'company' },
      tags    => { type => 'list', items => 'string' },
    },
    embed => [ 'name', 'tags' ],
  });

  my $data = $type->check_record({ name => 'Ada Lovelace', born => '1815-12-10', tags => [ 'math', 1843 ] });
  # { name => 'Ada Lovelace', born => '1815-12-10', tags => [ 'math', '1843' ] }

  eval { $type->check_record({ born => '1815-02-30' }) };
  print "$@\n";
  # invalid_data: born: expected date, got "1815-02-30"; name: is required

=description

A data type of L<MCP::Data>: a name, an optional description, its fields and the list of
fields that are embedded for similarity search. The class checks a definition before it
becomes a type, and checks every record against the type before it is stored. It works
on plain Perl data and knows nothing of files or of the protocol.

L</from_definition>, L</check_record> and L</merge_record> throw an L<MCP::Data::Error>
when a check fails, whose C<details> name each field and the reason, so the AI that sent
the data can correct it. L</valid_name>, L</valid_id> and L</check_value> answer with a
return value instead.

=head2 Names and ids

Type names and field names match C<^[a-z][a-z0-9_]{0,63}$>. The field name C<id> is
reserved: in a filter it means the record id. Record ids match
C<^[a-z0-9][a-z0-9_-]{0,63}$>. Neither can hold a path separator, C<..>, or start with
C<_>, so no name or id can point outside a type's directory or at the reserved files
C<_type.yaml> and C<_index.yaml> of L<MCP::Data::Backend::YAML>.

=head2 Field types

  Type      Value                        Note
  -------   --------------------------   -----------------------------------------
  string    text
  integer   whole number
  number    number
  boolean   true or false
  date      YYYY-MM-DD                   stored as text, checked as a date
  list      list                         items names the element type: string,
                                         integer, number, boolean or date
  ref       id of a record               ref_type names the target type

A field definition has C<type> (required), C<required> (true or false by the rules of a
C<boolean> value below, default false), C<description> (text, optional), C<items> (for
C<list> only, and required there) and C<ref_type> (for C<ref> only, and required there).
Any other key is an error. C<ref_type> must be a valid type name, but the type need not
exist yet, so two types can refer to each other.

=head2 How strictly values are checked

A value is checked by what it is, not by how JSON or YAML wrote it, and stored normalized
to the field type. The same rules apply to data from a client and to files a human
edited.

  Type      Accepted                                      Stored as
  -------   -------------------------------------------   ----------
  string    any single value, also a number or boolean;   text
            no list, no object                            (true -> "true")
  integer   a value whose text form matches ^-?[0-9]+$    number
            and fits a native integer ("007" -> 7)
  number    a value whose text form is a decimal number   number
            such as 5, -1.5, .5 or 1e3; no +5, no 5.,
            no NaN, no Inf
  boolean   a JSON or YAML boolean, 1, 0, "true",         boolean
            "false"
  date      YYYY-MM-DD and a real calendar date           text
            (2023-02-30 is rejected)
  list      a list; each element by the items rule        list
  ref       a valid record id, also as a number (1984)    text

C<integer> checks the value as Perl holds it: the text C<"5.0"> is rejected, but a JSON
number C<5.0> or C<1e2> arrives as the number 5 or 100 and is accepted; so does C<5.0> in
a YAML file. A boolean is no C<integer> and no C<number>. A C<list> may be empty; a
C<null> element is a wrong value. A C<ref> is checked for its form only; whether the
target record exists is checked by L<MCP::Data> when a record is written.

A consequence for hand-edited files: YAML reads C<zip: 01234> as the number 1234, and a
C<string> field then holds C<"1234">. Write C<zip: '01234'> to keep the leading zero.

=cut

has name => (
  is       => 'ro',
  required => 1,
);

=head1 ATTRIBUTES

=attr name

Required. The type name.

=cut

has description => (
  is => 'ro',
);

=attr description

Optional text that says what the type holds.

=cut

has fields => (
  is       => 'ro',
  required => 1,
);

=attr fields

Required. A hash of field name to field definition:

  { name => { type => 'string', required => JSON::PP::true }, tags => { type => 'list', items => 'string', required => JSON::PP::false } }

L</from_definition> fills it with checked definitions in which C<required> is always a
boolean. C<new> takes it as it is, unchecked.

=cut

has embed => (
  is      => 'ro',
  default => sub { [] },
);

=attr embed

The list of field names whose values are embedded for similarity search, in this order.
Defaults to an empty list: the type is then not searchable.

=cut

sub error_class { 'MCP::Data::Error' }

=head1 METHODS

=method error_class

Returns C<MCP::Data::Error>, the class L</from_definition>, L</check_record> and
L</merge_record> throw. A subclass can return its own.

=cut

sub _throw {
  my ( $self, $code, $details, $message ) = @_;
  $message //= join '; ', map { $_->{field}.': '.$_->{reason} } @$details;
  $self->error_class->throw(
    code    => $code,
    message => $message,
    details => $details,
  );
}

#### Names

sub valid_name {
  my ( $self, $str ) = @_;
  return defined $str && !ref $str && $str =~ NAME_RE ? 1 : 0;
}

=method valid_name

  MCP::Data::Type->valid_name('contact');    # 1

Returns 1 if the value is a valid type or field name, C<^[a-z][a-z0-9_]{0,63}$>, else 0.
Works as a class method; undef and references are not valid.

=cut

sub valid_id {
  my ( $self, $str ) = @_;
  return defined $str && !ref $str && $str =~ ID_RE ? 1 : 0;
}

=method valid_id

  MCP::Data::Type->valid_id('0001');    # 1

Returns 1 if the value is a valid record id, C<^[a-z0-9][a-z0-9_-]{0,63}$>, else 0. Works
as a class method.

=cut

#### Definition

sub from_definition {
  my ( $class, $def ) = @_;
  $class->_throw( invalid_type => [ { field => 'definition', reason => 'must be an object' } ] )
    unless ref $def eq 'HASH';
  $class->_throw( invalid_name => [ { field => 'name', reason => 'must match ^[a-z][a-z0-9_]{0,63}$' } ],
    'invalid type name '.$class->_show( $def->{name} ) )
    unless $class->valid_name( $def->{name} );

  my @details;
  for my $key ( sort keys %$def ) {
    push @details, { field => $key, reason => 'unknown key in type definition' } unless $DEF_KEY{$key};
  }
  push @details, { field => 'description', reason => 'must be text' }
    if defined $def->{description} && ref $def->{description};

  my %fields;
  my $raw = $def->{fields};
  if ( ref $raw ne 'HASH' ) {
    push @details, { field => 'fields', reason => 'must be an object of field definitions' };
  }
  elsif ( !%$raw ) {
    push @details, { field => 'fields', reason => 'must define at least one field' };
  }
  else {
    for my $name ( sort keys %$raw ) {
      my ( $field, @problems ) = $class->_check_field_definition( $name, $raw->{$name} );
      push @details, map { { field => $name, reason => $_ } } @problems;
      $fields{$name} = $field unless @problems;
    }
  }

  my $embed = $def->{embed} // [];
  if ( ref $embed ne 'ARRAY' ) {
    push @details, { field => 'embed', reason => 'must be a list of field names' };
  }
  else {
    my ( %seen, %unknown );
    for my $name (@$embed) {
      unless ( defined $name && !ref $name && ref $raw eq 'HASH' && exists $raw->{$name} ) {
        my $reason = 'names unknown field '.$class->_show($name);
        push @details, { field => 'embed', reason => $reason } unless $unknown{$reason}++;
        next;
      }
      push @details, { field => 'embed', reason => 'names field '.$class->_show($name).' more than once' }
        if $seen{$name}++ == 1;
    }
  }

  $class->_throw( invalid_type => \@details ) if @details;

  return $class->new(
    name   => $def->{name},
    fields => \%fields,
    embed  => [@$embed],
    defined $def->{description} ? ( description => $def->{description} ) : (),
  );
}

=method from_definition

  my $type = MCP::Data::Type->from_definition({
    name   => 'company',
    fields => { name => { type => 'string', required => JSON::PP::true } },
  });

Checks a type definition, a hash with C<name>, C<fields> and optionally C<description>
and C<embed>, and returns a new type. The rules are in L</Names and ids> and
L</Field types>; besides them: C<fields> must define at least one field, C<embed> must be
a list of field names of this type without repeats, and no other keys are allowed at
either level.

Throws C<invalid_type> when the definition is no hash. Throws C<invalid_name> when the
type name is wrong; nothing else is checked then. Otherwise throws C<invalid_type>
listing every problem it found in one go, a wrong field name included.

=cut

sub _check_field_definition {
  my ( $self, $name, $spec ) = @_;
  return ( undef, 'field name must match ^[a-z][a-z0-9_]{0,63}$' ) unless $self->valid_name($name);
  return ( undef, 'field name "id" is reserved for the record id' ) if $name eq 'id';
  return ( undef, 'field definition must be an object' ) unless ref $spec eq 'HASH';

  my @problems;
  for my $key ( sort keys %$spec ) {
    push @problems, 'unknown key '.$self->_show($key) unless $FIELD_KEY{$key};
  }

  my $type = $spec->{type};
  if ( !defined $type ) {
    push @problems, 'type is missing';
  }
  elsif ( ref $type || !$FIELD_TYPE{$type} ) {
    push @problems, 'unknown type '.$self->_show($type).', expected one of '.join( ', ', sort keys %FIELD_TYPE );
    undef $type;
  }

  my ( $required, $bad_required ) = defined $spec->{required}
    ? $self->_check_boolean( $spec->{required} )
    : ( JSON->false );
  push @problems, 'required must be true or false' if $bad_required;

  push @problems, 'description must be text' if defined $spec->{description} && ref $spec->{description};

  my $items = $spec->{items};
  if ( defined $type && $type eq 'list' ) {
    push @problems, 'list needs items, one of '.join( ', ', sort keys %ITEM_TYPE )
      unless defined $items && !ref $items && $ITEM_TYPE{$items};
  }
  elsif ( defined $items ) {
    push @problems, 'items is only allowed for type list';
  }

  my $ref_type = $spec->{ref_type};
  if ( defined $type && $type eq 'ref' ) {
    push @problems, 'ref needs ref_type, a type name matching ^[a-z][a-z0-9_]{0,63}$'
      unless $self->valid_name($ref_type);
  }
  elsif ( defined $ref_type ) {
    push @problems, 'ref_type is only allowed for type ref';
  }

  return ( undef, @problems ) if @problems;
  return {
    type     => $type,
    required => $required,
    defined $spec->{description} ? ( description => $spec->{description} ) : (),
    defined $items               ? ( items       => $items )               : (),
    defined $ref_type            ? ( ref_type    => $ref_type )            : (),
  };
}

sub to_definition {
  my ( $self ) = @_;
  my %fields;
  for my $name ( keys %{ $self->fields } ) {
    my $f = $self->fields->{$name};
    $fields{$name} = {
      type => $f->{type},
      $f->{required} ? ( required => JSON->true ) : (),
      map { defined $f->{$_} ? ( $_ => $f->{$_} ) : () } qw( description items ref_type ),
    };
  }
  return {
    name   => $self->name,
    fields => \%fields,
    defined $self->description ? ( description => $self->description ) : (),
    @{ $self->embed }          ? ( embed => [ @{ $self->embed } ] )     : (),
  };
}

=method to_definition

  my $def = $type->to_definition;

Returns the type as a definition hash, the form L</from_definition> takes and
L<MCP::Data::Backend::YAML> writes to C<_type.yaml>. C<required> appears only on
required fields, C<description> and C<embed> only when set.

=cut

sub ref_fields {
  my ( $self ) = @_;
  my $fields = $self->fields;
  return { map { $_ => $fields->{$_}{ref_type} } grep { $fields->{$_}{type} eq 'ref' } keys %$fields };
}

=method ref_fields

  my $refs = $type->ref_fields;    # { company => 'company' }

Returns a hash of each C<ref> field to its C<ref_type>.

=cut

#### Records

sub check_record {
  my ( $self, $data ) = @_;
  $self->_throw( invalid_data => [ { field => 'data', reason => 'record must be an object' } ] )
    unless ref $data eq 'HASH';

  my $fields = $self->fields;
  my ( %out, @details );
  for my $name ( sort( keys %{ { %$fields, %$data } } ) ) {
    my $f = $fields->{$name};
    if ( !$f ) {
      push @details, { field => $name, reason => 'unknown field, type '.$self->name.' has no such field' };
      next;
    }
    if ( !defined $data->{$name} ) {
      push @details, { field => $name, reason => 'is required' } if $f->{required};
      next;
    }
    my ( $value, $reason ) = $self->check_value( $f, $data->{$name} );
    if ( defined $reason ) {
      push @details, { field => $name, reason => $reason };
      next;
    }
    $out{$name} = $value;
  }

  $self->_throw( invalid_data => \@details ) if @details;
  return \%out;
}

=method check_record

  my $data = $type->check_record({ name => 'Ada Lovelace', tags => ['math'] });

Checks a whole record, a hash of field name to value, and returns a new hash with every
value normalized (see L</How strictly values are checked>). A field that is missing or
C<undef> counts as absent, which is an error only for a required field; it is left out
of the result. Fields the type does not know are an error, never dropped silently.

Throws C<invalid_data> with one detail per problem field, or with a single detail for
C<data> when the record is no hash.

=cut

sub merge_record {
  my ( $self, $old, $patch ) = @_;
  $self->_throw( invalid_data => [ { field => 'data', reason => 'patch must be an object' } ] )
    unless ref $patch eq 'HASH';
  my %merged = %{ $old // {} };
  my $fields = $self->fields;
  for my $name ( keys %$patch ) {
    # null removes a known field; an unknown one stays so check_record reports it
    defined $patch->{$name} || !$fields->{$name}
      ? ( $merged{$name} = $patch->{$name} )
      : delete $merged{$name};
  }
  return $self->check_record( \%merged );
}

=method merge_record

  my $data = $type->merge_record( $old, { born => '1815-12-10', tags => undef } );

Applies a partial change to a stored record and checks the result as a whole with
L</check_record>. A field in the patch replaces the old value, a field set to C<undef>
is removed (an error for a required field), fields the patch does not name stay. An
unknown field in the patch is reported, even with C<undef>.

Throws C<invalid_data> when the patch is no hash or the result does not fit the type.

=cut

sub _check_list {
  my ( $self, $items, $value ) = @_;
  return ( undef, 'expected list of '.$items.', got '.$self->_show($value) ) unless ref $value eq 'ARRAY';
  my ( @out, @problems );
  for my $i ( 0 .. $#$value ) {
    my ( $v, $reason ) = $self->_check_value( $items, $value->[$i] );
    defined $reason ? push( @problems, 'item '.$i.': '.$reason ) : push( @out, $v );
  }
  return @problems ? ( undef, join '; ', @problems ) : ( \@out );
}

# check_value( $spec, $value ) -> ( $normalized ) or ( undef, $reason )
# $spec is a field spec as in fields: { type => ..., items => ... } (items for
# list only). Applies the rules check_record applies to one present value; null
# is not "absent" here and fails like any wrong value. Never throws for bad
# data: a defined $reason means the value was rejected. Croaks on a spec whose
# type is not a field type, since that is a caller bug, not client input.
sub check_value {
  my ( $self, $spec, $value ) = @_;
  my $type = ref $spec eq 'HASH' ? $spec->{type} : undef;
  croak __PACKAGE__.'->check_value needs a field spec with a known type'
    unless defined $type && !ref $type && $FIELD_TYPE{$type};
  croak __PACKAGE__.'->check_value needs items, an item type, for a list spec'
    if $type eq 'list' && !( defined $spec->{items} && !ref $spec->{items} && $ITEM_TYPE{ $spec->{items} } );
  return $self->_check_list( $spec->{items}, $value ) if $type eq 'list';
  return $self->_check_value( $type, $value );
}

=method check_value

  my ( $value, $reason ) = MCP::Data::Type->check_value( { type => 'date' }, '2023-02-30' );
  # $reason: 'expected date, got "2023-02-30"'

Checks one present value against a field spec, a hash with C<type> and, for C<list>,
C<items>; other keys are ignored. Applies the same rules as L</check_record> to a single
value, but C<undef> here is a wrong value, not an absent one.

Returns C<( $normalized )> when the value is good and C<( undef, $reason )> when it is
not; it never throws for bad data. It croaks when the spec has no known field type or a
C<list> spec has no valid C<items>, since that is a mistake of the caller, not of the
client. L<MCP::Data::Filter> uses it to check filter values. Works as a class method.

=cut

sub _check_value {
  my ( $self, $type, $value ) = @_;
  my $method = '_check_'.$type;
  my ( $out, $bad ) = $self->$method($value);
  return $bad ? ( undef, 'expected '.$type.', got '.$self->_show($value) ) : ( $out );
}

sub _scalar {
  my ( $self, $value ) = @_;
  return defined $value && !ref $value;
}

sub _check_string {
  my ( $self, $value ) = @_;
  return is_bool($value) ? ( $value ? 'true' : 'false' )
    : $self->_scalar($value) ? ( ''.$value )
    : ( undef, 1 );
}

# The numified value must still read as an integer: beyond the native integer
# range Perl falls back to a float ("1e+20"), which is no longer exact.
sub _check_integer {
  my ( $self, $value ) = @_;
  return ( undef, 1 ) unless $self->_scalar($value) && $value =~ /\A-?[0-9]+\z/;
  my $n = 0 + $value;
  return "$n" =~ /\A-?[0-9]+\z/ ? ( $n ) : ( undef, 1 );
}

# Overflow (1e999) numifies to Inf; only finite numbers are stored.
sub _check_number {
  my ( $self, $value ) = @_;
  return ( undef, 1 )
    unless $self->_scalar($value) && $value =~ /\A-?(?:[0-9]+(?:\.[0-9]+)?|\.[0-9]+)(?:[eE][-+]?[0-9]+)?\z/;
  my $n = 0 + $value;
  return $n == $n && $n != 9**9**9 && $n != -9**9**9 ? ( $n ) : ( undef, 1 );
}

sub _check_boolean {
  my ( $self, $value ) = @_;
  return is_bool($value) ? ( $value ? JSON->true : JSON->false )
    : !$self->_scalar($value) ? ( undef, 1 )
    : $value eq '1' || $value eq 'true'  ? ( JSON->true )
    : $value eq '0' || $value eq 'false' ? ( JSON->false )
    : ( undef, 1 );
}

sub _check_date {
  my ( $self, $value ) = @_;
  return ( undef, 1 ) unless $self->_scalar($value) && $value =~ /\A([0-9]{4})-([0-9]{2})-([0-9]{2})\z/;
  my ( $y, $m, $d ) = ( $1, $2, $3 );
  return ( undef, 1 ) unless $m >= 1 && $m <= 12 && $d >= 1 && $d <= $self->_days_in_month( $y, $m );
  return ( ''.$value );
}

sub _days_in_month {
  my ( $self, $y, $m ) = @_;
  my $leap = ( $y % 4 == 0 && $y % 100 != 0 ) || $y % 400 == 0;
  return $m == 2 ? ( $leap ? 29 : 28 ) : ( 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 )[ $m - 1 ];
}

sub _check_ref {
  my ( $self, $value ) = @_;
  return $self->valid_id($value) ? ( ''.$value ) : ( undef, 1 );
}

sub _show {
  my ( $self, $value ) = @_;
  return !defined $value ? 'null'
    : is_bool($value) ? ( $value ? 'true' : 'false' )
    : ref $value eq 'ARRAY' ? 'a list'
    : ref $value eq 'HASH'  ? 'an object'
    : ref $value            ? 'a '.ref($value)
    : '"'.$value.'"';
}

1;
