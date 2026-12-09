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

  MCP::Data::Error->throw(
    code    => 'invalid_data',
    message => 'born: expected date, got "2023-02-30"',
    details => [ { field => 'born', reason => 'expected date, got "2023-02-30"' } ],
  );

  # elsewhere
  use Scalar::Util qw( blessed );
  unless ( eval { ...; 1 } ) {
    my $err = $@;
    die $err unless blessed $err && $err->isa('MCP::Data::Error');
    warn $err->code, ': ', $err->message, "\n";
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

The codes thrown by the modules of this distribution:

=over 4

=item C<invalid_name>

A type name or record id does not match its pattern (see
L<MCP::Data::Type/valid_name> and L<MCP::Data::Type/valid_id>).

=item C<invalid_type>

A type definition is wrong, a field name that does not match its pattern included;
C<details> name each field and the reason.

=item C<invalid_data>

A record does not fit its type; C<details> name each field and the reason.

=item C<invalid_filter>

A filter, sort, C<limit> or C<offset> is wrong (L<MCP::Data::Filter>).

=item C<invalid_argument>

A caller passed something of the wrong form: a tool argument, an engine name, a vector
of the wrong length.

=item C<unknown_type>, C<unknown_record>

The named type or record does not exist.

=item C<record_exists>

A record with the given id exists already.

=item C<unreadable_type>

A stored type definition cannot be read or is no valid definition of its type.

=item C<unreadable_record>

A record file cannot be read or does not fit its type.

=item C<embedding_failed>, C<not_searchable>

The embedding engine failed, or the type names no fields to embed.

=item C<internal>

Something is broken on the server side, such as a full disk or a bug. No module of this
distribution throws it; L<MCP::Data> reports every exception that is not of this class
with this code.

=back

L<MCP::Data> itself adds C<unknown_tool>, C<type_incompatible>, C<type_not_empty>,
C<type_referenced> and C<dangling_ref>.

=cut

has code => (
  is       => 'ro',
  required => 1,
);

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
