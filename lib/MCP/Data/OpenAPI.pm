package MCP::Data::OpenAPI;
# ABSTRACT: OpenAPI 3.1.0 document of the MCP::Data REST API, built from the live types

use strict;
use warnings;
use Carp qw( croak );
use JSON::MaybeXS qw( JSON );

our $VERSION = '0.001';

=synopsis

  use JSON::MaybeXS qw( JSON );
  use MCP::Data::OpenAPI;

  my $doc = MCP::Data::OpenAPI->document(
    data       => $data,                     # an MCP::Data
    auth       => { bearer => 1, basic => 1 },
    server_url => 'http://127.0.0.1:3000',
  );
  print JSON->new->canonical(1)->encode($doc);

=description

Builds the OpenAPI document of the REST API that serves an L<MCP::Data> over HTTP. The
document is made from the live state each time: the types come from the tools
C<type_list> and C<type_get>, the operations from L<MCP::Data/tool_specs>. A type that
changes changes the document; a tool the server does not offer has no operation.

Every type gets its own paths, so a viewer such as Swagger UI shows a form with the
type's fields:

  Method and path               Tool            Success
  ---------------------------   -------------   -------
  GET    /types                 type_list       200
  GET    /types/{name}          type_get        200
  PUT    /types/{name}          type_define     200
  DELETE /types/{name}          type_delete     200
  GET    /data/<type>           record_query    200    filter, sort, limit, offset in the query
  POST   /data/<type>/query     record_query    200
  POST   /data/<type>           record_create   201
  GET    /data/<type>/{id}      record_get      200
  PATCH  /data/<type>/{id}      record_update   200
  PUT    /data/<type>/{id}      record_create   201    the id comes from the path
  DELETE /data/<type>/{id}      record_delete   200
  POST   /data/<type>/search    record_search   200    only for a type with embed fields

A request body holds the tool's arguments without those the path carries:
C<POST /data/contact> takes C<< { "data": {...}, "id": "..." } >>, C<PATCH> and C<PUT> on a
record take C<< { "data": {...} } >>, C<PUT /types/{name}> takes C<fields>,
C<description> and C<embed>. A success response is the tool's result as it is; an error
response is C<< { "error": { "code", "message", "details" } } >>, the error of
L<MCP::Data/call_tool>.

=head2 Types as schemas

Each type is a schema under C<components/schemas> with its name, an object whose
C<required> lists the required fields and which allows no other fields:

  Field type   Schema
  ----------   ------------------------------------------------------------
  string       { "type": "string" }
  integer      { "type": "integer" }
  number       { "type": "number" }
  boolean      { "type": "boolean" }
  date         { "type": "string", "format": "date" }
  list         { "type": "array", "items": <schema of the item type> }
  ref          { "type": "string", "pattern": <record id>, "description": names the target type }

A field's own description comes first in the schema's C<description>. Besides it, each
type has C<< <type>.patch >>, the body of C<PATCH>: the same fields, each also C<null>
(which removes the field), none required; and C<< <type>.record >>, a record as results
carry it, C<< { "type", "id", "data" } >>.

A type whose definition cannot be read (a C<warnings> entry of C<type_list>) is left out.

=head2 Status codes

Every operation lists the codes of L<MCP::Data::Error> it can answer with, grouped by
HTTP status: C<400> for C<invalid_*>, C<dangling_ref> and C<not_searchable>, C<403> for C<type_protected>
and, with authentication, C<access_denied> on writing operations, C<404> for
C<unknown_type>, C<unknown_record> and C<not_found> (no such route, such as an id with a C</>), C<409> for C<record_exists>, C<type_not_empty>,
C<type_referenced> and C<type_incompatible>, C<502> for C<embedding_failed>, C<500> for
C<unreadable_type> and C<unreadable_record> (a stored file that cannot be read; the
message says which) and for C<internal> (a fixed text, the details go to the server
log). With any authentication configured every operation also lists C<401> with C<unauthorized>.

=head2 Limits

The record ids C<query> and C<search> are valid ids, and the server finds them by method:
C<GET>, C<PATCH>, C<PUT> and C<DELETE> on C</data/{type}/query> are the record C<query>.
The document cannot say so. OpenAPI matches a concrete path before a path template, and
C</data/{type}/query> and C</data/{type}/search> are concrete paths with C<POST> only, so a
validator or a generated client that follows the specification treats C<GET
/data/{type}/query> as an operation that does not exist. Use such ids over plain HTTP, or
choose other ids.

=cut

use constant OPENAPI_VERSION => '3.1.0';

# Field type => JSON Schema; list and ref are built from the field.
my %SCALAR_SCHEMA = (
  string  => { type => 'string' },
  integer => { type => 'integer' },
  number  => { type => 'number' },
  boolean => { type => 'boolean' },
  date    => { type => 'string', format => 'date' },
);

# auth key => [ scheme name in the document, Security Scheme Object ]
# (docs/research/rest-api.md §2.3).
my %AUTH_SCHEME = (
  bearer         => [ bearer  => { type => 'http',   scheme => 'bearer' } ],
  api_key_header => [ api_key => { type => 'apiKey', in     => 'header', name => 'X-API-Key' } ],
  basic          => [ basic   => { type => 'http',   scheme => 'basic' } ],
);

# The operations: tool, method, path ('{type}' stands for the type name), the
# success status, which arguments come from the path or the query, whether
# it writes, and the error codes by HTTP status (design, "REST-API").
my @TYPE_OPERATIONS = (
  {
    tool    => 'type_list',
    method  => 'get',
    path    => '/types',
    summary => 'List the types',
    status  => 200,
    result  => 'TypeList',
  },
  {
    tool     => 'type_get',
    method   => 'get',
    path     => '/types/{name}',
    summary  => 'Get a type definition',
    status   => 200,
    from_url => ['name'],
    result   => 'TypeResult',
    errors   => {
      400 => [qw( invalid_name )],
      404 => [qw( unknown_type )],
      500 => [qw( unreadable_type )],
    },
  },
  {
    tool     => 'type_define',
    method   => 'put',
    path     => '/types/{name}',
    summary  => 'Define or replace a type',
    status   => 200,
    from_url => ['name'],
    write    => 1,
    result   => 'TypeResult',
    errors   => {
      400 => [qw( invalid_argument invalid_name invalid_type )],
      403 => [qw( type_protected )],
      409 => [qw( type_incompatible )],
      500 => [qw( unreadable_type )],
    },
  },
  {
    tool     => 'type_delete',
    method   => 'delete',
    path     => '/types/{name}',
    summary  => 'Delete a type',
    status   => 200,
    from_url => ['name'],
    write    => 1,
    result   => 'TypeDeleted',
    errors   => {
      400 => [qw( invalid_name )],
      403 => [qw( type_protected )],
      404 => [qw( unknown_type )],
      409 => [qw( type_not_empty type_referenced )],
      500 => [qw( unreadable_type )],
    },
  },
);

my @RECORD_OPERATIONS = (
  {
    tool       => 'record_query',
    method     => 'get',
    path       => '/data/{type}',
    op         => 'list',
    summary    => 'Find records, conditions in the query',
    status     => 200,
    from_url   => ['type'],
    from_query => 1,
    result     => 'query',
    errors     => {
      400 => [qw( invalid_argument invalid_filter )],
      404 => [qw( unknown_type )],
      500 => [qw( unreadable_type )],
    },
  },
  {
    tool     => 'record_query',
    method   => 'post',
    path     => '/data/{type}/query',
    op       => 'query',
    summary  => 'Find records, conditions in the body',
    status   => 200,
    from_url => ['type'],
    result   => 'query',
    errors   => {
      400 => [qw( invalid_argument invalid_filter )],
      404 => [qw( unknown_type )],
      500 => [qw( unreadable_type )],
    },
  },
  {
    tool     => 'record_create',
    method   => 'post',
    path     => '/data/{type}',
    op       => 'create',
    summary  => 'Create a record',
    status   => 201,
    from_url => ['type'],
    write    => 1,
    result   => 'record',
    errors   => {
      400 => [qw( invalid_argument invalid_name invalid_data dangling_ref )],
      404 => [qw( unknown_type )],
      409 => [qw( record_exists )],
      500 => [qw( unreadable_type )],
    },
  },
  {
    tool     => 'record_get',
    method   => 'get',
    path     => '/data/{type}/{id}',
    op       => 'get',
    summary  => 'Get a record',
    status   => 200,
    from_url => [qw( type id )],
    result   => 'record',
    errors   => {
      400 => [qw( invalid_name )],
      404 => [qw( unknown_type unknown_record )],
      500 => [qw( unreadable_type unreadable_record )],
    },
  },
  {
    tool     => 'record_update',
    method   => 'patch',
    path     => '/data/{type}/{id}',
    op       => 'update',
    summary  => 'Change fields of a record',
    status   => 200,
    from_url => [qw( type id )],
    write    => 1,
    patch    => 1,
    result   => 'record',
    errors   => {
      400 => [qw( invalid_argument invalid_name invalid_data dangling_ref )],
      404 => [qw( unknown_type unknown_record )],
      500 => [qw( unreadable_type unreadable_record )],
    },
  },
  {
    tool     => 'record_create',
    method   => 'put',
    path     => '/data/{type}/{id}',
    op       => 'put',
    summary  => 'Create a record with this id',
    status   => 201,
    from_url => [qw( type id )],
    write    => 1,
    result   => 'record',
    errors   => {
      400 => [qw( invalid_argument invalid_name invalid_data dangling_ref )],
      404 => [qw( unknown_type )],
      409 => [qw( record_exists )],
      500 => [qw( unreadable_type )],
    },
  },
  {
    tool     => 'record_delete',
    method   => 'delete',
    path     => '/data/{type}/{id}',
    op       => 'delete',
    summary  => 'Delete a record',
    status   => 200,
    from_url => [qw( type id )],
    write    => 1,
    result   => 'RecordDeleted',
    errors   => {
      400 => [qw( invalid_name )],
      404 => [qw( unknown_type unknown_record )],
      500 => [qw( unreadable_type )],
    },
  },
  {
    tool     => 'record_search',
    method   => 'post',
    path     => '/data/{type}/search',
    op       => 'search',
    summary  => 'Find the most similar records',
    status   => 200,
    from_url => ['type'],
    embed    => 1,
    result   => 'search',
    errors   => {
      400 => [qw( invalid_argument invalid_filter not_searchable )],
      404 => [qw( unknown_type )],
      500 => [qw( unreadable_type )],
      502 => [qw( embedding_failed )],
    },
  },
);

sub document {
  my ( $self, %arg ) = @_;
  my $data = $arg{data};
  croak __PACKAGE__.'->document needs data, an MCP::Data' unless ref $data && $data->can('tool_specs');
  my $schemes = $self->_security_schemes( $arg{auth} );
  my %tool    = map { $_->{name} => $_ } $data->tool_specs;
  my $ctx     = {
    data => $data,
    tool => \%tool,
    auth => scalar %$schemes,
  };

  my $types = $self->_types($data);
  my %paths;
  for my $op (@TYPE_OPERATIONS) {
    next unless $tool{ $op->{tool} };
    $self->_add_operation( $ctx, \%paths, $op, undef );
  }
  my %schemas = %{ $self->_fixed_schemas($data) };
  for my $type (@$types) {
    my $name = $type->{name};
    %schemas = ( %schemas, %{ $self->_type_schemas( $data, $type ) } );
    for my $op (@RECORD_OPERATIONS) {
      next unless $tool{ $op->{tool} };
      next if $op->{embed} && !@{ $type->{embed} // [] };
      $self->_add_operation( $ctx, \%paths, $op, $type );
    }
  }

  return {
    openapi => OPENAPI_VERSION,
    info    => {
      title       => 'MCP::Data REST API',
      version     => $VERSION,
      description => 'The data of an MCP::Data server over HTTP. Generated from the current types.',
    },
    defined $arg{server_url} ? ( servers => [ { url => $arg{server_url} } ] ) : (),
    tags => [
      { name => 'Types', description => 'The type definitions.' },
      map { { name => $_->{name}, defined $_->{description} ? ( description => $_->{description} ) : () } } @$types,
    ],
    paths      => \%paths,
    components => {
      schemas => \%schemas,
      %$schemes ? ( securitySchemes => $schemes ) : (),
    },
    %$schemes ? ( security => [ map { { $_ => [] } } sort keys %$schemes ] ) : (),
  };
}

=head1 METHODS

=method document

  my $doc = MCP::Data::OpenAPI->document(
    data       => $data,
    auth       => { bearer => 1, api_key_header => 1, basic => 1 },
    server_url => 'https://data.example.com',
  );

Returns the OpenAPI 3.1.0 document as a hash, ready for a JSON encoder; booleans are
JSON booleans. Arguments:

=over 4

=item C<data>

Required. The L<MCP::Data> whose types and tools the document describes. The document
leaves out every operation whose tool L<MCP::Data/tool_specs> does not list: without
C<type_define> there is no C<PUT /types/{name}>, without C<type_delete> no
C<DELETE /types/{name}>, without C<record_search> no C<search> path.

=item C<auth>

Optional. Which ways to authenticate the API accepts, each a true value:

  bearer           Authorization: Bearer <key>     scheme "bearer", http bearer
  api_key_header   X-API-Key: <key>                scheme "api_key", apiKey in header
  basic            Authorization: Basic ...        scheme "basic", http basic

Only those become C<components/securitySchemes>, and the top-level C<security> lists each
as an alternative. Without any, the document has neither and no operation lists C<401>.

=item C<server_url>

Optional. The base URL of the API, the one entry of C<servers>.

=back

Croaks when C<data> is missing, when C<auth> is no hash or names an unknown key, and
when C<type_list> fails as a whole. A type C<type_list> warns about, or one C<type_get>
cannot return, is left out.

=cut

sub _security_schemes {
  my ( $self, $auth ) = @_;
  $auth //= {};
  croak __PACKAGE__.'->document auth must be a hash' unless ref $auth eq 'HASH';
  my @unknown = grep { !$AUTH_SCHEME{$_} } sort keys %$auth;
  croak __PACKAGE__.'->document unknown auth key(s): '.join( ', ', @unknown ) if @unknown;
  return { map { @{ $AUTH_SCHEME{$_} } } grep { $auth->{$_} } keys %$auth };
}

# The readable types with their definitions, in the order of type_list.
sub _types {
  my ( $self, $data ) = @_;
  my $list = $data->call_tool( type_list => {} );
  croak __PACKAGE__.'->document type_list failed: '.$list->{error}{code} unless $list->{ok};
  my @types;
  for my $entry ( @{ $list->{result}{types} } ) {
    my $got = $data->call_tool( type_get => { name => $entry->{name} } );
    push @types, $got->{result}{type} if $got->{ok};
  }
  return \@types;
}

#### Schemas

# A Perl regex constant of MCP::Data::Type (\A...\z) as an ECMA pattern (^...$).
sub _pattern {
  my ( $self, $re ) = @_;
  my $src = ''.$re;
  croak __PACKAGE__.'->_pattern needs an anchored regex, got '.$src
    unless $src =~ s/\A\(\?\^[a-z]*:\\A(.*)\\z\)\z/^$1\$/s;
  return $src;
}

sub _id_pattern   { my ( $self, $data ) = @_; $self->_pattern( $data->type_class->ID_RE ) }
sub _name_pattern { my ( $self, $data ) = @_; $self->_pattern( $data->type_class->NAME_RE ) }

sub _ref { { '$ref' => '#/components/schemas/'.$_[1] } }

sub _field_schema {
  my ( $self, $data, $field ) = @_;
  my $type = $field->{type};
  my $schema = $type eq 'list' ? { type => 'array', items => { %{ $SCALAR_SCHEMA{ $field->{items} } } } }
    : $type eq 'ref' ? { type => 'string', pattern => $self->_id_pattern($data) }
    : { %{ $SCALAR_SCHEMA{$type} // croak __PACKAGE__.' unknown field type '.$type } };
  my @text = (
    defined $field->{description} ? $field->{description} : (),
    $type eq 'ref' ? 'Id of a record of type "'.$field->{ref_type}.'".' : (),
  );
  $schema->{description} = join ' ', @text if @text;
  return $schema;
}

# <type>, <type>.patch and <type>.record.
sub _type_schemas {
  my ( $self, $data, $type ) = @_;
  my $name   = $type->{name};
  my $fields = $type->{fields};
  my %props  = map { $_ => $self->_field_schema( $data, $fields->{$_} ) } keys %$fields;
  my @required = sort grep { $fields->{$_}{required} } keys %$fields;
  return {
    $name => {
      type                 => 'object',
      defined $type->{description} ? ( description => $type->{description} ) : (),
      properties           => \%props,
      additionalProperties => JSON->false,
      @required ? ( required => \@required ) : (),
    },
    $name.'.patch' => {
      type        => 'object',
      description => 'A change to a record of type "'.$name.'": a named field gets the new value, '
        .'null removes it, fields not named stay.',
      properties => { map { $_ => { %{ $props{$_} }, type => [ $props{$_}{type}, 'null' ] } } keys %props },
      additionalProperties => JSON->false,
    },
    $name.'.record' => {
      type       => 'object',
      properties => {
        type => { const => $name },
        id   => { type => 'string', pattern => $self->_id_pattern($data) },
        data => $self->_ref($name),
      },
      required => [qw( type id data )],
    },
  };
}

sub _fixed_schemas {
  my ( $self, $data ) = @_;
  my $warnings = { type => 'array', items => $self->_ref('Warning') };
  return {
    Error => {
      type       => 'object',
      properties => {
        error => {
          type       => 'object',
          properties => {
            code    => { type => 'string', description => 'A code of MCP::Data::Error, such as invalid_data.' },
            message => { type => 'string' },
            details => {
              type  => 'array',
              items => {
                type       => 'object',
                properties => {
                  field  => { type => 'string' },
                  id     => { type => 'string' },
                  reason => { type => 'string' },
                },
                required => ['reason'],
              },
            },
          },
          required => [qw( code message details )],
        },
      },
      required => ['error'],
    },
    Warning => {
      type        => 'object',
      description => 'A part that failed without failing the request, such as a file that could not be read.',
      properties  => { id => { type => 'string' }, reason => { type => 'string' } },
      required    => [qw( id reason )],
    },
    FieldDefinition => {
      type       => 'object',
      properties => {
        type        => { type => 'string', enum => [ sort( keys %SCALAR_SCHEMA, 'list', 'ref' ) ] },
        required    => { type => 'boolean' },
        description => { type => 'string' },
        items       => { type => 'string', enum => [ sort keys %SCALAR_SCHEMA ], description => 'For list only.' },
        ref_type    => {
          type        => 'string',
          pattern     => $self->_name_pattern($data),
          description => 'For ref only: the type the field points to.',
        },
      },
      required             => ['type'],
      additionalProperties => JSON->false,
    },
    TypeDefinition => {
      type       => 'object',
      properties => {
        name        => { type => 'string', pattern => $self->_name_pattern($data) },
        description => { type => 'string' },
        fields      => { type => 'object', additionalProperties => $self->_ref('FieldDefinition') },
        embed       => { type => 'array', items => { type => 'string' } },
      },
      required => [qw( name fields )],
    },
    TypeResult => {
      type       => 'object',
      properties => { type => $self->_ref('TypeDefinition') },
      required   => ['type'],
    },
    TypeList => {
      type       => 'object',
      properties => {
        types => {
          type  => 'array',
          items => {
            type       => 'object',
            properties => {
              name        => { type => 'string' },
              description => { type => [qw( string null )] },
              records     => { type => 'integer' },
            },
            required => [qw( name description records )],
          },
        },
        warnings => $warnings,
      },
      required => [qw( types warnings )],
    },
    TypeDeleted => {
      type       => 'object',
      properties => { deleted => { type => 'string' }, warnings => $warnings },
      required   => ['deleted'],
    },
    RecordDeleted => {
      type       => 'object',
      properties => {
        deleted => {
          type       => 'object',
          properties => { type => { type => 'string' }, id => { type => 'string' } },
          required   => [qw( type id )],
        },
        warnings => $warnings,
      },
      required => ['deleted'],
    },
    Sort => {
      type       => 'object',
      properties => {
        field => { type => 'string' },
        dir   => { type => 'string', enum => [qw( asc desc )] },
      },
      required             => ['field'],
      additionalProperties => JSON->false,
    },
  };
}

#### Operations

# The schema of one tool parameter in a body or the query.
sub _param_schema {
  my ( $self, $ctx, $op, $type, $p ) = @_;
  my $name   = $p->{name};
  my $schema = $name eq 'data' ? $self->_ref( $type->{name}.( $op->{patch} ? '.patch' : '' ) )
    : $name eq 'fields' ? { type => 'object', additionalProperties => $self->_ref('FieldDefinition') }
    : $name eq 'filter' ? { type => 'object' }
    : $name eq 'sort'   ? { type => 'array', items => $self->_ref('Sort') }
    : $name eq 'limit' || $name eq 'offset' ? { type => 'integer' }
    : $p->{kind} eq 'id'   ? { type => 'string', pattern => $self->_id_pattern( $ctx->{data} ) }
    : $p->{kind} eq 'list' ? { type => 'array', items => { type => 'string' } }
    : $p->{kind} eq 'object' ? { type => 'object' }
    : { type => 'string' };
  return { %$schema, description => $p->{description} };
}

sub _url_parameter {
  my ( $self, $ctx, $name ) = @_;
  return {
    name     => $name,
    in       => 'path',
    required => JSON->true,
    schema   => {
      type    => 'string',
      pattern => $name eq 'id' ? $self->_id_pattern( $ctx->{data} ) : $self->_name_pattern( $ctx->{data} ),
    },
    description => $name eq 'id' ? 'Record id.' : 'Type name.',
  };
}

sub _query_parameters {
  my ( $self, $ctx, $op, $type, $params ) = @_;
  return [
    map {
      my $json = $_->{name} eq 'filter' || $_->{name} eq 'sort';
      {
        name        => $_->{name},
        in          => 'query',
        schema      => { type => $json ? 'string' : 'integer' },
        description => ( $json ? 'JSON text. ' : '' ).$_->{description},
      }
    } @$params
  ];
}

sub _request_body {
  my ( $self, $ctx, $op, $type, $params ) = @_;
  my @required = map { $_->{name} } grep { $_->{required} } @$params;
  return {
    required => @required ? JSON->true : JSON->false,
    content  => {
      'application/json' => {
        schema => {
          type       => 'object',
          properties => { map { $_->{name} => $self->_param_schema( $ctx, $op, $type, $_ ) } @$params },
          @required ? ( required => \@required ) : (),
        },
      },
    },
  };
}

sub _result_schema {
  my ( $self, $op, $type ) = @_;
  my $result   = $op->{result};
  my $warnings = { type => 'array', items => $self->_ref('Warning') };
  return $self->_ref($result) unless $type;
  my $record = $self->_ref( $type->{name}.'.record' );
  return $result eq 'record' ? {
      type       => 'object',
      properties => { record => $record, warnings => $warnings },
      required   => ['record'],
    }
    : $result eq 'query' ? {
      type       => 'object',
      properties => {
        records  => { type => 'array', items => $record },
        total    => { type => 'integer', description => 'Matches before limit and offset.' },
        warnings => $warnings,
      },
      required => [qw( records total warnings )],
    }
    : $result eq 'search' ? {
      type       => 'object',
      properties => {
        records => {
          type  => 'array',
          items => {
            allOf => [
              $record,
              {
                type       => 'object',
                properties => { score => { type => 'number', description => 'Higher is more similar.' } },
                required   => ['score'],
              },
            ],
          },
        },
        warnings => $warnings,
      },
      required => [qw( records warnings )],
    }
    : $self->_ref($result);
}

sub _error_response {
  my ( $self, $text ) = @_;
  return {
    description => $text,
    content     => { 'application/json' => { schema => $self->_ref('Error') } },
  };
}

sub _responses {
  my ( $self, $ctx, $op, $type ) = @_;
  my %errors = map { $_ => [ @{ $op->{errors}{$_} } ] } keys %{ $op->{errors} // {} };
  unshift @{ $errors{403} }, 'access_denied' if $ctx->{auth} && $op->{write};
  push @{ $errors{404} }, 'not_found' if $errors{404};
  push @{ $errors{500} }, 'internal';
  my %responses = (
    $op->{status} => {
      description => 'The result of '.$op->{tool}.'.',
      content     => { 'application/json' => { schema => $self->_result_schema( $op, $type ) } },
    },
    ( map { $_ => $self->_error_response( 'Error code '.join( ', ', @{ $errors{$_} } ).'.'
      .( $_ == 500 ? ' For internal the server log has the details.' : '' ) ) } keys %errors ),
  );
  $responses{401} = $self->_error_response('Error code unauthorized. No valid credentials; WWW-Authenticate names each accepted scheme.')
    if $ctx->{auth};
  return \%responses;
}

sub _add_operation {
  my ( $self, $ctx, $paths, $op, $type ) = @_;
  my $spec = $ctx->{tool}{ $op->{tool} };
  my %from_url = map { $_ => 1 } @{ $op->{from_url} // [] };
  my @params = grep { !$from_url{ $_->{name} } } @{ $spec->{parameters} };
  my $path   = $op->{path};
  $path =~ s/\{type\}/$type->{name}/ if $type;

  my $item = $paths->{$path} //= {};
  $item->{parameters} //= [ map { $self->_url_parameter( $ctx, $_ ) } grep { $_ ne 'type' } @{ $op->{from_url} } ]
    if grep { $_ ne 'type' } @{ $op->{from_url} // [] };

  $item->{ $op->{method} } = {
    operationId => $type ? $type->{name}.'.'.$op->{op} : $op->{tool},
    tags        => [ $type ? $type->{name} : 'Types' ],
    summary     => $op->{summary},
    description => $spec->{description},
    $op->{from_query} ? ( parameters => $self->_query_parameters( $ctx, $op, $type, \@params ) )
      : @params ? ( requestBody => $self->_request_body( $ctx, $op, $type, \@params ) )
      : (),
    responses => $self->_responses( $ctx, $op, $type ),
  };
  return;
}

1;
