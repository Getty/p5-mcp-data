package MCP::Data::Role::Backend;
# ABSTRACT: The interface every MCP::Data backend implements

use Moo::Role;

our $VERSION = '0.001';

requires qw(
  type_names
  load_type
  save_type
  delete_type
  count_records
  create_record
  get_record
  update_record
  delete_record
  find_records
);

1;

=synopsis

  package My::Backend;
  use Moo;
  with 'MCP::Data::Role::Backend';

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

  1;

  # then
  my $data = MCP::Data->new( backend => My::Backend->new(...) );

=description

The interface between L<MCP::Data> and whatever holds the data. L<MCP::Data> talks to
its backend only through these methods, so a new store needs no change to the server.
L<MCP::Data::Backend::YAML> is the backend this distribution ships.

The role only requires the methods; what each must do is below. Whether a backend keeps
to it is checked by L<MCP::Data::Test::Backend>.

=head2 What the server does, and what the backend still has to

L<MCP::Data> checks every request before it calls the backend: type names, ids, the data
against the type, filters against the type, and that a type is empty before it is
deleted. A backend can still be used without the server, so it checks every type name
and record id again before it builds a path or a key from it, and throws C<invalid_name>
for a bad one (rules in L<MCP::Data::Type/Names and ids>).

=head2 Errors

A backend reports errors by throwing. Domain errors, the ones that say the request or the
stored data is wrong, are L<MCP::Data::Error> objects with these codes:

  invalid_name        a type name or id does not match its pattern
  unknown_type        the type does not exist
  unknown_record      the record does not exist (update, delete)
  record_exists       create_record with an id that is taken
  unreadable_type     a stored type definition cannot be read
  unreadable_record   a stored record cannot be read

L<MCP::Data> passes a domain error's message on to the AI client, so it names no file
system path. Any other exception counts as a failure of the server: the client gets only
C<internal>, the full text goes to stderr.

=head2 Values

Records go in and come out as hashes of field name to value, normalized by
L<MCP::Data::Type/check_record>. A backend must give them back with the same JSON types:
a number stays a number, text stays text (also text such as C<"01234">, C<"yes">,
C<"null"> or C<"1e3">), a boolean stays a boolean, a list stays a list.

=head2 Writing your own backend

=over 4

=item 1.

Write a L<Moo> class that does C<MCP::Data::Role::Backend> and implements the methods
below. If it can store vectors for similarity search, let it do
L<MCP::Data::Role::Backend::Vectors> as well.

=item 2.

Run the contract test against it, with a factory that builds a fresh, empty backend each
time:

  use Test::More;
  use MCP::Data::Test::Backend qw( backend_ok );

  backend_ok( sub { My::Backend->new( ... ) }, 'My::Backend' );

  done_testing;

=item 3.

Hand it to L<MCP::Data>: C<< MCP::Data->new( backend => $backend ) >>.

=back

=head1 REQUIRED METHODS

=method type_names

  my $names = $backend->type_names;    # [ 'firma', 'kontakt' ]

Returns the names of all types, sorted.

=method load_type

  my $type = $backend->load_type('kontakt');

Returns the L<MCP::Data::Type> stored under this name, or undef if there is none; an
unknown type is not an error here. Throws C<invalid_name> for a bad name, and
C<unreadable_type> when the stored definition cannot be read or is no valid definition
of this type. L<MCP::Data> skips a type that throws C<unreadable_type> where it walks
every type (C<type_list>, the ref check of C<type_delete>) and names it in their
C<warnings>; any other exception from here still makes those tools fail.
L<MCP::Data::Test::Backend> checks C<unreadable_type> only when it is given a
C<break_type> hook that breaks a stored definition (see
L<MCP::Data::Test::Backend/Checking unreadable definitions>).

=method save_type

  $backend->save_type($type);

Stores an L<MCP::Data::Type>, creating the type or replacing its definition. Records are
not touched. Returns nothing.

=method delete_type

  $backend->delete_type('kontakt');

Removes the type. The caller has checked that it holds no records. Throws
C<unknown_type> for a type that does not exist.

=method count_records

  my $n = $backend->count_records('kontakt');

Returns the number of records of the type. Throws C<unknown_type>.

=method create_record

  my $id = $backend->create_record( 'kontakt', undef, $data );
  my $id = $backend->create_record( 'firma', 'analytical', $data );

Stores a new record and returns its id. With an id given, that id is used, and
C<record_exists> is thrown if it is taken. Without one, the backend picks the next
number: the highest id that consists of 1 to 18 digits, plus one, padded with zeros to at
least four digits (C<0001>, C<0002>, ..., C<9999>, C<10000>). Ids with letters, and
all-digit ids longer than 18 digits, do not count. Throws C<unknown_type>.

=method get_record

  my $data = $backend->get_record( 'kontakt', '0001' );

Returns the data of the record, or undef if there is none. Throws C<unknown_type>, and
C<unreadable_record> when the stored record cannot be read. It does not check the data
against the type; the caller does.

=method update_record

  $backend->update_record( 'kontakt', '0001', $data );

Replaces the whole record with C<$data>; the caller has merged and checked it. Throws
C<unknown_record> if the record does not exist, and C<unknown_type>.

=method delete_record

  $backend->delete_record( 'kontakt', '0001' );

Removes the record. Throws C<unknown_record> if it does not exist, and C<unknown_type>.

=method find_records

  my $found = $backend->find_records( $type, $filter );
  # { records => [ { id => '0001', data => {...} }, ... ], total => 2, warnings => [] }

Takes an L<MCP::Data::Type> object and an L<MCP::Data::Filter> or undef. With a filter,
returns the records it selects, in its order, cut to its page, and in C<total> the number
of matches before the cut (see L<MCP::Data::Filter> for the rules). Without one, returns
every record of the type sorted by id, with no limit.

Records the backend cannot read or that do not fit the type are skipped and listed in
C<warnings> as C<< { id => ..., reason => ... } >>; they are no error. A stored item
that is no record because its name is no valid record id can be listed there too, with
that name as C<id>, as L<MCP::Data::Backend::YAML> does for a file C<Ada.yaml>.
L<MCP::Data> passes all warnings on from C<record_query> and C<record_search>; when
C<type_define> checks the stored records, it ignores a warning whose C<id> is no valid
record id. Throws C<unknown_type>.

=cut
