package MCP::Data::Search;
# ABSTRACT: Embeds records, keeps the vector index of a type current and searches it

use Moo;
use Digest::SHA qw( sha256_hex );
use Encode qw( encode );
use MCP::Data::Error;
use Scalar::Util qw( blessed looks_like_number );
use namespace::clean;

our $VERSION = '0.001';

has backend => (
  is       => 'ro',
  required => 1,
);

# Any object with embed($text) -> \@numbers and model -> text or undef.
has embedder => (
  is       => 'ro',
  required => 1,
);

sub error_class { 'MCP::Data::Error' }

#### Text and hash

sub text_for {
  my ( $self, $type, $data ) = @_;
  my @lines;
  for my $field ( @{ $type->embed } ) {
    my $value = $data->{$field};
    next unless defined $value;
    push @lines, $field.': '.( ref $value eq 'ARRAY' ? join( ', ', @$value ) : $value );
  }
  return @lines ? join( "\n", @lines ) : undef;
}

sub _hash {
  my ( $self, $text ) = @_;
  return sha256_hex( encode( 'UTF-8', $text ) );
}

sub _model {
  my ( $self ) = @_;
  return $self->embedder->model // '';
}

#### Embedding

# ( \@vector ) or ( undef, $reason ); never dies.
sub _embed {
  my ( $self, $text ) = @_;
  my $vector = eval { $self->embedder->embed($text) };
  return ( undef, $self->_reason($@) ) if $@;
  return ( undef, 'the embedder returned no list of numbers' ) unless $self->_is_vector($vector);
  return ( [ map { 0 + $_ } @$vector ] );
}

sub _is_vector {
  my ( $self, $vector ) = @_;
  return 0 unless ref $vector eq 'ARRAY' && @$vector;
  for my $n (@$vector) {
    return 0 unless defined $n && !ref $n && looks_like_number($n);
    return 0 unless $n == $n && $n * 0 == 0;    # no NaN, no Inf
  }
  return 1;
}

# Message of a domain error, else the first line without "at FILE line N".
sub _reason {
  my ( $self, $err ) = @_;
  return $err->message if blessed $err && $err->isa( $self->error_class );
  my ( $text ) = split /\n/, defined $err ? "$err" : '';
  $text = '' unless defined $text;
  $text =~ s/ at .+? line \d+\.?(?=,|\z)//g;
  return length $text ? $text : 'unknown error';
}

#### Index upkeep

# Called after the record is written: never dies, any failure is a warning.
sub index_record {
  my ( $self, $type, $id, $data ) = @_;
  my $warning = eval { $self->_index_record( $type, $id, $data ) };
  return { id => $id, reason => 'index not updated: '.$self->_index_reason($@) } if $@;
  return $warning;
}

sub _index_record {
  my ( $self, $type, $id, $data ) = @_;
  my $name = $type->name;
  return unless @{ $type->embed };
  my $text = $self->text_for( $type, $data );
  unless ( defined $text ) {
    $self->backend->delete_vector( $name, $id );
    return;
  }
  my ( $vector, $reason ) = $self->_embed($text);
  return { id => $id, reason => 'embedding failed: '.$reason } unless $vector;
  my $state = $self->backend->vector_state($name);
  $self->backend->reset_vectors( $name, $self->_model, scalar @$vector )
    unless defined $state->{dimensions}
    && $state->{model} eq $self->_model
    && $state->{dimensions} == @$vector;
  $self->backend->put_vector( $name, $id, $self->_hash($text), $vector );
  return;
}

# A domain error's message names no path; any other error (a file system
# message may carry one) is reported without its text.
sub _index_reason {
  my ( $self, $err ) = @_;
  return blessed $err && $err->isa( $self->error_class )
    ? $err->message
    : 'the vector index could not be written';
}

sub remove_record {
  my ( $self, $type, $id ) = @_;
  $self->backend->delete_vector( $type->name, $id );
  return;
}

sub sync {
  my ( $self, $type ) = @_;
  return [] unless @{ $type->embed };
  return $self->_sync( $type, $self->backend->find_records( $type, undef ), undef );
}

# Brings the index in line with the records of $found (a find_records result).
# $dimensions, when known (the length of the search vector), decides on its own
# whether the index is rebuilt; otherwise the first new vector does.
sub _sync {
  my ( $self, $type, $found, $dimensions ) = @_;
  my $name    = $type->name;
  my $model   = $self->_model;
  my $backend = $self->backend;
  my @warnings = @{ $found->{warnings} };

  my $state = $backend->vector_state($name);
  my $fresh = !defined $state->{dimensions}
    || $state->{model} ne $model
    || ( defined $dimensions && $dimensions != $state->{dimensions} );
  if ( $fresh && defined $dimensions ) {
    $backend->reset_vectors( $name, $model, $dimensions );
    $state = $backend->vector_state($name);
    $fresh = 0;
  }
  my $hashes = $fresh ? {} : $state->{hashes};
  my $length = $fresh ? undef : $state->{dimensions};
  my $known  = $fresh || defined $dimensions;    # length already settled in this run

  my %keep = map { $_->{id} => 1 } @warnings;    # an unreadable file keeps its entry
  for my $record ( @{ $found->{records} } ) {
    my $id   = $record->{id};
    my $text = $self->text_for( $type, $record->{data} );
    next unless defined $text;
    $keep{$id} = 1;
    my $hash = $self->_hash($text);
    next if defined $hashes->{$id} && $hashes->{$id} eq $hash;

    my ( $vector, $reason ) = $self->_embed($text);
    unless ($vector) {
      push @warnings, { id => $id, reason => 'embedding failed: '.$reason };
      next;
    }
    if ( !defined $length ) {
      $backend->reset_vectors( $name, $model, scalar @$vector );
      $length = @$vector;
    }
    elsif ( @$vector != $length ) {
      # The engine changed its length under the same model: rebuild everything once.
      return $self->_sync( $type, $found, scalar @$vector ) unless $known;
      push @warnings, { id => $id, reason => 'embedding has '.scalar(@$vector).' numbers, the index '.$length };
      next;
    }
    $backend->put_vector( $name, $id, $hash, $vector );
  }

  for my $id ( sort keys %{ $backend->vector_state($name)->{hashes} } ) {
    $backend->delete_vector( $name, $id ) unless $keep{$id};
  }
  return \@warnings;
}

#### Search

sub search {
  my ( $self, $type, $text, $limit, $filter ) = @_;
  $self->error_class->throw(
    code    => 'not_searchable',
    message => 'type "'.$type->name.'" names no fields to embed',
  ) unless @{ $type->embed };

  my ( $vector, $reason ) = $self->_embed($text);
  $self->error_class->throw(
    code    => 'embedding_failed',
    message => 'embedding the search text failed: '.$reason,
  ) unless $vector;

  my $found    = $self->backend->find_records( $type, undef );
  my $warnings = $self->_sync( $type, $found, scalar @$vector );

  my @hits = $filter
    ? grep { $filter->matches( $_->{id}, $_->{data} ) } @{ $found->{records} }
    : @{ $found->{records} };
  my %data    = map { $_->{id} => $_->{data} } @hits;
  my $nearest = $self->backend->nearest_vectors( $type->name, $vector, $limit, [ sort keys %data ] );

  return {
    records  => [ map { { id => $_->{id}, data => $data{ $_->{id} }, score => $_->{score} } } @$nearest ],
    warnings => $warnings,
  };
}

1;
