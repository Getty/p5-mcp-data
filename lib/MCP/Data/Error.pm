package MCP::Data::Error;
# ABSTRACT: A domain error with code, message and details

use Moo;
use Carp qw( croak );
use namespace::clean;
use overload
  '""'     => 'as_string',
  fallback => 1;

our $VERSION = '0.001';

=synopsis

  use MCP::Data::Error;
  use Scalar::Util qw( blessed );

  my $ok = eval {
    MCP::Data::Error->throw(
      code    => 'invalid_data',
      message => 'born: expected date, got "2023-02-30"',
      details => [ { field => 'born', reason => 'expected date, got "2023-02-30"' } ],
    );
    1;
  };
  unless ($ok) {
    my $err = $@;
    die $err unless blessed $err && $err->isa('MCP::Data::Error');
    print $err->code, ': ', $err->details->[0]{reason}, "\n";
    # invalid_data: expected date, got "2023-02-30"
    print "$err\n";
    # invalid_data: born: expected date, got "2023-02-30"
  }

=description

The exception class for domain errors in L<MCP::Data>: wrong input from a client, a
record that does not fit its type, a file a human broke by hand. Everything that throws
one of these means "the request or the data is wrong", not "the program is broken", so
L<MCP::Data> can tell the two apart: a domain error goes back to the AI client as a
tool result with C<isError> and its text, any other exception is logged to stderr and
reported to the client only as C<internal>.

A backend of your own throws this class (or a subclass) for its domain errors too; see
L<MCP::Data::Role::Backend>.

The object stringifies to C<"code: message">.

=head2 Codes

The codes thrown by the modules of this distribution, each with the modules that throw
it. "A backend" means L<MCP::Data::Backend::YAML> and any backend of your own
(L<MCP::Data::Role::Backend/Errors>). Which tool returns which code is in
L<MCP::Data/ERRORS>.

=over 4

=item C<invalid_name>

A type name or record id does not match its pattern (see
L<MCP::Data::Type/valid_name> and L<MCP::Data::Type/valid_id>). From L<MCP::Data> for
tool arguments, L<MCP::Data::Type/from_definition> for the type name, and a backend for
every name and id it is given. A field name that does not match is C<invalid_type>.

=item C<invalid_type>

A type definition is wrong; C<details> name each field and the reason. From
L<MCP::Data::Type/from_definition>.

=item C<invalid_data>

A record does not fit its type; C<details> name each field and the reason. From
L<MCP::Data::Type/check_record> and L<MCP::Data::Type/merge_record>.

=item C<invalid_filter>

A C<filter>, C<sort>, C<limit> or C<offset> is wrong. From L<MCP::Data::Filter/build>,
and from L<MCP::Data> for the C<limit> of C<record_search>.

=item C<invalid_argument>

A caller passed something of the wrong form. From L<MCP::Data> for a tool argument, and
from C<new> for an embedder with a backend that stores no vectors and for a wrong
C<schema> or C<protected_types>; from
L<MCP::Data::Embedder/from_options> for an engine that is misnamed, missing or cannot be
set up; from a backend for a method argument of the wrong form, such as a vector of the
wrong length.

=item C<invalid_config>

The configuration file of C<mcp-data> or the arguments of
L<MCP::Data::Config/new> are wrong; C<details> name each problem by its path in the
file, such as C<api.keys[1].key_env>. From L<MCP::Data::Config>. Never holds a key or a
password.

=item C<unknown_type>, C<unknown_record>

The named type or record does not exist. From L<MCP::Data> and a backend.

=item C<record_exists>

A record with the given id exists already. From a backend.

=item C<unreadable_type>

A stored type definition cannot be read or is no valid definition of its type. From a
backend.

=item C<unreadable_record>

A stored record cannot be read or does not fit its type. From a backend when it cannot
read the record, and from L<MCP::Data> when the record no longer fits its type.

=item C<embedding_failed>

The embedding engine failed. From L<MCP::Data::Embedder/embed> and from
L<MCP::Data::Search> for the search text.

=item C<not_searchable>

The type names no fields to embed. From L<MCP::Data::Search>.

=item C<unknown_tool>

No tool has the given name. From L<MCP::Data/call_tool>.

=item C<type_incompatible>, C<type_not_empty>, C<type_referenced>, C<dangling_ref>

A stored record does not fit a new definition, a type to delete still has records or is
referred to, a ref target does not exist. From L<MCP::Data>.

=item C<schema_locked>

The schema is locked, so types can be neither defined nor deleted. From
L<MCP::Data/call_tool> for C<type_define> and C<type_delete> when
L<MCP::Data/schema> is C<locked>.

=item C<type_protected>

The type is protected and can be neither redefined nor deleted. From L<MCP::Data> for
C<type_define> and C<type_delete> on a type of L<MCP::Data/protected_types>.

=item C<internal>

Something is broken on the server side, such as a full disk or a bug. No module of this
distribution throws it; L<MCP::Data> reports every exception that is not of this class
with this code.

=back

=cut

has code => (
  is       => 'ro',
  required => 1,
);

=head1 ATTRIBUTES

=attr code

Required. A short machine-readable word, such as C<invalid_data> or C<unknown_type>.

=cut

has message => (
  is       => 'ro',
  required => 1,
);

=attr message

Required. Text for a human or an AI that says what was wrong and where. It goes to the
AI client as it is, so it should name no file system path.

=cut

has details => (
  is => 'ro',
);

=attr details

Optional. A list of hashes, each C<< { field => ..., reason => ... } >> or
C<< { id => ..., reason => ... } >>, one per problem found. Undef when the error has no
details.

=cut

sub throw {
  my ( $self, %arg ) = @_;
  croak $self->new(%arg);
}

=head1 METHODS

=method throw

  MCP::Data::Error->throw( code => 'unknown_type', message => 'no such type "x"' );

Builds the error from the arguments and dies with it (through C<croak>). Never returns.

=cut

sub as_string {
  my ( $self ) = @_;
  return $self->code.': '.$self->message;
}

=method as_string

  print $err->as_string;    # "unknown_type: no such type \"x\""

Returns C<code> and C<message> joined by C<": ">. The object stringifies to the same.

=cut

1;
