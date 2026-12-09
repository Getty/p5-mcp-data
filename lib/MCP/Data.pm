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

has backend => (
  is       => 'ro',
  required => 1,
);

has embedder => (
  is => 'ro',
);

has server => (
  is => 'lazy',
);

# The tool table: a list of specs, see tool_specs.
has _tools => (
  is => 'lazy',
);

# The MCP::Data::Search object, or undef: search is active only with an
# embedder and a backend that stores vectors.
has _search => (
  is => 'lazy',
);

sub error_class  { 'MCP::Data::Error' }
sub type_class   { 'MCP::Data::Type' }
sub filter_class { 'MCP::Data::Filter' }
sub search_class { 'MCP::Data::Search' }
sub server_class { 'MCP::Server' }

sub vectors_role { 'MCP::Data::Role::Backend::Vectors' }

# The maximum number of records type_define names when it refuses a definition.
use constant MAX_INCOMPATIBLE => 20;

# record_search: limit default and maximum.
use constant {
  SEARCH_LIMIT_DEFAULT => 10,
  SEARCH_LIMIT_MAX     => 100,
};

sub _build__search {
  my ( $self ) = @_;
  my $backend = $self->backend;
  return unless defined $self->embedder
    && blessed $backend && $backend->can('does') && $backend->does( $self->vectors_role );
  return $self->search_class->new( backend => $backend, embedder => $self->embedder );
}

#### Tool table

# Each spec: name, description, annotations, parameters (an ordered list of
# { name, kind, required, description }; kind is text, object or list) and
# method, the method that runs the tool with the checked arguments. Later
# cards add their specs here, and only here.
sub tool_specs {
  my ( $self ) = @_;
  return (
    $self->_type_tool_specs,
    $self->_record_tool_specs,
    $self->_search ? $self->_search_tool_specs : (),
  );
}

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
# model can correct (docs/research/mcp-spec.md §1.4, §2.1 gap 1).
sub _input_schema {
  my ( $self, $spec ) = @_;
  return {
    type       => 'object',
    properties => { map { $_->{name} => { description => $_->{description} } } @{ $spec->{parameters} } },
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
      ),
      annotations => $self->_annotations( idempotentHint => 1 ),
      method      => '_tool_type_define',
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
          description => 'Field names whose text is used for similarity search.',
        },
      ],
    },
    {
      name        => 'type_list',
      description => 'List the data types with their description and number of records.',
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
      description => 'Delete a data type. Only a type without records that no other type refers to with ref_type.',
      annotations => $self->_annotations( destructiveHint => 1 ),
      method      => '_tool_type_delete',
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
    kind        => 'text',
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
      description => 'Delete a record by type and id.',
      annotations => $self->_annotations( destructiveHint => 1 ),
      method      => '_tool_record_delete',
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
        'Returns records, total (matches before limit and offset) and warnings (files that could',
        'not be read or do not fit the type).',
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
        '(records that could not be read or embedded).',
      ),
      annotations => $self->_annotations( readOnlyHint => 1, idempotentHint => 1, openWorldHint => 1 ),
      method      => '_tool_record_search',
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
sub _tool_result {
  my ( $self, $tool, $res ) = @_;
  return $tool->structured_result( $res->{result} ) if $res->{ok};
  my $error = $res->{error};
  my $text  = $error->{code}.': '.$error->{message};
  for my $detail ( @{ $error->{details} } ) {
    my $where = defined $detail->{field} ? $detail->{field} : $detail->{id};
    $text .= "\n- ".( $where // '' ).': '.( $detail->{reason} // '' );
  }
  return $tool->text_result( $text, 1 );
}

#### Calling a tool

sub call_tool {
  my ( $self, $name, $args ) = @_;
  my $result;
  my $ok = eval {
    my $spec = $self->_tool_spec($name)
      // $self->_throw( unknown_tool => 'no tool '.$self->_show($name) );
    my $checked = $self->_check_arguments( $spec, $args );
    my $method  = $spec->{method};
    $result = $self->$method($checked);
    1;
  };
  return { ok => 1, result => $result } if $ok;
  return { ok => 0, error => $self->_error_hash( $name, $@ ) };
}

sub _error_hash {
  my ( $self, $name, $err ) = @_;
  if ( blessed $err && $err->isa( $self->error_class ) ) {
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
      : $kind eq 'object' ? ref $value eq 'HASH'
      : $kind eq 'list'   ? ref $value eq 'ARRAY'
      : croak __PACKAGE__.'->_check_arguments unknown parameter kind '.$kind;
    if ( !$fits ) {
      push @details, { field => $p->{name}, reason => 'must be '.( $kind eq 'object' ? 'an object' : $kind eq 'list' ? 'a list' : 'text' ) };
      next;
    }
    $checked{ $p->{name} } = $value;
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

sub _tool_type_define {
  my ( $self, $args ) = @_;
  my $type = $self->type_class->from_definition($args);
  $self->_check_existing_records($type) if $self->backend->load_type( $type->name );
  $self->backend->save_type($type);
  return { type => $type->to_definition };
}

# Every record of the existing type must fit the new definition. Only the form
# of a ref is checked, not whether its target exists (design, "Verweise").
sub _check_existing_records {
  my ( $self, $type ) = @_;
  my $warnings = $self->backend->find_records( $type, undef )->{warnings};
  return unless @$warnings;
  my @details = map { { id => $_->{id}, reason => $_->{reason} } }
    @$warnings[ 0 .. ( @$warnings > MAX_INCOMPATIBLE ? MAX_INCOMPATIBLE : scalar @$warnings ) - 1 ];
  $self->_throw( type_incompatible =>
    scalar(@$warnings).' existing record(s) of type "'.$type->name.'" do not fit the new definition'
      .( @$warnings > MAX_INCOMPATIBLE ? ', the first '.MAX_INCOMPATIBLE.' are listed' : '' ),
    \@details );
}

sub _tool_type_list {
  my ( $self ) = @_;
  my @types;
  for my $name ( @{ $self->backend->type_names } ) {
    my $type = $self->backend->load_type($name) // next;
    push @types, {
      name        => $name,
      description => $type->description,
      records     => $self->backend->count_records($name),
    };
  }
  return { types => \@types };
}

sub _tool_type_get {
  my ( $self, $args ) = @_;
  return { type => $self->_known_type( $args->{name} )->to_definition };
}

sub _tool_type_delete {
  my ( $self, $args ) = @_;
  my $name = $self->_known_type( $args->{name} )->name;
  my $count = $self->backend->count_records($name);
  $self->_throw( type_not_empty => 'type "'.$name.'" still has '.$count.' record(s)' ) if $count;
  for my $other ( grep { $_ ne $name } @{ $self->backend->type_names } ) {
    my $refs   = ( $self->backend->load_type($other) // next )->ref_fields;
    my @fields = sort grep { $refs->{$_} eq $name } keys %$refs;
    $self->_throw( type_referenced => 'type "'.$other.'" refers to type "'.$name.'"',
      [ map { { field => $other.'.'.$_, reason => 'ref_type is "'.$name.'"' } } @fields ] )
      if @fields;
  }
  $self->backend->delete_type($name);
  return { deleted => $name };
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
  return 1 if blessed $err && $err->isa( $self->error_class ) && $err->code eq 'unreadable_record';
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
    croak $err unless blessed $err && $err->isa( $self->error_class );
    $self->_throw( unreadable_record =>
      'record "'.$id.'" does not fit type "'.$type->name.'": '.$err->message, $err->details );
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
    reason => 'index not updated: '.( blessed $err && $err->isa( $self->error_class )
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
      croak $err unless blessed $err && $err->isa( $self->error_class ) && $err->code eq 'invalid_filter';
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

1;
