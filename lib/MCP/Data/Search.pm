package MCP::Data::Search;
# ABSTRACT: Embeds records, keeps the vector index of a type current and searches it

use Moo;
use Digest::SHA qw( sha256_hex );
use Encode qw( encode );
use MCP::Data::Embedder;
use MCP::Data::Error;
use Scalar::Util qw( blessed );
use namespace::clean;

our $VERSION = '0.001';

=synopsis

  use MCP::Data::Backend::YAML;
  use MCP::Data::Embedder;
  use MCP::Data::Filter;
  use MCP::Data::Search;
  use MCP::Data::Type;

  my $backend = MCP::Data::Backend::YAML->new( dir => '/home/me/mcp-data' );
  my $type    = MCP::Data::Type->from_definition({
    name   => 'contact',
    fields => {
      name => { type => 'string' },
      tags => { type => 'list', items => 'string' },
    },
    embed  => [ 'name', 'tags' ],
  });
  $backend->save_type($type);

  my $search = MCP::Data::Search->new(
    backend  => $backend,    # does MCP::Data::Role::Backend::Vectors
    embedder => MCP::Data::Embedder->from_options( engine => 'Ollama', model => 'nomic-embed-text' ),
  );

  # after a record was written: its index entry follows
  my $data    = { name => 'Ada Lovelace', tags => [ 'math', 'london' ] };
  my $id      = $backend->create_record( 'contact', undef, $data );
  my $warning = $search->index_record( $type, $id, $data );    # undef, or { id => ..., reason => ... }

  my $filter = MCP::Data::Filter->build( $type, { filter => { tags => { contains => 'math' } } } );
  my $found  = $search->search( $type, 'mathematician from London', 10, $filter );
  # { records  => [ { id => '0001', data => {...}, score => 0.83 } ],
  #   warnings => [] }

  # after a record was deleted: its index entry goes
  $backend->delete_record( 'contact', $id );
  $search->remove_record( $type, $id );

L<MCP::Data> does all of this itself; use this class directly only to build something
else on the same index. The write lock is taken by L<MCP::Data>, not here: when another
process may write to the same store, run each step that writes (C<index_record>,
C<remove_record>, C<search>, which brings the index up to date) together with the record
write it belongs to inside the backend's L<MCP::Data::Role::Backend/with_write_lock>.

=description

The similarity search of L<MCP::Data>. It builds the text of a record, has the embedder
turn it into a vector, keeps the vector index of each type in step with the records, and
asks the backend for the nearest vectors. The backend only stores and compares vectors
(L<MCP::Data::Role::Backend::Vectors>).

=head2 What is embedded

A type's L<MCP::Data::Type/embed> names the fields. The text of a record is one line
C<field: value> per field, in the order of C<embed>; a list is written as its elements
joined by C<", ">, and fields the record lacks (or holds as undef) are left out:

  name: Ada Lovelace
  tags: math, london

A record with none of these fields has no text and no index entry. A type with an empty
C<embed> is neither indexed nor searchable: L</index_record> and L</sync> leave it
alone, L</search> throws C<not_searchable>. An index the type got under an earlier
C<embed> list stays as it is.

=head2 Keeping the index current

Each entry stores the SHA-256 of its text (as UTF-8). Before every search the index is
brought in line with the records (L</sync>): entries that are missing or whose text
changed are embedded again, entries of records that are gone or have no text any more
are removed. Files edited by hand, a changed C<embed> list and earlier failures are thus
caught up without a tool of their own.

The whole index is built again when the model of the embedder differs from the one in
the index, or when a new vector has a length other than the index's. When the engine
names no model, the index holds an empty text and only the length decides. Within one
run the length is settled once, by the search text in L</search>, else by the first
vector embedded; a record whose vector has another length after that gets the warning
C<embedding has N numbers, the index M> and no entry.

A record that C<find_records> names in its warnings, because it cannot be read or does
not fit the type, keeps its entry. A record whose embedding fails gets a
warning and keeps its old entry, if it has one.

=cut

has backend => (
  is       => 'ro',
  required => 1,
);

=head1 ATTRIBUTES

=attr backend

Required. The backend; it must do L<MCP::Data::Role::Backend> and
L<MCP::Data::Role::Backend::Vectors>.

=cut

# Any object with embed($text) -> \@numbers and model -> text or undef.
has embedder => (
  is       => 'ro',
  required => 1,
);

=attr embedder

Required. Any object with C<embed($text)>, which returns a list of numbers, and C<model>,
which returns text or undef. L<MCP::Data::Embedder> is the one for L<Langertha>.

C<embed> may die. The reason that then goes into a warning or an C<embedding_failed>
error is the message of an L<MCP::Data::Error> (without a leading C<embedding failed: >),
or else the error as L<MCP::Data::Embedder/error_text> cleans it. A result that is not a
non-empty list of finite numbers counts as failed too.

=cut

sub error_class { 'MCP::Data::Error' }

=head1 METHODS

=method error_class

Returns C<MCP::Data::Error>, the class of the errors L</search> throws.

=cut

# The class whose error_text cleans an embedder error that is no domain error.
sub _error_text_class { 'MCP::Data::Embedder' }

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

=method text_for

  my $text = $search->text_for( $type, $data );

Returns the text that is embedded for a record (see L</What is embedded>), or undef when
the record has none of the type's C<embed> fields.

=cut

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
  return ( undef, 'the embedder returned no list of numbers' ) unless MCP::Data::Embedder->is_vector($vector);
  return ( [ map { 0 + $_ } @$vector ] );
}

# Message of a domain error, else MCP::Data::Embedder->error_text: the
# first line without any "at FILE line N".
# The callers say "embedding failed" themselves, so an embedding_failed
# error's own "embedding failed: " prefix is dropped.
sub _reason {
  my ( $self, $err ) = @_;
  return $err->code eq 'embedding_failed' ? $err->message =~ s/\Aembedding failed: //r : $err->message
    if blessed $err && $err->isa('MCP::Data::Error');
  return $self->_error_text_class->error_text($err);
}

#### Index upkeep

# Called after the record is written: never dies, any failure is a warning.
sub index_record {
  my ( $self, $type, $id, $data ) = @_;
  my $warning = eval { $self->_index_record( $type, $id, $data ) };
  return { id => $id, reason => 'index not updated: '.$self->_index_reason($@) } if $@;
  return $warning;
}

=method index_record

  my $warning = $search->index_record( $type, $id, $data );

Brings the index entry of one record up to date after the record was written: embeds its
text and stores the vector, or removes the entry when the record has no text. Does
nothing for a type without C<embed>. Starts a new index when there is none, or when the
model or the vector length changed.

Never dies: the record is stored already, so a failure only means the entry is stale.
Returns undef on success, else a warning C<< { id => ..., reason => ... } >> whose reason
starts with C<embedding failed: > or, when the backend failed, C<index not updated: >.
After C<index not updated: > comes the message of an L<MCP::Data::Error>, or for any
other error only C<the vector index could not be written>, since its text may name a
path. The next L</sync> catches the entry up.

=cut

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
  return blessed $err && $err->isa('MCP::Data::Error')
    ? $err->message
    : 'the vector index could not be written';
}

sub remove_record {
  my ( $self, $type, $id ) = @_;
  $self->backend->delete_vector( $type->name, $id );
  return;
}

=method remove_record

  $search->remove_record( $type, $id );

Removes the index entry of a deleted record. Dies with what the backend throws;
L<MCP::Data> turns that into a warning.

=cut

sub sync {
  my ( $self, $type ) = @_;
  return [] unless @{ $type->embed };
  return $self->_sync( $type, $self->backend->find_records( $type, undef ), undef );
}

=method sync

  my $warnings = $search->sync($type);

Brings the whole index of the type in line with its records, as described in
L</Keeping the index current>, and returns the list of warnings
C<< { id => ..., reason => ... } >>: those of C<find_records> (records that cannot be
read or do not fit the type, see L<MCP::Data::Role::Backend/find_records>), records whose embedding failed and records whose vector has the wrong length.
Returns an empty list for a type without C<embed>. Dies with what the backend throws.
L</search> does the same itself before every search.

=cut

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
  # An index that cannot be brought up to date is a warning, as with index_record:
  # the search goes on with the index there is.
  my $warnings = eval { $self->_sync( $type, $found, scalar @$vector ) };
  $warnings = [ @{ $found->{warnings} }, { id => $type->name, reason => 'index not updated: '.$self->_index_reason($@) } ]
    unless $warnings;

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

=method search

  my $found = $search->search( $type, $text, $limit, $filter );

Embeds C<$text>, brings the index of the type up to date, and returns up to C<$limit>
records most similar to it by cosine similarity, highest C<score> first:

  { records  => [ { id => '0001', data => {...}, score => 0.83 }, ... ],
    warnings => [ { id => '0002', reason => '...' } ] }

C<$filter> is an L<MCP::Data::Filter> or undef; only its L<MCP::Data::Filter/conditions>
count, they select the records that are compared at all. Its C<sort>, C<limit> and
C<offset> are ignored. C<$limit> is passed to the backend unchecked; L<MCP::Data>
checks it first. Records without an index entry, and records named in the warnings of
C<find_records>, are not found. C<warnings> are those of L</sync>.

Throws C<not_searchable> when the type has no C<embed> fields and C<embedding_failed>
when the search text cannot be embedded. When the backend cannot bring the index up to
date, the search goes on with the index there is and C<warnings> gets one more entry
C<< { id => $type->name, reason => 'index not updated: ...' } >>, the reason worded as in
L</index_record>. Any other failure of the backend is thrown.

=cut

1;
