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

has name => (
  is       => 'ro',
  required => 1,
);

has description => (
  is => 'ro',
);

has fields => (
  is       => 'ro',
  required => 1,
);

has embed => (
  is      => 'ro',
  default => sub { [] },
);

sub error_class { 'MCP::Data::Error' }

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

sub valid_id {
  my ( $self, $str ) = @_;
  return defined $str && !ref $str && $str =~ ID_RE ? 1 : 0;
}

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
    my %seen;
    for my $name (@$embed) {
      unless ( defined $name && !ref $name && ref $raw eq 'HASH' && exists $raw->{$name} ) {
        push @details, { field => 'embed', reason => 'names unknown field '.$class->_show($name) };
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

sub ref_fields {
  my ( $self ) = @_;
  my $fields = $self->fields;
  return { map { $_ => $fields->{$_}{ref_type} } grep { $fields->{$_}{type} eq 'ref' } keys %$fields };
}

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
