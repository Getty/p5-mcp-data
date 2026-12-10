package MCP::Data::Role::Backend::Vectors;
# ABSTRACT: The optional interface of a backend that stores and compares vectors

use Moo::Role;

our $VERSION = '0.001';

requires qw(
  vector_state
  reset_vectors
  put_vector
  delete_vector
  nearest_vectors
);

1;

=synopsis

  package My::Backend;
  use Moo;
  with qw(
    MCP::Data::Role::Backend
    MCP::Data::Role::Backend::Vectors
  );

  # the methods of MCP::Data::Role::Backend
  sub type_names    { ... }
  sub load_type     { ... }
  sub save_type     { ... }
  sub delete_type   { ... }
  sub count_records { ... }
  sub create_record { ... }
  sub get_record    { ... }
  sub update_record { ... }
  sub delete_record { ... }
  sub find_records  { ... }

  # and those of MCP::Data::Role::Backend::Vectors
  sub vector_state    { ... }
  sub reset_vectors   { ... }
  sub put_vector      { ... }
  sub delete_vector   { ... }
  sub nearest_vectors { ... }

=description

The optional second interface of a backend, for similarity search. A backend that does
this role keeps one vector index per type and compares vectors; L<MCP::Data> offers the
tool C<record_search> only when its backend does this role and an embedder is set.

The backend only stores and compares vectors. Building the text of a record, embedding
it and keeping the index in step with the records is the work of L<MCP::Data::Search>,
so a backend needs no embedding library, and a database backend can leave the
comparison to the database.

An index entry is a record id with a hash and a vector. The hash is the SHA-256 hex
digest of the text that was embedded, as L<MCP::Data::Search> computes it; the backend
only stores it and gives it back. All vectors of one type have the same length,
C<dimensions>, and come from one model. A vector is a list of finite numbers. The backend
does not check that the record of an entry exists; L<MCP::Data::Search> removes entries
whose record is gone.

Every method checks the type name, and C<put_vector> and C<delete_vector> also the record
id, and throws C<invalid_name> for a bad one (see L<MCP::Data::Role::Backend>), and
C<unknown_type> for a type that does not exist. Arguments of the wrong form throw
C<invalid_argument>. L<MCP::Data::Test::Backend> tests this role too when the backend
does it; it says which of these errors it checks.

=head1 REQUIRED METHODS

=method vector_state

  my $state = $backend->vector_state('contact');
  # { model => 'text-embedding-3-small', dimensions => 1536, hashes => { '0001' => '9f2c...' } }

Returns what the index of the type holds, as a hash reference: the model as text, the
vector length, and the hash of every entry by id. Without an index, C<model> and
C<dimensions> are undef and C<hashes> is empty.

=method reset_vectors

  $backend->reset_vectors( 'contact', 'text-embedding-3-small', 1536 );

Empties the index of the type and records the model and the vector length for the
entries to come. The model may be an empty text when the engine names none. Throws
C<invalid_argument> unless the length is a positive whole number, and when the model is a
reference. Returns nothing.

=method put_vector

  $backend->put_vector( 'contact', '0001', $hash, \@vector );

Sets the entry of one record, replacing any it had. Throws C<invalid_argument> when the
index has no length yet (L</reset_vectors> comes first), when the hash is not text, or
when the vector is not a list of finite numbers of the index's length; nothing is stored
then. Returns nothing.

=method delete_vector

  $backend->delete_vector( 'contact', '0001' );

Removes the entry of one record. An entry that does not exist, or an index that does not
exist, is no error. Returns nothing.

=method nearest_vectors

  my $hits = $backend->nearest_vectors( 'contact', \@vector, 10, \@ids );
  # [ { id => '0003', score => 0.92 }, { id => '0001', score => 0.71 } ]

Returns an array reference of up to C<$limit> entries most similar to C<$vector> by
cosine similarity, highest score first, ties by id ascending. A zero vector on either
side scores 0. When C<$ids> is a list, only entries with those ids are compared; an id
without an entry is passed over, an id listed twice counts once. When C<$ids> is undef,
all entries are compared. Without an index the result is empty. Throws
C<invalid_argument> when the limit is not a whole number of 0 or more, when C<$ids> is
neither a list nor undef, or, when there is an index, when the vector does not have its
length.

=cut
