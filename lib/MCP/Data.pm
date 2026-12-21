package MCP::Data;
# ABSTRACT: MCP server for simple data types on a pluggable backend

use Moo;
use B ();
use Carp qw( croak );
use JSON::MaybeXS qw( JSON );
use MCP::Data::Error;
use MCP::Data::Filter;
use MCP::Data::Search;
use MCP::Data::Type;
use MCP::Server;
use Scalar::Util qw( blessed );
use namespace::clean;

our $VERSION = '0.001';

=synopsis

  use MCP::Data;
  use MCP::Data::Backend::YAML;
  use MCP::Data::Embedder;

  my $data = MCP::Data->new(
    backend  => MCP::Data::Backend::YAML->new( dir => './data' ),
    embedder => MCP::Data::Embedder->from_options(      # optional, needs Langertha
      engine => 'OpenAI',
      model  => 'text-embedding-3-small',
    ),
  );

  # serve MCP over stdin and stdout until stdin closes;
  # stdout carries only protocol messages
  my $server = $data->server;
  $server->log->handle( \*STDERR );
  $server->to_stdio;

  # or call a tool directly, without the protocol
  my $res = $data->call_tool( record_get => { type => 'contact', id => '0001' } );
  # { ok => 1, result => { record => { type => 'contact', id => '0001', data => {...} } } }
  # { ok => 0, error  => { code => 'unknown_type', message => 'no such type "contact"', details => [] } }

Most people do not write this code: L<mcp-data> does it, and an MCP client starts that
program:

  mcp-data --dir /home/me/mcp-data

=description

An MCP server through which an AI defines simple data types, stores records of them and
queries them: a small database for an AI client. The tools are fixed (see L</TOOLS>);
what the AI defines are the types, not new tools.

The data sits behind a backend, any object that does L<MCP::Data::Role::Backend>.
L<MCP::Data::Backend::YAML>, which ships with this distribution, keeps one directory per
type and one YAML file per record. Every request is checked before it reaches the
backend: tool arguments, type names and record ids, record data against its type
(L<MCP::Data::Type>), filters against the type (L<MCP::Data::Filter>).

With an L</embedder>, and a backend that also does
L<MCP::Data::Role::Backend::Vectors>, the server adds the tool C<record_search>, a
similarity search run by L<MCP::Data::Search>. Without an embedder the tool does not
exist; an embedder with a backend without that role is refused by C<new>. See
L</SIMILARITY SEARCH>.

The protocol itself is the work of L<MCP::Server> from the L<MCP> distribution; this
class registers the tools with it and turns every outcome into a tool result. A wrong
request comes back as a result with C<isError>, not as a protocol error, so the AI sees
what was wrong and can correct it; see L</ERRORS>.

=cut

has backend => (
  is       => 'ro',
  required => 1,
);

=head1 ATTRIBUTES

=attr backend

Required. The object that holds the data, for example L<MCP::Data::Backend::YAML>. It
must do L<MCP::Data::Role::Backend>; for anything else C<new> throws an
L<MCP::Data::Error> C<invalid_argument>:

  backend: must do MCP::Data::Role::Backend

with one detail C<< { field => 'backend', reason => ... } >>. Its domain errors
are L<MCP::Data::Error> objects, which reach the AI as they are; any other exception it
throws becomes C<internal> (L</ERRORS>).

=cut

has embedder => (
  is => 'ro',
);

=attr embedder

Optional. Any object with C<embed($text)>, which returns a list of numbers, and
C<model>, which returns text or undef, such as L<MCP::Data::Embedder>. It switches on
C<record_search> and the upkeep of the vector index (L</SIMILARITY SEARCH>), and needs a
L</backend> that does L</vectors_role>. With a backend without that role, C<new> throws
an L<MCP::Data::Error> C<invalid_argument>:

  embedder: needs a backend that does MCP::Data::Role::Backend::Vectors

with one detail C<< { field => 'embedder', reason => ... } >>. C<new> does not check the
embedder's own methods; a broken embedder shows up on the first embedding.

=cut

has schema => (
  is      => 'ro',
  default => 'open',
);

=attr schema

Optional, C<open> (the default) or C<locked>. With C<locked> the AI cannot change the
set of types: C<type_define> and C<type_delete> are left out of L</tool_specs>, and
L</call_tool> answers them with C<schema_locked>. Types then come only from
L</protected_types> or from definitions an operator puts into the backend. Anything else
makes C<new> throw C<invalid_argument> with field C<schema>.

=cut

has protected_types => (
  is      => 'ro',
  default => sub { {} },
);

=attr protected_types

Optional, default empty. A hash of type name to type definition, the form
C<type_define> takes; C<name> may be left out, and when given it must be the key:

  protected_types => {
    book => { fields => { title => { type => 'string', required => 1 } } },
  }

C<new> brings each of these types to its definition in the backend: a missing type is
created, one with another definition is replaced under the rules of C<type_define>, so
its stored records must fit (L</type_define>); an equal one is left alone. All types are
checked before anything is written, inside the backend's
L<MCP::Data::Role::Backend/with_write_lock> when it has one. When a type cannot be
brought to its definition, C<new> throws the error C<type_define> would give for it
(C<type_incompatible>, C<unreadable_type>) and changes nothing; when several cannot, the
error of the first by name, with the messages of all joined by C<;> and the details of
all, a record id then written C<type/id>. When the backend dies while writing, the types
written so far are put back, a replaced one to its old definition, a new one deleted, and
C<new> throws the backend's error as it is; a step of that rollback that fails too is
written to stderr.

Afterwards the types are protected (L</is_protected>): C<type_define> and C<type_delete>
on them give C<type_protected>, C<type_list> and C<type_get> show them with
C<"protected": true>. Their records stay free to change. A value that is no hash, or a
definition that is wrong, makes C<new> throw C<invalid_argument> with one detail per
problem, its field the path as in L<MCP::Data::Config>, such as
C<protected_types.book.fields.title> for a field and C<protected_types.book.embed> for a
key of the definition.

=cut

has server => (
  is       => 'lazy',
  init_arg => undef,
);

=attr server

The L<MCP::Server> (see L</server_class>) with every tool of L</tool_specs> registered,
built on first use, named C<mcp-data> and carrying the version of this module. Run it
with C<to_stdio> as in the L</SYNOPSIS>. Each C<tools/call> runs L</call_tool> and turns
its outcome into a tool result (L</Results>, L</ERRORS>). It is no argument of C<new>:
a C<server> passed there is ignored.

=cut

# The tool table: a list of specs, see tool_specs.
has _tools => (
  is       => 'lazy',
  init_arg => undef,
);

# The protected types as MCP::Data::Type objects, by name; built and checked
# by BUILD.
has _protected => (
  is       => 'lazy',
  init_arg => undef,
);

# The MCP::Data::Search object, or undef: search is active only with an
# embedder and a backend that stores vectors.
has _search => (
  is       => 'lazy',
  init_arg => undef,
);

sub error_class  { 'MCP::Data::Error' }

=head1 METHODS

=method error_class

Returns C<MCP::Data::Error>, the class this module throws. An L<MCP::Data::Error> (or
an object of a subclass) from any part of a tool call is a domain error and goes to the
AI as one; anything else is C<internal>. That holds whatever this method returns, so
the errors of the backend, L<MCP::Data::Type> and L<MCP::Data::Filter> stay domain
errors; a subclass that overrides it returns a subclass of L<MCP::Data::Error>, or its
own errors become C<internal>.

=cut

sub type_class   { 'MCP::Data::Type' }

=method type_class

Returns C<MCP::Data::Type>, the class that checks names, ids, type definitions and
records.

=cut

sub filter_class { 'MCP::Data::Filter' }

=method filter_class

Returns C<MCP::Data::Filter>, the class that checks C<filter>, C<sort>, C<limit> and
C<offset>.

=cut

sub search_class { 'MCP::Data::Search' }

=method search_class

Returns C<MCP::Data::Search>, the class built with L</backend> and L</embedder> when
search is active.

=cut

sub server_class { 'MCP::Server' }

=method server_class

Returns C<MCP::Server>, the class L</server> is built from.

=cut

sub vectors_role { 'MCP::Data::Role::Backend::Vectors' }

=method vectors_role

Returns C<MCP::Data::Role::Backend::Vectors>, the role the L</backend> must do when an
L</embedder> is set.

A subclass can override any of these six to use classes of its own.

=cut

# The maximum number of records type_define names when it refuses a definition.
use constant MAX_INCOMPATIBLE => 20;

# record_search: limit default and maximum.
use constant {
  SEARCH_LIMIT_DEFAULT => 10,
  SEARCH_LIMIT_MAX     => 100,
};

sub BUILD {
  my ( $self ) = @_;
  my $backend = $self->backend;
  $self->_throw( invalid_argument => 'backend: must do MCP::Data::Role::Backend',
    [ { field => 'backend', reason => 'must do MCP::Data::Role::Backend' } ] )
    unless blessed $backend && $backend->DOES('MCP::Data::Role::Backend');
  if ( defined $self->embedder ) {
    my $reason = 'needs a backend that does '.$self->vectors_role;
    $self->_throw( invalid_argument => 'embedder: '.$reason, [ { field => 'embedder', reason => $reason } ] )
      unless $self->_backend_does_vectors;
  }
  my @details = (
    defined $self->schema && !ref $self->schema && $self->schema =~ /\A(?:open|locked)\z/
      ? () : { field => 'schema', reason => 'must be open or locked' },
    $self->_protected_type_problems,
  );
  $self->_throw( invalid_argument => join( '; ', map { $_->{field}.': '.$_->{reason} } @details ), \@details )
    if @details;
  $self->_with_write_lock( sub { $self->_sync_protected_types } ) if %{ $self->_protected };
}

# One { field, reason } per problem of protected_types, each named by its path.
sub _protected_type_problems {
  my ( $self ) = @_;
  my $types = $self->protected_types;
  return { field => 'protected_types', reason => 'must be a hash of type name to definition' }
    unless ref $types eq 'HASH';
  my @details;
  for my $name ( sort keys %$types ) {
    my ( $def, $path ) = ( $types->{$name}, 'protected_types.'.$name );
    if ( ref $def ne 'HASH' ) {
      push @details, { field => $path, reason => 'must be a type definition' };
      next;
    }
    if ( exists $def->{name} && !( defined $def->{name} && !ref $def->{name} && $def->{name} eq $name ) ) {
      push @details, { field => $path.'.name', reason => 'must be the type name "'.$name.'" or left out' };
      next;
    }
    next if eval { $self->type_class->from_definition( { %$def, name => $name } ); 1 };
    my $err = $@;
    croak $err unless blessed $err && $err->isa('MCP::Data::Error');
    if ( $err->code eq 'invalid_name' ) {
      push @details, { field => $path, reason => 'type name must match ^[a-z][a-z0-9_]{0,63}$' };
      next;
    }
    # The type class names a field problem by the field name alone and a problem
    # of the definition by its key, so a field called embed looks like the key
    # embed. A check of the fields alone tells which problems are the fields',
    # as MCP::Data::Config does it.
    my %of_field;
    if ( ref $def->{fields} eq 'HASH' && %{ $def->{fields} } ) {
      eval { $self->type_class->from_definition( { name => $name, fields => $def->{fields} } ) };
      my $fields_err = $@;
      $of_field{ $_->{field}."\0".$_->{reason} }++
        for blessed $fields_err && $fields_err->isa('MCP::Data::Error') ? @{ $fields_err->details // [] } : ();
    }
    for my $problem ( @{ $err->details // [] } ) {
      my $key = $problem->{field}."\0".$problem->{reason};
      my $of_field = $of_field{$key} && $of_field{$key}--;
      push @details, { field => $path.( $of_field ? '.fields.' : '.' ).$problem->{field}, reason => $problem->{reason} };
    }
  }
  return @details;
}

sub _build__protected {
  my ( $self ) = @_;
  my $types = $self->protected_types;
  return { map { $_ => $self->type_class->from_definition( { %{ $types->{$_} }, name => $_ } ) } keys %$types };
}

# Brings every protected type to its definition: all are checked first, as
# type_define would check them, and only when none fails is anything written.
sub _sync_protected_types {
  my ( $self ) = @_;
  my $json = JSON->new->canonical(1)->convert_blessed(1);
  my ( @save, @failed );
  for my $name ( sort keys %{ $self->_protected } ) {
    my $type = $self->_protected->{$name};
    my $ok = eval {
      my $stored = $self->backend->load_type($name);
      if ( !$stored ) {
        push @save, [ $type, undef ];
      }
      elsif ( $json->encode( $stored->to_definition ) ne $json->encode( $type->to_definition ) ) {
        $self->_check_existing_records($type);
        push @save, [ $type, $stored ];
      }
      1;
    };
    next if $ok;
    my $err = $@;
    croak $err unless blessed $err && $err->isa('MCP::Data::Error');
    push @failed, [ $name, $err ];
  }
  croak $failed[0][1] if @failed == 1;
  if (@failed) {
    $self->_throw(
      $failed[0][1]->code,
      join( '; ', map { $_->[1]->message } @failed ),
      [ map {
        my $name = $_->[0];
        map { defined $_->{id} ? { %$_, id => $name.'/'.$_->{id} } : $_ } @{ $_->[1]->details // [] }
      } @failed ],
    );
  }
  my @done;
  for my $step (@save) {
    push @done, $step;
    next if eval { $self->backend->save_type( $step->[0] ); 1 };
    my $err = $@;
    $self->_roll_back_protected( reverse @done );
    # die, not croak: the backend's exception goes on unchanged, a text one too.
    die $err;
  }
  return;
}

# After a failed save: each type tried so far gets its stored definition back,
# one that was new is deleted. A step that fails goes to stderr only, as it may
# name a path; the rest still run.
sub _roll_back_protected {
  my ( $self, @steps ) = @_;
  for my $step (@steps) {
    my ( $type, $stored ) = @$step;
    next if eval {
      if ($stored) {
        $self->backend->save_type($stored);
      }
      elsif ( eval { $self->backend->load_type( $type->name ) } ) {
        $self->backend->delete_type( $type->name );
      }
      1;
    };
    my $text = ''.$@;
    $text .= "\n" unless $text =~ /\n\z/;
    print STDERR 'mcp-data: rollback of protected type "'.$type->name.'" failed: '.$text;
  }
  return;
}

sub is_protected {
  my ( $self, $name ) = @_;
  return defined $name && !ref $name && $self->_protected->{$name} ? 1 : 0;
}

=method is_protected

  my $yes = $data->is_protected('book');

Returns 1 when the type of that name is one of L</protected_types>, else 0. The type
tools ask only this, so a subclass can protect types from another source by overriding
it.

=cut

# The tools that change the set of types, absent while the schema is locked.
sub _schema_tool {
  my ( $self, $name ) = @_;
  return defined $name && !ref $name && ( $name eq 'type_define' || $name eq 'type_delete' ) ? 1 : 0;
}

sub _backend_does_vectors {
  my ( $self ) = @_;
  my $backend = $self->backend;
  return blessed $backend && $backend->can('does') && $backend->does( $self->vectors_role );
}

sub _build__search {
  my ( $self ) = @_;
  return unless defined $self->embedder && $self->_backend_does_vectors;
  return $self->search_class->new( backend => $self->backend, embedder => $self->embedder );
}

#### Tool table

# Each spec: name, description, annotations, parameters (an ordered list of
# { name, kind, required, description }; kind is text, id, object, list or
# any) and method, the method that runs the tool with the checked arguments.
# Later cards add their specs here, and only here.
sub tool_specs {
  my ( $self ) = @_;
  my $locked = $self->schema eq 'locked';
  return (
    ( grep { !( $locked && $self->_schema_tool( $_->{name} ) ) } $self->_type_tool_specs ),
    $self->_record_tool_specs,
    $self->_search ? $self->_search_tool_specs : (),
  );
}

=method tool_specs

  my @specs = $data->tool_specs;

Returns the tools this server offers: the four type tools (only C<type_list> and
C<type_get> when L</schema> is C<locked>), the five record tools and, when search is
active, C<record_search>. Each is a hash:

=over 4

=item C<name>, C<description>

The tool name and the text the AI reads.

=item C<annotations>

A hash of the four hints with JSON booleans (L</Annotations>).

=item C<parameters>

A list of C<< { name, kind, required, description } >>. C<kind> says what
L</call_tool> accepts before the tool runs: C<text>, C<id> (text or a whole number,
L</Arguments>), C<object>, C<list>, or C<any>, which the tool checks itself.

=item C<method>

The name of the method that runs the tool. It gets a hash of the checked arguments and
returns the result hash.

=item C<write_lock>

True for the tools that write, and for C<record_search>, which writes the vector index:
L</call_tool> runs their method inside the backend's
L<MCP::Data::Role::Backend/with_write_lock>, when the backend has it, so several
processes can write to one store. Absent for the reading tools.

=back

The table is read once, when L</server> or L</call_tool> first needs it; a subclass
extends it by overriding this method.

=cut

sub _build__tools {
  my ( $self ) = @_;
  return [ $self->tool_specs ];
}

sub _tool_spec {
  my ( $self, $name ) = @_;
  return unless defined $name && !ref $name;
  my ( $spec ) = grep { $_->{name} eq $name } @{ $self->_tools };
  return $spec;
}

# All four hints, always set: the spec defaults (destructive, open world) do
# not fit this server (docs/research/mcp-spec.md §1.4).
sub _annotations {
  my ( $self, %hint ) = @_;
  return { map { $_ => $hint{$_} ? JSON->true : JSON->false }
    qw( readOnlyHint destructiveHint idempotentHint openWorldHint ) };
}

# Parameters get a description only: a type or required list in the schema
# would make MCP::Server answer a bare -32602 instead of a tool result the
# model can correct (docs/research/mcp-spec.md §1.4, §2.1 gap 1). So a
# required parameter says so in its description (k30).
sub _input_schema {
  my ( $self, $spec ) = @_;
  return {
    type       => 'object',
    properties => {
      map {
        $_->{name} => { description => ( $_->{required} ? 'Required. ' : '' ).$_->{description} }
      } @{ $spec->{parameters} }
    },
  };
}

sub _type_tool_specs {
  my ( $self ) = @_;
  my $name_param = {
    name        => 'name',
    kind        => 'text',
    required    => 1,
    description => 'Type name.',
  };
  return (
    {
      name        => 'type_define',
      description => join( ' ',
        'Define a data type, or replace the definition of an existing one.',
        'Type and field names match ^[a-z][a-z0-9_]{0,63}$; the field name "id" is reserved.',
        'Field types: string, integer, number, boolean, date (YYYY-MM-DD), list (with items: string,',
        'integer, number, boolean or date) and ref (with ref_type, the name of the type it points to).',
        'A field is optional unless it has required: true.',
        'Replacing a definition fails with type_incompatible when existing records would not fit it.',
        'Protected types (protected: true in type_list) cannot be redefined.',
      ),
      annotations => $self->_annotations( idempotentHint => 1 ),
      method      => '_tool_type_define',
      write_lock  => 1,
      parameters  => [
        { %$name_param, description => 'Type name, matching ^[a-z][a-z0-9_]{0,63}$.' },
        {
          name        => 'fields',
          kind        => 'object',
          required    => 1,
          description => 'Field name => { type, required?, description?, items? (list), ref_type? (ref) }.',
        },
        {
          name        => 'description',
          kind        => 'text',
          description => 'What the records of this type are.',
        },
        {
          name        => 'embed',
          kind        => 'list',
          description => join( ' ',
            'Field names whose text is used for similarity search with record_search.',
            'Only has effect on a server with an embedding engine; only such a server offers record_search.',
          ),
        },
      ],
    },
    {
      name        => 'type_list',
      description => join( ' ',
        'List the data types with their description and number of records;',
        'protected: true marks a type the server set: its records can change, its definition cannot.',
        'Returns types and warnings (types whose stored definition cannot be read; they are not listed).',
      ),
      annotations => $self->_annotations( readOnlyHint => 1, idempotentHint => 1 ),
      method      => '_tool_type_list',
      parameters  => [],
    },
    {
      name        => 'type_get',
      description => 'Get the definition of a data type.',
      annotations => $self->_annotations( readOnlyHint => 1, idempotentHint => 1 ),
      method      => '_tool_type_get',
      parameters  => [$name_param],
    },
    {
      name        => 'type_delete',
      description => join( ' ',
        'Delete a data type. Only a type without records that no other type refers to with ref_type,',
        'and not a protected one.',
        'Another type whose stored definition cannot be read is skipped in that check and named in warnings',
        '(present only then).',
      ),
      annotations => $self->_annotations( destructiveHint => 1 ),
      method      => '_tool_type_delete',
      write_lock  => 1,
      parameters  => [$name_param],
    },
  );
}

# filter, sort, limit and offset have kind "any": MCP::Data::Filter->build
# checks their form, so a bad one is invalid_filter naming the parameter.
sub _record_tool_specs {
  my ( $self ) = @_;
  my $type_param = {
    name        => 'type',
    kind        => 'text',
    required    => 1,
    description => 'Type name.',
  };
  my $id_param = {
    name        => 'id',
    kind        => 'id',
    required    => 1,
    description => 'Record id, matching ^[a-z0-9][a-z0-9_-]{0,63}$.',
  };
  return (
    {
      name        => 'record_create',
      description => join( ' ',
        'Create a record of a type. Without id the next free number is used (0001, 0002, ...).',
        'Every ref field must name an existing record of its ref_type.',
      ),
      annotations => $self->_annotations(),
      method      => '_tool_record_create',
      write_lock  => 1,
      parameters  => [
        $type_param,
        {
          name        => 'data',
          kind        => 'object',
          required    => 1,
          description => 'Field name => value, as the type defines the fields.',
        },
        { %$id_param, required => 0, description => 'Record id, matching ^[a-z0-9][a-z0-9_-]{0,63}$; optional.' },
      ],
    },
    {
      name        => 'record_get',
      description => 'Get one record by type and id.',
      annotations => $self->_annotations( readOnlyHint => 1, idempotentHint => 1 ),
      method      => '_tool_record_get',
      parameters  => [ $type_param, $id_param ],
    },
    {
      name        => 'record_update',
      description => join( ' ',
        'Change fields of a record: named fields are replaced, a field set to null is removed,',
        'fields not named stay. The result is checked as a whole.',
      ),
      annotations => $self->_annotations( idempotentHint => 1 ),
      method      => '_tool_record_update',
      write_lock  => 1,
      parameters  => [
        $type_param,
        $id_param,
        {
          name        => 'data',
          kind        => 'object',
          required    => 1,
          description => 'Field name => new value, or null to remove the field.',
        },
      ],
    },
    {
      name        => 'record_delete',
      description => join( ' ',
        'Delete a record by type and id.',
        'Refs of other records that refer to it are not checked and stay: they point to nothing.',
      ),
      annotations => $self->_annotations( destructiveHint => 1 ),
      method      => '_tool_record_delete',
      write_lock  => 1,
      parameters  => [ $type_param, $id_param ],
    },
    {
      name        => 'record_query',
      description => join( ' ',
        'Find records of a type. All conditions must match.',
        'filter: { field: value } is equality; { field: { op: value } } with op one of',
        'eq, ne, gt, gte, lt, lte, in (value is a list), contains (text: part of it, ignoring case;',
        'list: has the element) and exists (true or false).',
        'gt, gte, lt and lte are not allowed on boolean, list and ref fields; list fields allow only',
        'contains and exists. The pseudo field id can be filtered and sorted as text.',
        'A record without the field matches no condition but exists: false.',
        'Returns records, total (matches before limit and offset) and warnings (records that could',
        'not be read or do not fit the type, and stored items whose name is not a valid record id).',
      ),
      annotations => $self->_annotations( readOnlyHint => 1, idempotentHint => 1 ),
      method      => '_tool_record_query',
      parameters  => [
        $type_param,
        { name => 'filter', kind => 'any', description => 'Field name => value or { op => value }.' },
        {
          name        => 'sort',
          kind        => 'any',
          description => 'List of { field, dir } with dir asc or desc; default by id ascending.',
        },
        { name => 'limit',  kind => 'any', description => 'At most this many records, 1 to 500, default 50.' },
        { name => 'offset', kind => 'any', description => 'Skip this many records first, default 0.' },
      ],
    },
  );
}

# Only with search active. openWorldHint is true: the tool calls the
# embedding service (design, "Werkzeuge").
sub _search_tool_specs {
  my ( $self ) = @_;
  return (
    {
      name        => 'record_search',
      description => join( ' ',
        'Find the records of a type whose text is most similar in meaning to the given text.',
        'Only types with embed fields can be searched.',
        'filter narrows the records first, as in record_query.',
        'Returns records with score (higher is more similar), most similar first, and warnings',
        '(records that could not be read or embedded, and stored items whose name is not a valid',
        'record id).',
      ),
      annotations => $self->_annotations( readOnlyHint => 1, idempotentHint => 1, openWorldHint => 1 ),
      method      => '_tool_record_search',
      write_lock  => 1,
      parameters  => [
        { name => 'type', kind => 'text', required => 1, description => 'Type name.' },
        { name => 'text', kind => 'text', required => 1, description => 'The text to search for.' },
        {
          name        => 'limit',
          kind        => 'any',
          description => 'At most this many records, 1 to '.SEARCH_LIMIT_MAX.', default '.SEARCH_LIMIT_DEFAULT.'.',
        },
        { name => 'filter', kind => 'any', description => 'Field name => value or { op => value }, as in record_query.' },
      ],
    },
  );
}

#### Server

sub _build_server {
  my ( $self ) = @_;
  my $server = $self->server_class->new(
    name    => 'mcp-data',
    version => $VERSION,
  );
  for my $spec ( @{ $self->_tools } ) {
    my $name = $spec->{name};
    $server->tool(
      name         => $name,
      description  => $spec->{description},
      input_schema => $self->_input_schema($spec),
      annotations  => $spec->{annotations},
      code         => sub {
        my ( $tool, $args ) = @_;
        return $self->_tool_result( $tool, $self->call_tool( $name, $args ) );
      },
    );
  }
  return $server;
}

# A domain error goes back as an isError result, never as a JSON-RPC error,
# so the model sees what was wrong (docs/research/mcp-spec.md §1.4, §2.1 gap 2).
# The text is "code: message", then one "- where: reason" line per detail. A
# message that only joins the details gives way to their count, so each
# detail is in the text once (k28).
sub _tool_result {
  my ( $self, $tool, $res ) = @_;
  return $tool->structured_result( $res->{result} ) if $res->{ok};
  my $error = $res->{error};
  my @lines = map { ( $_->{field} // $_->{id} // '' ).': '.( $_->{reason} // '' ) } @{ $error->{details} };
  my $head  = @lines && $error->{message} eq join( '; ', @lines )
    ? scalar(@lines).( @lines > 1 ? ' problems' : ' problem' )
    : $error->{message};
  return $tool->text_result( join( "\n", $error->{code}.': '.$head, map { '- '.$_ } @lines ), 1 );
}

#### Calling a tool

sub call_tool {
  my ( $self, $name, $args ) = @_;
  my $result;
  my $ok = eval {
    $self->_throw( schema_locked => 'the schema is locked, '.$name.' is not available' )
      if $self->schema eq 'locked' && $self->_schema_tool($name);
    my $spec = $self->_tool_spec($name)
      // $self->_throw( unknown_tool => 'no tool '.$self->_show($name) );
    my $checked = $self->_check_arguments( $spec, $args );
    my $method  = $spec->{method};
    $result = $spec->{write_lock}
      ? $self->_with_write_lock( sub { $self->$method($checked) } )
      : $self->$method($checked);
    1;
  };
  return { ok => 1, result => $result } if $ok;
  return { ok => 0, error => $self->_error_hash( $name, $@ ) };
}

# A writing tool runs whole under the backend's lock, when it has one: checks,
# id choice, writes and index (docs/research/rest-api.md §5.3, k40).
sub _with_write_lock {
  my ( $self, $code ) = @_;
  my $backend = $self->backend;
  return $backend->can('with_write_lock') ? $backend->with_write_lock($code) : $code->();
}

=method call_tool

  my $res = $data->call_tool( record_query => { type => 'contact', limit => 10 } );

Runs one tool by name with a hash of arguments (undef counts as an empty hash), as the
L</server> does for each C<tools/call>, and never dies. Returns
C<< { ok => 1, result => {...} } >> with the result described under L</TOOLS>, or
C<< { ok => 0, error => { code, message, details } } >> as described under L</ERRORS>.
A name that is no tool of L</tool_specs> gives the code C<unknown_tool>, but
C<type_define> and C<type_delete> on a server whose L</schema> is C<locked> give
C<schema_locked>; arguments that are no hash give C<invalid_argument>. The text of an C<internal> error goes to stderr.

=cut

sub _error_hash {
  my ( $self, $name, $err ) = @_;
  if ( blessed $err && $err->isa('MCP::Data::Error') ) {
    return {
      code    => $err->code,
      message => $err->message,
      details => $err->details // [],
    };
  }
  # Anything else may carry file paths: the full text goes to stderr only.
  my $text = ''.$err;
  $text .= "\n" unless $text =~ /\n\z/;
  print STDERR 'mcp-data: tool '.( defined $name && !ref $name ? $name : '?' ).' failed: '.$text;
  return {
    code    => 'internal',
    message => 'internal error, the server log has the details',
    details => [],
  };
}

sub _throw {
  my ( $self, $code, $message, $details ) = @_;
  $self->error_class->throw(
    code    => $code,
    message => $message,
    defined $details ? ( details => $details ) : (),
  );
}

# Checks presence and form of every argument; returns the arguments that are
# set (null counts as not given). Unknown arguments are refused.
sub _check_arguments {
  my ( $self, $spec, $args ) = @_;
  $args //= {};
  $self->_throw( invalid_argument => 'arguments: must be an object',
    [ { field => 'arguments', reason => 'must be an object' } ] )
    unless ref $args eq 'HASH';

  my %param = map { $_->{name} => $_ } @{ $spec->{parameters} };
  my ( %checked, @details );
  for my $key ( sort keys %$args ) {
    push @details, { field => $key, reason => 'unknown argument, '.$spec->{name}.' has no such parameter' }
      unless $param{$key};
  }
  for my $p ( @{ $spec->{parameters} } ) {
    my $value = $args->{ $p->{name} };
    if ( !defined $value ) {
      push @details, { field => $p->{name}, reason => 'is required' } if $p->{required};
      next;
    }
    my $kind = $p->{kind};
    my $fits = $kind eq 'any' ? 1
      : $kind eq 'text' ? $self->_is_text($value)
      : $kind eq 'id'     ? $self->_is_text($value) || $self->_is_whole($value)
      : $kind eq 'object' ? ref $value eq 'HASH'
      : $kind eq 'list'   ? ref $value eq 'ARRAY'
      : croak __PACKAGE__.'->_check_arguments unknown parameter kind '.$kind;
    if ( !$fits ) {
      push @details, { field => $p->{name}, reason => 'must be '.( $kind eq 'object' ? 'an object' : $kind eq 'list' ? 'a list' : 'text' ) };
      next;
    }
    $checked{ $p->{name} } = $kind eq 'id' ? ''.$value : $value;
  }
  $self->_throw( invalid_argument => join( '; ', map { $_->{field}.': '.$_->{reason} } @details ), \@details )
    if @details;
  return \%checked;
}

# Text as JSON has it: a string, not a number or boolean. A scalar that has
# number flags and no string flag would be sent as a JSON number.
sub _is_text {
  my ( $self, $value ) = @_;
  return 0 unless defined $value && !ref $value;
  my $flags = B::svref_2object( \$value )->FLAGS;
  return ( $flags & ( B::SVp_IOK() | B::SVp_NOK() ) ) && !( $flags & B::SVp_POK() ) ? 0 : 1;
}

# A record id may also come as a JSON number: a client sends a digits-only id
# so, as the schema names no type (k32). Only a whole number >= 0 counts; its
# decimal text is the id. A boolean or 1e+20 never reads as digits.
sub _is_whole {
  my ( $self, $value ) = @_;
  return defined $value && !ref $value && $value =~ /\A[0-9]+\z/ ? 1 : 0;
}

sub _show {
  my ( $self, $value ) = @_;
  return !defined $value ? 'null'
    : ref $value ? 'a '.( ref $value eq 'HASH' ? 'object' : ref $value eq 'ARRAY' ? 'list' : 'value' )
    : '"'.$value.'"';
}

# A type name from a request, checked before it reaches the backend. $param is
# the parameter that carried it, name by default.
sub _type_name {
  my ( $self, $name, $param ) = @_;
  $self->_throw( invalid_name => 'invalid type name '.$self->_show($name),
    [ { field => $param // 'name', reason => 'must match ^[a-z][a-z0-9_]{0,63}$' } ] )
    unless $self->type_class->valid_name($name);
  return $name;
}

sub _known_type {
  my ( $self, $name, $param ) = @_;
  return $self->backend->load_type( $self->_type_name( $name, $param ) )
    // $self->_throw( unknown_type => 'no such type "'.$name.'"' );
}

# A record id from a request, checked before it reaches the backend.
sub _record_id {
  my ( $self, $id ) = @_;
  $self->_throw( invalid_name => 'invalid record id '.$self->_show($id),
    [ { field => 'id', reason => 'must match ^[a-z0-9][a-z0-9_-]{0,63}$' } ] )
    unless $self->type_class->valid_id($id);
  return $id;
}

#### Type tools

sub _refuse_protected {
  my ( $self, $name, $what ) = @_;
  $self->_throw( type_protected => 'type "'.$name.'" is protected, it cannot be '.$what )
    if $self->is_protected($name);
  return;
}

sub _tool_type_define {
  my ( $self, $args ) = @_;
  $self->_refuse_protected( $args->{name}, 'redefined' );
  my $type = $self->type_class->from_definition($args);
  $self->_check_existing_records($type) if $self->backend->load_type( $type->name );
  $self->backend->save_type($type);
  return { type => $type->to_definition };
}

# Every record of the existing type must fit the new definition. Only the form
# of a ref is checked, not whether its target exists (design, "Verweise").
sub _check_existing_records {
  my ( $self, $type ) = @_;
  # A warning whose id is no valid record id names a misnamed file, no record.
  my $warnings = [ grep { $self->type_class->valid_id( $_->{id} ) }
    @{ $self->backend->find_records( $type, undef )->{warnings} } ];
  return unless @$warnings;
  my @details = map { { id => $_->{id}, reason => $_->{reason} } }
    @$warnings[ 0 .. ( @$warnings > MAX_INCOMPATIBLE ? MAX_INCOMPATIBLE : scalar @$warnings ) - 1 ];
  $self->_throw( type_incompatible =>
    scalar(@$warnings).' existing record(s) of type "'.$type->name.'" do not fit the new definition'
      .( @$warnings > MAX_INCOMPATIBLE ? ', the first '.MAX_INCOMPATIBLE.' are listed' : '' ),
    \@details );
}

# load_type for a tool that walks every type: a definition that cannot be read
# (unreadable_type) is pushed onto @$warnings and gives undef; any other error
# stays one.
sub _load_or_warn {
  my ( $self, $name, $warnings ) = @_;
  my $type = eval { $self->backend->load_type($name) };
  my $err  = $@;
  return $type unless $err;
  croak $err unless blessed $err && $err->isa('MCP::Data::Error') && $err->code eq 'unreadable_type';
  push @$warnings, { id => $name, reason => $err->message };
  return;
}

sub _tool_type_list {
  my ( $self ) = @_;
  my ( @types, @warnings );
  for my $name ( @{ $self->backend->type_names } ) {
    my $type = $self->_load_or_warn( $name, \@warnings ) // next;
    push @types, {
      name        => $name,
      description => $type->description,
      records     => $self->backend->count_records($name),
      $self->is_protected($name) ? ( protected => JSON->true ) : (),
    };
  }
  return {
    types    => \@types,
    warnings => \@warnings,
  };
}

sub _tool_type_get {
  my ( $self, $args ) = @_;
  my $type = $self->_known_type( $args->{name} );
  return {
    type => {
      %{ $type->to_definition },
      $self->is_protected( $type->name ) ? ( protected => JSON->true ) : (),
    },
  };
}

sub _tool_type_delete {
  my ( $self, $args ) = @_;
  $self->_refuse_protected( $args->{name}, 'deleted' );
  my $name = $self->_known_type( $args->{name} )->name;
  my $count = $self->backend->count_records($name);
  $self->_throw( type_not_empty => 'type "'.$name.'" still has '.$count.' record(s)' ) if $count;
  my ( @warnings, @referring, @details );
  for my $other ( sort grep { $_ ne $name } @{ $self->backend->type_names } ) {
    my $refs   = ( $self->_load_or_warn( $other, \@warnings ) // next )->ref_fields;
    my @fields = sort grep { $refs->{$_} eq $name } keys %$refs;
    next unless @fields;
    push @referring, $other;
    push @details, map { { field => $other.'.'.$_, reason => 'ref_type is "'.$name.'"' } } @fields;
  }
  $self->_throw( type_referenced =>
    ( @referring > 1 ? 'types ' : 'type ' ).join( ', ', map { '"'.$_.'"' } @referring )
      .( @referring > 1 ? ' refer' : ' refers' ).' to type "'.$name.'"',
    \@details ) if @referring;
  $self->backend->delete_type($name);
  my $result = { deleted => $name };
  $result->{warnings} = \@warnings if @warnings;
  return $result;
}

#### Record tools

# Each runs: check the arguments, load the type, check the data or filter
# against the type, check the refs, and only then call the backend.

sub _record_result {
  my ( $self, $type, $id, $data ) = @_;
  return { record => { type => $type->name, id => $id, data => $data } };
}

# After a record is written: with search active, its index entry follows. A
# failure leaves the record stored and goes into the result as a warning.
sub _indexed_result {
  my ( $self, $type, $id, $data ) = @_;
  my $result  = $self->_record_result( $type, $id, $data );
  my $warning = $self->_search ? $self->_search->index_record( $type, $id, $data ) : undef;
  $result->{warnings} = [$warning] if $warning;
  return $result;
}

# Writing a record needs each ref target, type and record, to exist (design,
# "Verweise"): record_create checks every ref field, record_update only those
# its patch names, given in $only. A target file that exists but cannot be
# read still exists.
sub _check_refs {
  my ( $self, $type, $data, $only ) = @_;
  my $refs = $type->ref_fields;
  my @details;
  for my $field ( sort grep { defined $data->{$_} && ( !$only || exists $only->{$_} ) } keys %$refs ) {
    my ( $target, $id ) = ( $refs->{$field}, $data->{$field} );
    my $reason = !$self->backend->load_type($target) ? 'ref_type "'.$target.'" does not exist'
      : !$self->_record_exists( $target, $id ) ? 'no record "'.$id.'" of type "'.$target.'"'
      : undef;
    push @details, { field => $field, reason => $reason } if defined $reason;
  }
  $self->_throw( dangling_ref => join( '; ', map { $_->{field}.': '.$_->{reason} } @details ), \@details )
    if @details;
  return;
}

sub _record_exists {
  my ( $self, $type_name, $id ) = @_;
  my $exists = eval { defined $self->backend->get_record( $type_name, $id ) };
  return $exists if defined $exists;
  my $err = $@;
  return 1 if blessed $err && $err->isa('MCP::Data::Error') && $err->code eq 'unreadable_record';
  croak $err;
}

sub _tool_record_create {
  my ( $self, $args ) = @_;
  $self->_record_id( $args->{id} ) if defined $args->{id};
  my $type = $self->_known_type( $args->{type}, 'type' );
  my $data = $type->check_record( $args->{data} );
  $self->_check_refs( $type, $data );
  my $id = $self->backend->create_record( $type->name, $args->{id}, $data );
  return $self->_indexed_result( $type, $id, $data );
}

# Refs are not checked here: their targets may be gone (design, "Verweise").
sub _tool_record_get {
  my ( $self, $args ) = @_;
  my $id   = $self->_record_id( $args->{id} );
  my $type = $self->_known_type( $args->{type}, 'type' );
  my $raw  = $self->backend->get_record( $type->name, $id )
    // $self->_throw( unknown_record => 'no record "'.$id.'" of type "'.$type->name.'"' );
  my $data = eval { $type->check_record($raw) };
  if ( my $err = $@ ) {
    croak $err unless blessed $err && $err->isa('MCP::Data::Error');
    $self->_throw( unreadable_record =>
      'record "'.$id.'" does not fit type "'.$type->name.'"', $err->details );
  }
  return $self->_record_result( $type, $id, $data );
}

sub _tool_record_update {
  my ( $self, $args ) = @_;
  my $id   = $self->_record_id( $args->{id} );
  my $type = $self->_known_type( $args->{type}, 'type' );
  my $old  = $self->backend->get_record( $type->name, $id )
    // $self->_throw( unknown_record => 'no record "'.$id.'" of type "'.$type->name.'"' );
  my $data = $type->merge_record( $old, $args->{data} );
  $self->_check_refs( $type, $data, $args->{data} );
  $self->backend->update_record( $type->name, $id, $data );
  return $self->_indexed_result( $type, $id, $data );
}

sub _tool_record_delete {
  my ( $self, $args ) = @_;
  my $id   = $self->_record_id( $args->{id} );
  my $type = $self->_known_type( $args->{type}, 'type' );
  $self->backend->delete_record( $type->name, $id );
  my $result  = { deleted => { type => $type->name, id => $id } };
  my $warning = $self->_unindex( $type, $id );
  $result->{warnings} = [$warning] if $warning;
  return $result;
}

# After a record is deleted: with search active, its index entry goes too. The
# record is gone either way, so a failure is a warning, never an error. As in
# MCP::Data::Search->index_record, a domain error's message passes; any other
# (a file system message may carry a path) gets a fixed reason.
sub _unindex {
  my ( $self, $type, $id ) = @_;
  return unless $self->_search;
  return if eval { $self->_search->remove_record( $type, $id ); 1 };
  my $err = $@;
  return {
    id     => $id,
    reason => 'index not updated: '.( blessed $err && $err->isa('MCP::Data::Error')
      ? $err->message
      : 'the vector index could not be written' ),
  };
}

sub _tool_record_query {
  my ( $self, $args ) = @_;
  my $type   = $self->_known_type( $args->{type}, 'type' );
  my $filter = $self->filter_class->build( $type,
    { map { exists $args->{$_} ? ( $_ => $args->{$_} ) : () } qw( filter sort limit offset ) } );
  my $found = $self->backend->find_records( $type, $filter );
  return {
    records  => [ map { { type => $type->name, id => $_->{id}, data => $_->{data} } } @{ $found->{records} } ],
    total    => $found->{total},
    warnings => $found->{warnings},
  };
}

#### Search tool

# limit and filter are checked together, so one answer names every problem.
# Only filter goes to MCP::Data::Filter: its limit has the bounds of record_query.
sub _tool_record_search {
  my ( $self, $args ) = @_;
  my $type = $self->_known_type( $args->{type}, 'type' );
  my @details;
  my $limit = $self->_search_limit( $args->{limit}, \@details );
  my $filter;
  if ( defined $args->{filter} ) {
    $filter = eval { $self->filter_class->build( $type, { filter => $args->{filter} } ) };
    if ( my $err = $@ ) {
      croak $err unless blessed $err && $err->isa('MCP::Data::Error') && $err->code eq 'invalid_filter';
      push @details, @{ $err->details // [] };
    }
  }
  $self->_throw( invalid_filter => join( '; ', map { $_->{field}.': '.$_->{reason} } @details ), \@details )
    if @details;

  my $found = $self->_search->search( $type, $args->{text}, $limit, $filter );
  return {
    records => [
      map { { type => $type->name, id => $_->{id}, data => $_->{data}, score => $_->{score} } }
        @{ $found->{records} }
    ],
    warnings => $found->{warnings},
  };
}

# A whole number from 1 to SEARCH_LIMIT_MAX, as text or number; no capping.
sub _search_limit {
  my ( $self, $value, $details ) = @_;
  return SEARCH_LIMIT_DEFAULT unless defined $value;
  my $n = !ref $value && $value =~ /\A[0-9]+\z/ ? 0 + $value : undef;
  return $n if defined $n && "$n" =~ /\A[0-9]+\z/ && $n >= 1 && $n <= SEARCH_LIMIT_MAX;
  push @$details, {
    field  => 'limit',
    reason => 'must be a whole number from 1 to '.SEARCH_LIMIT_MAX.', got '.$self->_show($value),
  };
  return;
}

=head1 TOOLS

=head2 Arguments

The arguments of a tool are an object. An argument set to C<null> counts as not given.
An argument the tool does not have, a missing required one, and one of the wrong form
(text, object or list, as given below) are refused together, with code
C<invalid_argument> and one detail per argument. Text means a JSON string: C<5> is no
text, C<"5"> is. A record C<id> is the one exception: it also takes a whole JSON number
from C<0> up and uses its decimal text, so C<1984> is the id C<"1984"> and C<1> is
C<"1">, never C<"0001">. Any other number, such as C<-1> or C<1.5>, and C<true> or
C<false> are refused with C<must be text>.

The C<inputSchema> of each tool is an C<object> that names its parameters with a
description and nothing else, no types and no list of required ones. That is on
purpose: L<MCP::Server> answers input that fails the schema with a bare protocol error
(C<-32602 Invalid arguments>), whereas the checks here name the argument and come back
as a result the AI can act on. The description of a required parameter starts with
C<Required.>, so a client still sees which ones it must send. Only C<arguments> that are
no JSON object fail the schema itself and get that protocol error from L<MCP::Server>;
L</call_tool> answers them with C<invalid_argument>.

A type name given as an argument matches C<^[a-z][a-z0-9_]{0,63}$>, a record id
C<^[a-z0-9][a-z0-9_-]{0,63}$>; anything else is C<invalid_name>, with a detail that
names the argument, and never reaches the backend.

=head2 Results

A successful call returns a JSON object, sent both as C<structuredContent> and as the
same JSON in a text block. No C<outputSchema> is declared. A record always has the form

  { "type": "contact", "id": "0001", "data": { "name": "Ada Lovelace", ... } }

where C<data> holds the fields the record has, each normalized to its field type (see
L<MCP::Data::Type/How strictly values are checked>).

=head2 Annotations

Every tool sets all four hints, since the defaults of the MCP specification (destructive
and open world) fit none of them. Clients take them as hints only.

  tool            readOnly  destructive  idempotent  openWorld
  type_define     false     false        true        false
  type_list       true      false        true        false
  type_get        true      false        true        false
  type_delete     false     true         false       false
  record_create   false     false        false       false
  record_get      true      false        true        false
  record_update   false     false        true        false
  record_delete   false     true         false       false
  record_query    true      false        true        false
  record_search   true      false        true        true

C<record_search> is open world because it calls the embedding engine.

=head2 type_define

  { "name": "contact",
    "description": "People we deal with",
    "fields": {
      "name":    { "type": "string", "required": true },
      "born":    { "type": "date" },
      "company": { "type": "ref", "ref_type": "company" },
      "tags":    { "type": "list", "items": "string" } },
    "embed": [ "name", "tags" ] }

Arguments: C<name> (text, required), C<fields> (object, required), C<description>
(text), C<embed> (list of field names). The rules for fields and field types are in
L<MCP::Data::Type>; a wrong type name is C<invalid_name>, anything else wrong in the
definition is C<invalid_type> with one detail per problem. A C<ref_type> need not exist
yet, so two types can refer to each other. C<embed> is stored on any server, but only a
server with search active uses it (L</SIMILARITY SEARCH>).

Creates the type, or replaces the definition of an existing one. A replacement is
refused with C<type_incompatible> when a stored record would not fit the new
definition, a record file that cannot be read included: the message gives their number,
C<details> list up to 20 of them as C<< { id, reason } >>. Nothing is converted. A
backend warning whose C<id> is no valid record id, such as a file C<Ada.yaml> in
L<MCP::Data::Backend::YAML>, names no stored record and does not count. A ref field is
checked only for its form here, not for whether its target exists.

C<unreadable_type> when the stored definition of the type to replace cannot be read; it
is not replaced, so that file has to be fixed by hand. C<type_protected> for a type of
L</protected_types>, before its definition is checked. Not offered when L</schema> is
C<locked>.

Result: C<< { "type": <definition> } >>, the definition as stored.

=head2 type_list

No arguments. Result:

  { "types":    [ { "name": "contact", "description": null, "records": 1 }, ... ],
    "warnings": [ { "id": "company", "reason": "definition of type \"company\" ..." } ] }

One entry in C<types> per type, in the order of the backend's C<type_names> (sorted by
name, as L<MCP::Data::Role::Backend/type_names> asks); C<description> is C<null> for a
type without one,
C<records> is the number of records. A type of L</protected_types> has
C<"protected": true> as well; the key is absent for every other type. A type whose stored definition cannot be read
(C<unreadable_type> from the backend) is left out of C<types> and named in C<warnings>,
with the type name as C<id>. C<warnings> is always present, often empty.

=head2 type_get

Argument: C<name> (text, required). Result: C<< { "type": <definition> } >>, for a type
of L</protected_types> with C<"protected": true> added to the definition;
C<unknown_type> for a type that does not exist, C<unreadable_type> for one whose stored
definition cannot be read.

=head2 type_delete

Argument: C<name> (text, required). Deletes a type, but only one without records
(C<type_not_empty> otherwise) that no other type refers to with C<ref_type>
(C<type_referenced> otherwise, with a detail
C<< { "field": "other_type.field", "reason": "ref_type is \"<name>\"" } >> for each such
field of every referring type). A ref field of the type to itself does not count.

A type whose own stored definition cannot be read is C<unreadable_type> and is not
deleted. Another type whose definition cannot be read is skipped in the check for refs
and named in C<warnings> as C<< { "id": "other_type", "reason": ... } >>; its refs are not
seen.

C<type_protected> for a type of L</protected_types>, before anything else is checked.
Not offered when L</schema> is C<locked>.

Result: C<< { "deleted": "<name>" } >>, plus C<warnings> when another type was skipped.

=head2 record_create

  { "type": "contact", "data": { "name": "Ada Lovelace", "company": "analytical" } }

Arguments: C<type> (text, required), C<data> (object, required), C<id> (text or
number). Without C<id> the backend picks the next free number (C<0001>, C<0002>, ...;
see L<MCP::Data::Role::Backend/create_record>); an C<id> that is taken is
C<record_exists>.

C<data> is checked as a whole against the type: unknown fields, missing required fields
and wrong values are C<invalid_data>, one detail per field. Every ref field that is set
must name an existing record of its C<ref_type>, see L</REFERENCES>.

Result: C<< { "record": {...} } >> with the stored, normalized data, plus C<warnings>
when the vector index could not be updated (L</SIMILARITY SEARCH>).

=head2 record_get

Arguments: C<type> (text, required), C<id> (text or number, required). Result:
C<< { "record": {...} } >>.

C<unknown_record> when there is no such record. A record file that cannot be read is
C<unreadable_record>. So is a record that no longer fits its type (a file edited by
hand, a type changed outside the server); its C<details> are those of the check, one per
field. Refs are not checked: their targets may be gone.

=head2 record_update

  { "type": "contact", "id": "0001", "data": { "born": "1815-12-10", "tags": null } }

Arguments: C<type> (text, required), C<id> (text or number, required), C<data>
(object, required), a partial change: a named field gets the new value, a field set to
C<null> is removed, fields not named stay. The merged record is checked as a whole, so
removing a required field or naming an unknown one is C<invalid_data>, and so is a
stored record that no longer fits its type, unless the change repairs it. Only the ref
fields the change names are checked for their target (L</REFERENCES>).

C<unknown_record> when there is no such record, C<unreadable_record> when its file cannot
be read.

Result: C<< { "record": {...} } >> with the whole record after the change, plus
C<warnings> as for L</record_create>.

=head2 record_delete

Arguments: C<type> (text, required), C<id> (text or number, required).
C<unknown_record> when there is no such record.

Refs of other records that point to the deleted record are neither checked nor changed:
they stay and point to nothing.

Result: C<< { "deleted": { "type": "<type>", "id": "<id>" } } >>, plus C<warnings> when
the index entry could not be removed.

=head2 record_query

  { "type": "contact",
    "filter": { "tags": { "contains": "london" }, "born": { "lt": "1900-01-01" } },
    "sort": [ { "field": "name", "dir": "asc" } ],
    "limit": 20, "offset": 0 }

Arguments: C<type> (text, required), C<filter>, C<sort>, C<limit> (1 to 500, default
50), C<offset> (default 0). All conditions must match; the operators, the pseudo field
C<id>, sorting and paging are described in L<MCP::Data::Filter>. Anything wrong in
these four is C<invalid_filter>, one detail per problem.

Result:

  { "records":  [ {...}, ... ],
    "total":    1,
    "warnings": [ { "id": "0007", "reason": "..." } ] }

C<total> counts the matches before C<limit> and C<offset>. C<warnings> lists the records
that were skipped because the backend cannot read them or they do not fit the type, and,
with L<MCP::Data::Backend::YAML>, the C<.yaml> files whose name is no valid record id, as
C<< { "id": "Ada", "reason": "file name is not a valid record id" } >> (that C<id> is
the file name, no record id). It is always present, often empty.

=head2 record_search

  { "type": "contact", "text": "mathematician from London", "limit": 5,
    "filter": { "tags": { "contains": "math" } } }

Only offered when search is active, see L</SIMILARITY SEARCH>.

Arguments: C<type> (text, required), C<text> (text, required), C<limit> (a whole number
from 1 to 100, as number or text, default 10; a value outside is refused, not capped),
C<filter> (as in L</record_query>; there is no C<sort> or C<offset>). A wrong C<limit>
and a wrong C<filter> are reported together, both as C<invalid_filter>.

Result:

  { "records":  [ { "type": "contact", "id": "0001", "data": {...}, "score": 0.83 }, ... ],
    "warnings": [ { "id": "0002", "reason": "embedding failed: ..." } ] }

At most C<limit> records, the most similar first, by cosine similarity; a higher
C<score> is more similar. A record with none of the type's C<embed> fields has no index
entry and is never found. A record whose text could not be embedded keeps its old index
entry, if it has one, and is found only with it; it is named in C<warnings>, as are the
records the backend cannot read or that do not fit the type, and misnamed C<.yaml> files
(as in L</record_query>). A record whose vector has another length than the search
text's gets the warning C<embedding has N numbers, the index M> and no entry. When the
index cannot be brought up to date at all (the backend cannot write it), the search runs on
the index there is and C<warnings> has one more entry, C<< { "id": "<type>", "reason": "index
not updated: ..." } >> (the type's name, not a record id). C<warnings>
is always present, often empty.

C<not_searchable> when the type names no C<embed> fields, C<embedding_failed> when the
search text cannot be embedded.

=head1 REFERENCES

A field of type C<ref> holds the id of a record of its C<ref_type>. When a record is
written, its targets must exist, the type and the record:

=over 4

=item *

C<record_create> checks every ref field that is set.

=item *

C<record_update> checks only the ref fields its C<data> names with a value. A record
whose target was deleted can thus still be changed in its other fields.

=back

A target that is missing is C<dangling_ref>, with one detail C<< { field, reason } >> per
field; the reason says whether the type or the record is missing. A target record whose
file exists but cannot be read counts as existing.

Nothing else checks targets: C<record_get>, C<record_query>, C<record_search> and the
check of stored records by C<type_define> look only at the form of the id. C<record_delete>
leaves refs to the deleted record dangling. C<type_delete> refuses a type that another
type refers to, unless that other type's definition cannot be read (L</type_delete>).

=head1 SIMILARITY SEARCH

Search is active when L</embedder> is set; the L</backend> must then do
L<MCP::Data::Role::Backend::Vectors>, or C<new> refuses the pair. Then, and only then,
the server offers C<record_search> and keeps a vector index per type;
L<MCP::Data::Search> says what is embedded and how the index is kept current. Only
types with C<embed> fields are indexed and searchable. An index a type got under an
earlier C<embed> list stays stored when C<embed> is emptied, but it is no longer
updated or searched; only C<record_delete> still removes the entry of the record it
deletes.

After C<record_create> and C<record_update> the record's index entry is updated, after
C<record_delete> it is removed. The record is written (or deleted) first. If the index
cannot follow, because the embedding engine fails or the index cannot be written, the
tool still succeeds and its result carries

  "warnings": [ { "id": "0001", "reason": "embedding failed: ..." } ]

with a reason that starts with C<embedding failed:> or C<index not updated:>. Without a
failure, and whenever search is not active, these three results have no C<warnings>.
The next C<record_search> on the type catches the entry up.

=head1 ERRORS

A tool that fails returns a result with C<isError: true> and one text block: the code
and the message, then one line per detail, naming the field (or the record id) and the
reason. A message that only repeats the details is replaced by their number, so each
detail appears once:

  invalid_data: 1 problem
  - born: expected date, got "2023-02-30"

  type_referenced: type "contact" refers to type "company"
  - contact.company: ref_type is "company"

There is no C<structuredContent> in an error result. L</call_tool> returns the same as a
hash:

  { ok => 0, error => { code => 'invalid_data', message => '...',
                        details => [ { field => 'born', reason => '...' } ] } }

C<details> is a list, empty when there are none, of C<< { field, reason } >> or
C<< { id, reason } >> (the second for records, from C<type_incompatible>).

The codes, with the tools that return them:

=over 4

=item C<invalid_argument>

Every tool: an argument is unknown, missing or of the wrong form (L</Arguments>). From
L</call_tool> also when the arguments are no hash; through the protocol L<MCP::Server>
refuses those itself. C<new> throws it for a L</backend> that does not do
L<MCP::Data::Role::Backend>, for an L</embedder> on a backend without vectors, and for a
wrong L</schema> or L</protected_types>, then with one detail per problem of the two.

=item C<invalid_name>

A type name or record id does not match its pattern; the detail names the argument.

=item C<unknown_type>, C<unknown_record>

The named type or record does not exist.

=item C<invalid_type>

C<type_define>: the definition is wrong.

=item C<type_incompatible>

C<type_define>: stored records do not fit the new definition. C<new> throws it, as it
does C<unreadable_type>, for a type of L</protected_types> it cannot bring to its
definition.

=item C<type_not_empty>, C<type_referenced>

C<type_delete>: the type still has records, or another type refers to it.

=item C<type_protected>

C<type_define>, C<type_delete>: the type is one of L</protected_types>.

=item C<schema_locked>

C<type_define>, C<type_delete> through L</call_tool> when L</schema> is C<locked>. Through
the protocol the two tools are not listed, and L<MCP::Server> answers a call to them as
to any unknown tool.

=item C<invalid_data>

C<record_create>, C<record_update>: the record does not fit its type.

=item C<dangling_ref>

C<record_create>, C<record_update>: a ref target does not exist (L</REFERENCES>).

=item C<record_exists>

C<record_create>: the id is taken.

=item C<unreadable_type>

Every tool that names a type whose stored definition cannot be read: C<type_define>,
C<type_get>, C<type_delete>, the record tools, and C<record_create> and C<record_update>
for a ref field they set whose C<ref_type> it is. C<type_list>, and C<type_delete> for
every type other than the one to delete, skip such a type and name it in C<warnings>
instead.

=item C<unreadable_record>

C<record_get>, C<record_update>: the record file cannot be read or does not fit the type.

=item C<invalid_filter>

C<record_query>: C<filter>, C<sort>, C<limit> or C<offset> is wrong. C<record_search>:
C<filter> or C<limit> is wrong.

=item C<not_searchable>, C<embedding_failed>

C<record_search>: the type has no C<embed> fields, or the search text cannot be embedded.

=item C<unknown_tool>

Only from L</call_tool>, for a name that is no tool. Through the protocol
L<MCP::Server> answers an unknown tool itself, with a protocol error.

=item C<internal>

Anything that is not an L<MCP::Data::Error>, such as a full disk or a bug. The AI gets
only C<internal error, the server log has the details>; the full text goes to stderr as
C<mcp-data: tool NAME failed: ...>, since it may name file system paths.

=back

L<MCP::Data::Error/Codes> lists the codes by the modules that throw them.

=seealso

=over 4

=item * L<mcp-data> - the program that runs this server over stdio

=item * L<MCP::Data::Type> - field types and how strictly values are checked

=item * L<MCP::Data::Filter> - filter operators, sort, C<limit> and C<offset>

=item * L<MCP::Data::Backend::YAML> - the shipped backend and editing its files by hand

=item * L<MCP::Data::Role::Backend>, L<MCP::Data::Role::Backend::Vectors>,
L<MCP::Data::Test::Backend> - writing and testing a backend of your own

=item * L<MCP::Data::Search>, L<MCP::Data::Embedder> - similarity search

=item * L<MCP::Data::Error> - the error class

=item * L<MCP::Server> - the protocol layer underneath

=back

=cut

1;
