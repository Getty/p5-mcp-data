package MCP::Data::Filter;
# ABSTRACT: A query filter checked against a data type and applied to records

use Moo;
use MCP::Data::Error;
use namespace::clean;

our $VERSION = '0.001';

use constant {
  LIMIT_DEFAULT => 50,
  LIMIT_MAX     => 500,
};

# Operators per field type; id is the pseudo field holding the record id.
my %OPS = (
  string  => [qw( eq ne gt gte lt lte in contains exists )],
  date    => [qw( eq ne gt gte lt lte in exists )],
  integer => [qw( eq ne gt gte lt lte in exists )],
  number  => [qw( eq ne gt gte lt lte in exists )],
  boolean => [qw( eq ne in exists )],
  ref     => [qw( eq ne in exists )],
  list    => [qw( contains exists )],
  id      => [qw( eq ne gt gte lt lte in )],
);
my %KNOWN_OP = map { $_ => 1 } map { @$_ } values %OPS;
my %NUMERIC  = map { $_ => 1 } qw( integer number );

has type => (
  is       => 'ro',
  required => 1,
);

has conditions => (
  is      => 'ro',
  default => sub { [] },
);

has sort => (
  is      => 'ro',
  default => sub { [ { field => 'id', dir => 'asc' } ] },
);

has limit => (
  is      => 'ro',
  default => LIMIT_DEFAULT,
);

has offset => (
  is      => 'ro',
  default => 0,
);

sub error_class { 'MCP::Data::Error' }

sub _throw {
  my ( $self, $details ) = @_;
  $self->error_class->throw(
    code    => 'invalid_filter',
    message => join( '; ', map { $_->{field}.': '.$_->{reason} } @$details ),
    details => $details,
  );
}

#### Build

sub build {
  my ( $class, $type, $args ) = @_;
  $args //= {};
  $class->_throw( [ { field => 'filter', reason => 'query arguments must be an object' } ] )
    unless ref $args eq 'HASH';

  my @details;
  my $conditions = $class->_build_conditions( $type, $args->{filter}, \@details );
  my $sort       = $class->_build_sort( $type, $args->{sort}, \@details );
  my $limit      = $class->_build_count( limit  => $args->{limit},  1, LIMIT_MAX, \@details );
  my $offset     = $class->_build_count( offset => $args->{offset}, 0, undef,     \@details );
  $class->_throw( \@details ) if @details;

  return $class->new(
    type       => $type,
    conditions => $conditions,
    defined $sort   ? ( sort   => $sort )   : (),
    defined $limit  ? ( limit  => $limit )  : (),
    defined $offset ? ( offset => $offset ) : (),
  );
}

sub _field_type {
  my ( $self, $type, $name ) = @_;
  return 'id' if $name eq 'id';
  my $f = $type->fields->{$name};
  return $f ? $f->{type} : undef;
}

sub _build_conditions {
  my ( $self, $type, $filter, $details ) = @_;
  return [] unless defined $filter;
  unless ( ref $filter eq 'HASH' ) {
    push @$details, { field => 'filter', reason => 'must be an object of field conditions' };
    return [];
  }

  my @conditions;
  for my $name ( sort keys %$filter ) {
    my $ftype = $self->_field_type( $type, $name );
    unless ( defined $ftype ) {
      push @$details, { field => $name, reason => 'unknown field, type '.$type->name.' has no such field' };
      next;
    }
    my $spec = $filter->{$name};
    $spec = { eq => $spec } unless ref $spec eq 'HASH';
    unless (%$spec) {
      push @$details, { field => $name, reason => 'needs at least one operator' };
      next;
    }
    my %allowed = map { $_ => 1 } @{ $OPS{$ftype} };
    for my $op ( sort keys %$spec ) {
      my $reason = !$KNOWN_OP{$op} ? 'unknown operator "'.$op.'", expected one of '.join( ', ', sort keys %KNOWN_OP )
        : !$allowed{$op} ? 'operator '.$op.' is not allowed on '.$ftype.', allowed: '.join( ', ', @{ $OPS{$ftype} } )
        : undef;
      my $value;
      ( $value, $reason ) = $self->_condition_value( $type, $name, $ftype, $op, $spec->{$op} )
        unless defined $reason;
      if ( defined $reason ) {
        push @$details, { field => $name, reason => $reason };
        next;
      }
      push @conditions, { field => $name, op => $op, value => $value };
    }
  }
  return \@conditions;
}

# The type a condition value must have: list items for contains on a list,
# boolean for exists, text for the id.
sub _condition_value {
  my ( $self, $type, $name, $ftype, $op, $value ) = @_;
  my $vtype = $op eq 'exists' ? 'boolean'
    : $ftype eq 'id' ? 'string'
    : $ftype eq 'list' ? $type->fields->{$name}{items}
    : $ftype;
  return $self->_normalize( $type, $vtype, $value ) unless $op eq 'in';

  return ( undef, 'in needs a list of values' ) unless ref $value eq 'ARRAY';
  my ( @out, @problems );
  for my $i ( 0 .. $#$value ) {
    my ( $v, $reason ) = $self->_normalize( $type, $vtype, $value->[$i] );
    defined $reason ? push( @problems, 'item '.$i.': '.$reason ) : push( @out, $v );
  }
  return @problems ? ( undef, join '; ', @problems ) : ( \@out );
}

sub _normalize {
  my ( $self, $type, $vtype, $value ) = @_;
  return $type->check_value( { type => $vtype }, $value );
}

sub _build_sort {
  my ( $self, $type, $sort, $details ) = @_;
  return unless defined $sort;
  unless ( ref $sort eq 'ARRAY' ) {
    push @$details, { field => 'sort', reason => 'must be a list of { field, dir }' };
    return;
  }

  my @out;
  for my $i ( 0 .. $#$sort ) {
    my $s = $sort->[$i];
    my $at = 'entry '.$i.': ';
    unless ( ref $s eq 'HASH' ) {
      push @$details, { field => 'sort', reason => $at.'must be an object { field, dir }' };
      next;
    }
    my @problems = map { 'unknown key "'.$_.'"' } grep { $_ ne 'field' && $_ ne 'dir' } sort keys %$s;
    my $name  = $s->{field};
    my $ftype = defined $name && !ref $name ? $self->_field_type( $type, $name ) : undef;
    push @problems, !defined $ftype ? 'unknown field '.$self->_show_value($name)
      : $ftype eq 'list' ? 'cannot sort on list field "'.$name.'"'
      : ();
    my $dir = $s->{dir} // 'asc';
    push @problems, 'dir must be asc or desc, got '.$self->_show_value($dir)
      unless !ref $dir && ( $dir eq 'asc' || $dir eq 'desc' );
    if (@problems) {
      push @$details, map { { field => 'sort', reason => $at.$_ } } @problems;
      next;
    }
    push @out, { field => $name, dir => $dir };
  }
  return @out ? \@out : undef;
}

# The numified value must still read as a whole number: beyond the native
# integer range Perl falls back to a float ("1e+20", "Inf"), as in
# MCP::Data::Type's _check_integer.
sub _build_count {
  my ( $self, $param, $value, $min, $max, $details ) = @_;
  return unless defined $value;
  my $n  = !ref $value && $value =~ /\A[0-9]+\z/ ? 0 + $value : undef;
  my $ok = defined $n && "$n" =~ /\A[0-9]+\z/ && $n >= $min && ( !defined $max || $n <= $max );
  return $n if $ok;
  push @$details, {
    field  => $param,
    reason => 'must be a whole number '.( defined $max ? 'from '.$min.' to '.$max : 'of '.$min.' or more' )
      .', got '.$self->_show_value($value),
  };
  return;
}

sub _show_value {
  my ( $self, $value ) = @_;
  return !defined $value ? 'null'
    : ref $value ? 'a '.( ref $value eq 'ARRAY' ? 'list' : ref $value eq 'HASH' ? 'object' : ref $value )
    : '"'.$value.'"';
}

#### Apply

sub matches {
  my ( $self, $id, $data ) = @_;
  for my $c ( @{ $self->conditions } ) {
    return 0 unless $self->_match_condition( $c, $id, $data );
  }
  return 1;
}

sub _match_condition {
  my ( $self, $c, $id, $data ) = @_;
  my $name  = $c->{field};
  my $ftype = $self->_field_type( $self->type, $name );
  my $have  = $ftype eq 'id' ? $id : $data->{$name};
  my $op    = $c->{op};
  my $want  = $c->{value};

  return ( defined $have ? 1 : 0 ) == ( $want ? 1 : 0 ) if $op eq 'exists';
  return 0 unless defined $have;

  if ( $op eq 'contains' ) {
    return ( grep { $self->_compare( $ftype, $_, $want ) == 0 } @$have ) ? 1 : 0
      if $ftype eq 'list';
    return index( lc $have, lc $want ) >= 0 ? 1 : 0;
  }
  return ( grep { $self->_compare( $ftype, $have, $_ ) == 0 } @$want ) ? 1 : 0 if $op eq 'in';

  my $cmp = $self->_compare( $ftype, $have, $want );
  return $op eq 'eq' ? $cmp == 0
    : $op eq 'ne'  ? $cmp != 0
    : $op eq 'gt'  ? $cmp > 0
    : $op eq 'gte' ? $cmp >= 0
    : $op eq 'lt'  ? $cmp < 0
    : $cmp <= 0;
}

# Compares two values of one field type: integer and number with <=>, boolean
# by truth, everything else (a list's items too) with cmp.
sub _compare {
  my ( $self, $ftype, $x, $y ) = @_;
  return $x <=> $y if $NUMERIC{$ftype};
  return ( $x ? 1 : 0 ) <=> ( $y ? 1 : 0 ) if $ftype eq 'boolean';
  return $x cmp $y;
}

sub apply {
  my ( $self, $records ) = @_;
  my @hits = grep { $self->matches( $_->{id}, $_->{data} ) } @$records;
  my @sorted = sort { $self->_order( $a, $b ) } @hits;
  my $total = scalar @sorted;
  my $from  = $self->offset;
  my $to    = $from + $self->limit - 1;
  $to = $#sorted if $to > $#sorted;
  my @page = $from <= $#sorted ? @sorted[ $from .. $to ] : ();
  return ( \@page, $total );
}

# Records without the sort field go last in both directions; ties by id ascending.
sub _order {
  my ( $self, $x, $y ) = @_;
  for my $s ( @{ $self->sort } ) {
    my $name  = $s->{field};
    my $ftype = $self->_field_type( $self->type, $name );
    my $xv    = $ftype eq 'id' ? $x->{id} : $x->{data}{$name};
    my $yv    = $ftype eq 'id' ? $y->{id} : $y->{data}{$name};
    next if !defined $xv && !defined $yv;
    return 1  unless defined $xv;
    return -1 unless defined $yv;
    my $cmp = $self->_compare( $ftype, $xv, $yv );
    $cmp = -$cmp if $s->{dir} eq 'desc';
    return $cmp if $cmp;
  }
  return $x->{id} cmp $y->{id};
}

1;
