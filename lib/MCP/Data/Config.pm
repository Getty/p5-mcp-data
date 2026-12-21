package MCP::Data::Config;
# ABSTRACT: The checked configuration file of mcp-data

use Moo;
use Encode qw( decode );
use JSON::MaybeXS qw( is_bool );
use Path::Tiny qw( path );
use Scalar::Util qw( blessed );
use YAML::PP;
use MCP::Data::Error;
use MCP::Data::Type;
use namespace::clean;

our $VERSION = '0.001';

my %TOP_KEY       = map { $_ => 1 } qw( dir schema types embedding api );
my %SCHEMA        = map { $_ => 1 } qw( open locked );
my %EMBEDDING_KEY = map { $_ => 1 } qw( engine model url );
my %API_KEY       = map { $_ => 1 } qw( listen keys users openapi swagger_ui );
my %ACCESS        = map { $_ => 1 } qw( read write );

use constant DEFAULT_LISTEN => 'http://127.0.0.1:3000';

=synopsis

  use MCP::Data::Config;

  my $config = MCP::Data::Config->load('/etc/mcp-data.yaml');
  print $config->dir, "\n";
  print $config->schema, "\n";                    # open or locked
  for my $key ( @{ $config->api->{keys} } ) {
    print $key->{name}, ' ', $key->{access}, "\n";  # the secret is in $key->{key}
  }

  # the same checks without a file
  my $config = MCP::Data::Config->new(
    dir    => '/srv/data',
    schema => 'locked',
    types  => { author => { fields => { name => { type => 'string', required => 1 } } } },
  );

=description

Reads and checks the configuration file of C<mcp-data>, a YAML mapping:

  dir: ./data                    # the data directory
  schema: open                   # open (default) or locked
  types:                         # given types, name -> type definition
    author:
      fields:
        name: { type: string, required: true }
  embedding:                     # like --embedding-engine, -model, -url
    engine: OpenAI
    model: text-embedding-3-small
  api:
    listen: http://127.0.0.1:3000
    keys:                        # API keys: key or key_env, access read or write
      - name: reporting
        key_env: MCP_DATA_KEY_REPORTING
        access: read
    users:                       # HTTP Basic: password or password_env
      - name: frank
        password_env: MCP_DATA_PW_FRANK
        access: write
    openapi: true                # default true
    swagger_ui: false            # default false

Every top-level key is optional. C<schema>, C<types> and C<api> set to C<null> count as
not given; C<dir> and C<embedding> set to C<null> are refused. Inside the
sections, C<embedding> needs C<engine>, and each entry of C<keys> and C<users> needs
C<name>, C<access> and its secret.

The check is strict, so that a typo shows at start: an unknown key, a value of the wrong
kind, a type definition that L<MCP::Data::Type/from_definition> rejects, an C<embedding>
section without C<engine>, a key or password given both directly and through C<*_env> or
not at all, a C<*_env> variable that is not set or empty, an C<access> other than
C<read> or C<write>, a C<name> that is empty or holds a control character, a C<users>
name with a C<:> (it could not be sent through HTTP Basic), and a name used twice among
C<keys> and C<users> together all throw an L<MCP::Data::Error> with code
C<invalid_config>. Its C<details> hold one C<< { field => ..., reason => ... } >> per
problem, all problems of the configuration in one go; its C<message> is those problems
as C<field: reason>, joined by C<;>. C<field> is the path in the file, such as
C<api.keys[1].key_env>, C<api.keys[1]> for a problem of the whole entry,
C<types.author.fields.name> for a field definition or C<types.author.embed> for a key of
the type definition; a problem of the file itself has C<file>. No message ever holds a
key or a password, and a YAML syntax error never quotes the text of the line.

A secret given through C<key_env> or C<password_env> is read from the environment when
the object is built; L</api> holds it as C<key> or C<password>, like one given directly.

This class only reads and checks. What the values do is up to the program: C<mcp-data>
passes C<schema> and C<types> to L<MCP::Data/schema> and L<MCP::Data/protected_types>,
which create the types at start and protect them from the AI.

=cut

has dir => (
  is => 'ro',
);

=attr dir

The data directory, or undef when the configuration names none. L</load> makes a
relative C<dir> absolute against the directory of the configuration file; C<new> takes
it as it is.

=cut

has schema => (
  is => 'ro',
);

=attr schema

C<open> or C<locked>. Default C<open>.

=cut

has types => (
  is => 'ro',
);

=attr types

A hash of type name to type definition, empty when the configuration gives no types.
Each definition carries its C<name> and has passed
L<MCP::Data::Type/from_definition>. A definition may leave C<name> out; when it has one,
it must be the key.

=cut

has embedding => (
  is => 'ro',
);

=attr embedding

Undef, or a hash with C<engine> (required in the section) and the optional C<model> and
C<url>, the values of the options C<--embedding-engine>, C<--embedding-model> and
C<--embedding-url> of C<mcp-data>.

=cut

has api => (
  is => 'ro',
);

=attr api

A hash, also when the configuration has no C<api> section:

  {
    listen     => 'http://127.0.0.1:3000',   # default
    keys       => [ { name => 'reporting', key => '...', access => 'read' } ],
    users      => [ { name => 'frank', password => '...', access => 'write' } ],
    openapi    => 1,                         # default 1
    swagger_ui => 0,                         # default 0
  }

C<keys> and C<users> hold the secrets resolved, C<*_env> replaced by the value of the
variable. C<openapi> and C<swagger_ui> are C<1> or C<0>; C<swagger_ui> C<1> needs C<openapi> C<1>,
else the file is invalid.

=cut

sub error_class { 'MCP::Data::Error' }

=method error_class

Returns the class of the errors this class throws, C<MCP::Data::Error>. A subclass
overrides it.

=cut

sub type_class { 'MCP::Data::Type' }

=method type_class

Returns the class that checks the definitions in L</types>, C<MCP::Data::Type>. A
subclass overrides it.

=cut

sub BUILDARGS {
  my ( $class, @args ) = @_;
  my $raw = @args == 1 && ref $args[0] eq 'HASH' ? $args[0] : {@args};
  my @details;
  my %arg;

  for my $key ( sort keys %$raw ) {
    push @details, { field => $key, reason => 'unknown key' } unless $TOP_KEY{$key};
  }

  if ( exists $raw->{dir} ) {
    if ( $class->_is_text( $raw->{dir} ) ) { $arg{dir} = $raw->{dir} }
    else { push @details, { field => 'dir', reason => 'must be a non-empty text' } }
  }

  $arg{schema} = $raw->{schema} // 'open';
  push @details, { field => 'schema', reason => 'must be open or locked' }
    unless $class->_is_text( $arg{schema} ) && $SCHEMA{ $arg{schema} };

  $arg{types}     = $class->_check_types( $raw->{types}, \@details );
  $arg{embedding} = $class->_check_embedding( $raw->{embedding}, \@details )
    if exists $raw->{embedding};
  $arg{api} = $class->_check_api( $raw->{api}, \@details );

  $class->_throw( \@details ) if @details;
  return \%arg;
}

=method new

  my $config = MCP::Data::Config->new( dir => '/srv/data', api => { keys => [ ... ] } );

Takes the keys of the file as a hash or a hash reference, checks them as described in
L</DESCRIPTION> and returns the configuration. Throws C<invalid_config>.

=cut

sub load {
  my ( $self, $file ) = @_;
  $self->_throw( [ { field => 'file', reason => 'must be the name of a file' } ] )
    unless $self->_is_text($file);
  my $path = path($file);
  my $raw  = eval { $path->slurp_raw };
  unless ( defined $raw ) {
    my $err = $@;
    my $why = blessed $err && $err->isa('Path::Tiny::Error') ? $err->{err} : 'cannot be read';
    $why =~ s/\s+\z//;
    $self->_throw( [ { field => 'file', reason => 'cannot read '.$file.': '.$why } ] );
  }
  my $text = eval { decode( 'UTF-8', $raw, Encode::FB_CROAK ) };
  $self->_throw( [ { field => 'file', reason => $file.' is not valid UTF-8' } ] )
    unless defined $text;

  # YAML::PP warns with the whole line of a directive it does not know, and that
  # line may hold a secret: its warnings become problems of the file instead.
  my @warnings;
  my @docs = do {
    local $SIG{__WARN__} = sub { push @warnings, $_[0] };
    eval { $self->_yaml->load_string($text) };
  };
  my @details = (
    $@ ? { field => 'file', reason => $self->_yaml_reason($@) } : (),
    map { { field => 'file', reason => $self->_yaml_warning_reason($_) } } @warnings,
  );
  $self->_throw( \@details ) if @details;
  $self->_throw( [ { field => 'file', reason => 'must hold one YAML mapping' } ] )
    unless @docs == 1 && ref $docs[0] eq 'HASH';

  my %data = %{ $docs[0] };
  $data{dir} = path( $data{dir} )->absolute( $path->absolute->parent )->stringify
    if $self->_is_text( $data{dir} ) && path( $data{dir} )->is_relative;
  return $self->new(%data);
}

=method load

  my $config = MCP::Data::Config->load('/etc/mcp-data.yaml');

Reads the YAML file, makes a relative C<dir> absolute against the directory of the file,
and returns L</new> of its mapping. Throws C<invalid_config> with field C<file> when no
file name is given, the file cannot be read, is not valid UTF-8, is no valid YAML (a
directive the YAML parser only warns about, such as C<%FOO>, counts as invalid) or holds
anything but one mapping, and the errors of L</new> otherwise.

=cut

sub _yaml {
  return YAML::PP->new(
    schema  => ['Core'],
    boolean => 'JSON::PP',
  );
}

# A YAML::PP error may quote the line it failed on, and that line may hold a
# secret: only the position and the parser's own words get out.
sub _yaml_reason {
  my ( $self, $err ) = @_;
  my ($line)    = $err =~ /^Line\s*:\s*(\d+)/m;
  my ($column)  = $err =~ /^Column\s*:\s*(\d+)/m;
  my ($message) = $err =~ /^Message\s*:\s*(.+?)\s*$/m;
  my ($expected) = $err =~ /^Expected\s*:\s*([A-Z_ ]+?)\s*$/m;
  my ($got)      = $err =~ /^Got\s*:\s*([A-Z_]+)\s*$/m;
  $message //= 'expected one of '.$expected.', got '.$got if defined $expected && defined $got;
  return 'not valid YAML at line '.$line.', column '.$column.': '.$message
    if defined $line && defined $column && defined $message;
  return 'not valid YAML: duplicate key "'.$1.'"' if $err =~ /\ADuplicate key '([^']*)'/;
  return 'not valid YAML';
}

# Only the kind of the warning, never the directive it quotes.
sub _yaml_warning_reason {
  my ( $self, $warning ) = @_;
  return $warning =~ /\AFound reserved directive/ ? 'not valid YAML: unknown directive (a line starting with %)'
    : $warning =~ /\AUnsupported YAML version/ ? 'not valid YAML: unsupported YAML version in %YAML'
    : 'not valid YAML: the YAML parser warned';
}

sub _check_types {
  my ( $self, $types, $details ) = @_;
  return {} unless defined $types;
  unless ( ref $types eq 'HASH' ) {
    push @$details, { field => 'types', reason => 'must be a mapping of type name to definition' };
    return {};
  }
  my %checked;
  for my $name ( sort keys %$types ) {
    my $def  = $types->{$name};
    my $path = 'types.'.$name;
    unless ( ref $def eq 'HASH' ) {
      push @$details, { field => $path, reason => 'must be a type definition' };
      next;
    }
    if ( exists $def->{name} && !( defined $def->{name} && !ref $def->{name} && $def->{name} eq $name ) ) {
      push @$details, { field => $path.'.name', reason => 'must be the type name "'.$name.'" or left out' };
      next;
    }
    my %full = ( %$def, name => $name );
    my $err  = $self->_type_error( \%full );
    unless ($err) {
      $checked{$name} = \%full;
      next;
    }
    if ( $err->code eq 'invalid_name' ) {
      push @$details, { field => $path, reason => 'type name must match ^[a-z][a-z0-9_]{0,63}$' };
      next;
    }
    # The type class names a field problem by the field name alone and a problem of the
    # definition by its key, so a field called embed would look like the key embed. A
    # check of the fields alone tells which problems are the fields'.
    my %of_field;
    if ( ref $def->{fields} eq 'HASH' && %{ $def->{fields} } ) {
      my $fields_err = $self->_type_error( { name => $name, fields => $def->{fields} } );
      $of_field{ $_->{field}."\0".$_->{reason} }++ for $fields_err ? @{ $fields_err->details || [] } : ();
    }
    for my $problem ( @{ $err->details || [] } ) {
      my $key      = $problem->{field}."\0".$problem->{reason};
      my $of_field = $of_field{$key} && $of_field{$key}--;
      push @$details, { field => $path.( $of_field ? '.fields.' : '.' ).$problem->{field}, reason => $problem->{reason} };
    }
  }
  return \%checked;
}

# The MCP::Data::Error of a definition the type class rejects, or undef.
sub _type_error {
  my ( $self, $def ) = @_;
  return if eval { $self->type_class->from_definition($def); 1 };
  my $err = $@;
  die $err unless blessed $err && $err->isa('MCP::Data::Error');
  return $err;
}

sub _check_embedding {
  my ( $self, $embedding, $details ) = @_;
  unless ( ref $embedding eq 'HASH' ) {
    push @$details, { field => 'embedding', reason => 'must be a mapping' };
    return;
  }
  my %checked;
  for my $key ( sort keys %$embedding ) {
    unless ( $EMBEDDING_KEY{$key} ) {
      push @$details, { field => 'embedding.'.$key, reason => 'unknown key' };
      next;
    }
    if ( $self->_is_text( $embedding->{$key} ) ) { $checked{$key} = $embedding->{$key} }
    else { push @$details, { field => 'embedding.'.$key, reason => 'must be a non-empty text' } }
  }
  push @$details, { field => 'embedding.engine', reason => 'is required in the embedding section' }
    unless exists $embedding->{engine};
  return \%checked;
}

sub _check_api {
  my ( $self, $api, $details ) = @_;
  my %checked = (
    listen     => DEFAULT_LISTEN,
    keys       => [],
    users      => [],
    openapi    => 1,
    swagger_ui => 0,
  );
  return \%checked unless defined $api;
  unless ( ref $api eq 'HASH' ) {
    push @$details, { field => 'api', reason => 'must be a mapping' };
    return \%checked;
  }
  for my $key ( sort keys %$api ) {
    push @$details, { field => 'api.'.$key, reason => 'unknown key' } unless $API_KEY{$key};
  }
  if ( exists $api->{listen} ) {
    if ( $self->_is_text( $api->{listen} ) ) { $checked{listen} = $api->{listen} }
    else { push @$details, { field => 'api.listen', reason => 'must be a non-empty text' } }
  }
  for my $key (qw( openapi swagger_ui )) {
    next unless exists $api->{$key};
    my $bool = $self->_bool( $api->{$key} );
    if ( defined $bool ) { $checked{$key} = $bool }
    else { push @$details, { field => 'api.'.$key, reason => 'must be true or false' } }
  }
  push @$details, { field => 'api.swagger_ui', reason => 'needs api.openapi, which serves the document it shows' }
    if $checked{swagger_ui} && !$checked{openapi};
  my %seen;
  $checked{keys}  = $self->_check_credentials( $api->{keys},  'keys',  'key',      \%seen, $details );
  $checked{users} = $self->_check_credentials( $api->{users}, 'users', 'password', \%seen, $details );
  return \%checked;
}

# Every reason here names keys and variables, never the value of a secret.
sub _check_credentials {
  my ( $self, $list, $section, $secret, $seen, $details ) = @_;
  return [] unless defined $list;
  my $base = 'api.'.$section;
  unless ( ref $list eq 'ARRAY' ) {
    push @$details, { field => $base, reason => 'must be a list' };
    return [];
  }
  my $env_key = $secret.'_env';
  my %allowed = map { $_ => 1 } ( 'name', 'access', $secret, $env_key );
  my @checked;
  for my $i ( 0 .. $#$list ) {
    my $entry = $list->[$i];
    my $path  = $base.'['.$i.']';
    unless ( ref $entry eq 'HASH' ) {
      push @$details, { field => $path, reason => 'must be a mapping' };
      next;
    }
    my $count = @$details;
    for my $key ( sort keys %$entry ) {
      push @$details, { field => $path.'.'.$key, reason => 'unknown key' } unless $allowed{$key};
    }

    my $name = $entry->{name};
    if ( !$self->_is_text($name) || $name =~ /[[:cntrl:]]/ ) {
      push @$details, { field => $path.'.name', reason => 'must be a non-empty text without control characters' };
    }
    elsif ( $section eq 'users' && $name =~ /:/ ) {
      push @$details, { field => $path.'.name', reason => 'must not contain ":" (HTTP Basic)' };
    }
    elsif ( $seen->{$name}++ ) {
      push @$details, { field => $path.'.name', reason => 'name "'.$name.'" is used more than once in api.keys and api.users' };
    }

    push @$details, { field => $path.'.access', reason => 'must be read or write' }
      unless $self->_is_text( $entry->{access} ) && $ACCESS{ $entry->{access} };

    my $value;
    if ( exists $entry->{$secret} && exists $entry->{$env_key} ) {
      push @$details, { field => $path, reason => 'has both '.$secret.' and '.$env_key.'; give one' };
    }
    elsif ( exists $entry->{$secret} ) {
      if ( $self->_is_text( $entry->{$secret} ) ) { $value = $entry->{$secret} }
      else { push @$details, { field => $path.'.'.$secret, reason => 'must be a non-empty text' } }
    }
    elsif ( exists $entry->{$env_key} ) {
      my $var = $entry->{$env_key};
      if ( !$self->_is_text($var) || $var !~ /\A[A-Za-z_][A-Za-z0-9_]*\z/ ) {
        push @$details, { field => $path.'.'.$env_key, reason => 'must be the name of an environment variable' };
      }
      elsif ( !defined $ENV{$var} ) {
        push @$details, { field => $path.'.'.$env_key, reason => 'environment variable '.$var.' is not set' };
      }
      elsif ( !length $ENV{$var} ) {
        push @$details, { field => $path.'.'.$env_key, reason => 'environment variable '.$var.' is empty' };
      }
      else { $value = $ENV{$var} }
    }
    else {
      push @$details, { field => $path, reason => 'needs '.$secret.' or '.$env_key };
    }

    next if @$details > $count;
    push @checked, { name => $name, access => $entry->{access}, $secret => $value };
  }
  return \@checked;
}

sub _is_text {
  my ( $self, $value ) = @_;
  return defined $value && !ref $value && length $value ? 1 : 0;
}

sub _bool {
  my ( $self, $value ) = @_;
  return is_bool($value) ? ( $value ? 1 : 0 )
    : defined $value && !ref $value && $value =~ /\A[01]\z/ ? 0 + $value
    : undef;
}

sub _throw {
  my ( $self, $details ) = @_;
  $self->error_class->throw(
    code    => 'invalid_config',
    message => join( '; ', map { $_->{field}.': '.$_->{reason} } @$details ),
    details => $details,
  );
}

=seealso

L<mcp-data> (option C<--config>), L<MCP::Data/schema>, L<MCP::Data/protected_types>,
L<MCP::Data::Type>, L<MCP::Data::Error>

=cut

1;
