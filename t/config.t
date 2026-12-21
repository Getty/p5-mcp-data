use strict;
use warnings;
use Test::More;
use JSON::MaybeXS qw( JSON );
use Path::Tiny qw( tempdir );
use Scalar::Util qw( blessed );

use MCP::Data::Config;

# The configuration file (plan docs/superpowers/plans/2026-12-10-config-and-rest-api.md,
# Aufgabe 1; design docs/superpowers/specs/2026-12-10-config-and-rest-api-design.md,
# "Konfiguration"). load($file) and new(%hash) check the same way; every problem is an
# MCP::Data::Error invalid_config with { field, reason } details, and no secret, from the
# file or from the environment, ever shows up in an error.

my $json = JSON::MaybeXS->new( canonical => 1, convert_blessed => 1, allow_nonref => 1 );

# Secrets used below; none may appear in any error text or detail.
my $SECRET_FILE = 'file-secret-7Qx9zK2m';
my $SECRET_ENV  = 'env-secret-Vb4nT8wP';
my $SECRET_PW   = 'env-password-Hs3jL6cR';

my $ENV_KEY   = 'MCP_DATA_TEST_K38_KEY';
my $ENV_PW    = 'MCP_DATA_TEST_K38_PW';
my $ENV_UNSET = 'MCP_DATA_TEST_K38_UNSET';
$ENV{$ENV_KEY} = $SECRET_ENV;
$ENV{$ENV_PW}  = $SECRET_PW;
delete $ENV{$ENV_UNSET};

sub error_of {
  my ( $code ) = @_;
  my $err;
  eval { $code->(); 1 } or $err = $@;
  return $err;
}

# Asserts an invalid_config error with a detail whose field matches $field; returns
# the matching detail (or undef).
sub config_error_ok {
  my ( $err, $field, $label ) = @_;
  local $Test::Builder::Level = $Test::Builder::Level + 1;
  my $is_error = blessed($err) && $err->isa('MCP::Data::Error');
  ok( $is_error, $label.': throws MCP::Data::Error' ) or diag( 'got: '.( $err // 'no error' ) );
  return unless $is_error;
  is( $err->code, 'invalid_config', $label.': code invalid_config' );
  my $details = ref $err->details eq 'ARRAY' ? $err->details : [];
  my @well_formed = grep { ref $_ eq 'HASH' && defined $_->{field} && defined $_->{reason} } @$details;
  ok( @$details && @well_formed == @$details, $label.': details are { field, reason }' )
    or diag explain $err->details;
  my ($hit) = grep { $_->{field} =~ $field } @well_formed;
  ok( $hit, $label.': a detail names field '.$field ) or diag explain $err->details;
  return $hit;
}

# No secret in the message, the string form or any detail.
sub no_secret_ok {
  my ( $err, $label ) = @_;
  local $Test::Builder::Level = $Test::Builder::Level + 1;
  my $text = defined $err ? "$err" : '';
  $text .= "\n".$err->message                    if blessed $err && $err->can('message');
  $text .= "\n".$json->encode( $err->details )   if blessed $err && $err->can('details');
  for my $secret ( $SECRET_FILE, $SECRET_ENV, $SECRET_PW ) {
    unlike( $text, qr/\Q$secret\E/, $label.': no secret in the error' );
  }
}

sub book_type {
  return {
    description => 'Ein Buch',
    fields      => {
      title  => { type => 'string', required => JSON->true },
      year   => { type => 'integer' },
      author => { type => 'ref', ref_type => 'author' },
    },
  };
}

# Temporary directories live until the end of the test.
my @TEMP;

sub write_config {
  my ( $text ) = @_;
  push @TEMP, tempdir;
  my $file = $TEMP[-1]->child('mcp-data.yaml');
  $file->spew_utf8($text);
  return $file;
}

#### accepted

subtest 'load: the example of the design' => sub {
  my $file = write_config(<<"YAML");
dir: /srv/mcp-data
schema: locked
types:
  book:
    description: Ein Buch
    fields:
      title:  { type: string, required: true }
      year:   { type: integer }
      author: { type: ref, ref_type: author }
  author:
    fields:
      name: { type: string, required: true }
embedding:
  engine: OpenAI
  model: text-embedding-3-small
  url: http://localhost:11434
api:
  listen: http://127.0.0.1:3000
  keys:
    - name: reporting
      key_env: $ENV_KEY
      access: read
    - name: admin
      key: "$SECRET_FILE"
      access: write
  users:
    - name: frank
      password_env: $ENV_PW
      access: write
  openapi: true
  swagger_ui: false
YAML

  my $config = eval { MCP::Data::Config->load("$file") };
  ok( blessed $config, 'load returns an object' ) or return diag $@;
  isa_ok( $config, 'MCP::Data::Config' );
  is( $config->dir,    '/srv/mcp-data', 'dir' );
  is( $config->schema, 'locked',        'schema' );

  is( ref $config->types, 'HASH', 'types is a hash' );
  is_deeply( [ sort keys %{ $config->types } ], [qw( author book )], 'types: book and author' );
  is( $config->types->{book}{description}, 'Ein Buch', 'types.book.description' );
  is( $config->types->{book}{fields}{author}{ref_type}, 'author', 'types.book.fields.author.ref_type' );
  ok( $config->types->{author}{fields}{name}{required}, 'types.author.fields.name.required' );

  is_deeply(
    $config->embedding,
    { engine => 'OpenAI', model => 'text-embedding-3-small', url => 'http://localhost:11434' },
    'embedding',
  );

  my $api = $config->api;
  is( ref $api, 'HASH', 'api is a hash' );
  is( $api->{listen}, 'http://127.0.0.1:3000', 'api.listen' );
  my %key = map { $_->{name} => $_ } @{ $api->{keys} // [] };
  is( $key{reporting}{key},    $SECRET_ENV,  'api.keys[0]: key resolved from key_env' );
  is( $key{reporting}{access}, 'read',       'api.keys[0].access' );
  is( $key{admin}{key},        $SECRET_FILE, 'api.keys[1]: key taken from the file' );
  is( $key{admin}{access},     'write',      'api.keys[1].access' );
  my ($user) = @{ $api->{users} // [] };
  is( $user->{name},     'frank',    'api.users[0].name' );
  is( $user->{password}, $SECRET_PW, 'api.users[0]: password resolved from password_env' );
  ok( $api->{openapi},     'api.openapi' );
  ok( !$api->{swagger_ui}, 'api.swagger_ui' );
};

subtest 'new: same check, schema defaults to open' => sub {
  my $config = eval { MCP::Data::Config->new( dir => '/tmp/x', types => { book => book_type() } ) };
  ok( blessed $config, 'new returns an object' ) or return diag $@;
  is( $config->dir,    '/tmp/x', 'dir' );
  is( $config->schema, 'open',   'schema defaults to open' );
  is( $config->types->{book}{fields}{title}{type}, 'string', 'types.book' );
};

subtest 'new: schema open accepted' => sub {
  my $config = eval { MCP::Data::Config->new( dir => '/tmp/x', schema => 'open' ) };
  ok( blessed $config, 'accepted' ) or return diag $@;
  is( $config->schema, 'open', 'schema open' );
};

#### rejected

subtest 'unknown top-level key' => sub {
  my $err = error_of( sub { MCP::Data::Config->new( dir => '/tmp/x', shema => 'open' ) } );
  config_error_ok( $err, qr/^shema$/, 'shema' );
};

subtest 'unknown nested key' => sub {
  my $err = error_of( sub {
    MCP::Data::Config->new( dir => '/tmp/x', embedding => { engine => 'OpenAI', modell => 'x' } );
  } );
  config_error_ok( $err, qr/^embedding\.modell$/, 'embedding.modell' );

  # A typo in a key entry: the entry's secret must not be echoed.
  $err = error_of( sub {
    MCP::Data::Config->new(
      dir => '/tmp/x',
      api => { keys => [ { name => 'admin', key => $SECRET_FILE, acess => 'write' } ] },
    );
  } );
  config_error_ok( $err, qr/^api\.keys\[0\]\.acess$/, 'api.keys[0].acess' );
  no_secret_ok( $err, 'api.keys[0].acess' );

  $err = error_of( sub { MCP::Data::Config->new( dir => '/tmp/x', api => { lisen => 'x' } ) } );
  config_error_ok( $err, qr/^api\.lisen$/, 'api.lisen' );
};

subtest 'schema neither open nor locked' => sub {
  my $err = error_of( sub { MCP::Data::Config->new( dir => '/tmp/x', schema => 'closed' ) } );
  config_error_ok( $err, qr/^schema$/, 'schema closed' );
};

subtest 'key and key_env together' => sub {
  my $err = error_of( sub {
    MCP::Data::Config->new(
      dir => '/tmp/x',
      api => { keys => [ { name => 'admin', key => $SECRET_FILE, key_env => $ENV_KEY, access => 'write' } ] },
    );
  } );
  config_error_ok( $err, qr/^api\.keys\[0\]/, 'key and key_env' );
  no_secret_ok( $err, 'key and key_env' );
};

subtest 'key_env names an unset variable' => sub {
  my $err = error_of( sub {
    MCP::Data::Config->new(
      dir => '/tmp/x',
      api => {
        keys => [
          { name => 'reporting', key_env => $ENV_KEY,   access => 'read' },
          { name => 'other',     key_env => $ENV_UNSET, access => 'read' },
        ],
      },
    );
  } );
  config_error_ok( $err, qr/^api\.keys\[1\]\.key_env$/, 'unset key_env' );
  like( "$err", qr/\Q$ENV_UNSET\E/, 'the message names the variable' );
  no_secret_ok( $err, 'unset key_env' );
};

subtest 'password_env names an unset variable' => sub {
  my $err = error_of( sub {
    MCP::Data::Config->new(
      dir => '/tmp/x',
      api => { users => [ { name => 'frank', password_env => $ENV_UNSET, access => 'write' } ] },
    );
  } );
  config_error_ok( $err, qr/^api\.users\[0\]\.password_env$/, 'unset password_env' );
  like( "$err", qr/\Q$ENV_UNSET\E/, 'the message names the variable' );
};

subtest 'access neither read nor write' => sub {
  my $err = error_of( sub {
    MCP::Data::Config->new(
      dir => '/tmp/x',
      api => { keys => [ { name => 'admin', key => $SECRET_FILE, access => 'admin' } ] },
    );
  } );
  config_error_ok( $err, qr/^api\.keys\[0\]\.access$/, 'access admin' );
  no_secret_ok( $err, 'access admin' );

  $err = error_of( sub {
    MCP::Data::Config->new(
      dir => '/tmp/x',
      api => { users => [ { name => 'frank', password_env => $ENV_PW, access => 'all' } ] },
    );
  } );
  config_error_ok( $err, qr/^api\.users\[0\]\.access$/, 'users access all' );
  no_secret_ok( $err, 'users access all' );
};

subtest 'duplicate key names' => sub {
  my $err = error_of( sub {
    MCP::Data::Config->new(
      dir => '/tmp/x',
      api => {
        keys => [
          { name => 'admin', key     => $SECRET_FILE, access => 'write' },
          { name => 'admin', key_env => $ENV_KEY,     access => 'read' },
        ],
      },
    );
  } );
  config_error_ok( $err, qr/^api\.keys\[1\]\.name$/, 'duplicate name' );
  no_secret_ok( $err, 'duplicate name' );
};

subtest 'bad type definition under types' => sub {
  my $bad = book_type();
  $bad->{fields}{year} = { type => 'decimal' };
  my $err = error_of( sub { MCP::Data::Config->new( dir => '/tmp/x', types => { book => $bad } ) } );
  config_error_ok( $err, qr/^types\.book\b/, 'types.book with unknown field type' );

  $err = error_of( sub { MCP::Data::Config->new( dir => '/tmp/x', types => { 'Bad-Name' => book_type() } ) } );
  config_error_ok( $err, qr/^types\.Bad-Name\b/, 'types with an invalid type name' );
};

subtest 'YAML that is not a mapping' => sub {
  my $file = write_config("- dir\n- /tmp/x\n");
  my $err  = error_of( sub { MCP::Data::Config->load("$file") } );
  ok( blessed($err) && $err->isa('MCP::Data::Error'), 'throws MCP::Data::Error' ) or diag $err;
  is( eval { $err->code }, 'invalid_config', 'code invalid_config' );
};

subtest 'YAML that does not parse' => sub {
  my $file = write_config("dir: [unclosed\n  key: \"$SECRET_FILE\n");
  my $err  = error_of( sub { MCP::Data::Config->load("$file") } );
  ok( blessed($err) && $err->isa('MCP::Data::Error'), 'throws MCP::Data::Error' ) or diag $err;
  is( eval { $err->code }, 'invalid_config', 'code invalid_config' );
  no_secret_ok( $err, 'broken YAML' );
};

subtest 'unreadable file' => sub {
  push @TEMP, tempdir;
  my $missing = $TEMP[-1]->child('nope.yaml');
  my $err     = error_of( sub { MCP::Data::Config->load("$missing") } );
  ok( blessed($err) && $err->isa('MCP::Data::Error'), 'missing file: throws MCP::Data::Error' ) or diag $err;
  is( eval { $err->code }, 'invalid_config', 'missing file: code invalid_config' );

  SKIP: {
    skip 'root reads every file', 2 if $> == 0;
    my $file = write_config("dir: /tmp/x\n");
    chmod 0000, "$file";
    $err = error_of( sub { MCP::Data::Config->load("$file") } );
    chmod 0600, "$file";
    ok( blessed($err) && $err->isa('MCP::Data::Error'), 'no read permission: throws MCP::Data::Error' ) or diag $err;
    is( eval { $err->code }, 'invalid_config', 'no read permission: code invalid_config' );
  }
};

subtest 'several problems: all reported, each once, no secret' => sub {
  my $file = write_config(<<"YAML");
dir: /tmp/x
schema: closed
api:
  keys:
    - name: admin
      key: "$SECRET_FILE"
      key_env: $ENV_KEY
      access: root
    - name: admin
      key_env: $ENV_UNSET
      access: read
YAML
  my $err = error_of( sub { MCP::Data::Config->load("$file") } );
  config_error_ok( $err, qr/^schema$/, 'several problems' );
  config_error_ok( $err, qr/^api\.keys\[0\]\.access$/, 'several problems' );
  config_error_ok( $err, qr/^api\.keys\[1\]\.key_env$/, 'several problems' );
  my %seen;
  my @twice = grep { $seen{ $_->{field}."\0".$_->{reason} }++ == 1 }
    grep { ref $_ eq 'HASH' } @{ ( blessed $err && $err->can('details') && $err->details ) || [] };
  is_deeply( \@twice, [], 'each detail once' );
  no_secret_ok( $err, 'several problems' );
};

#### review round 1

# Runs $code with STDERR going to a file; returns what reached STDERR and the
# error $code threw (undef when it returned).
sub stderr_of {
  my ( $code ) = @_;
  push @TEMP, tempdir;
  my $log = $TEMP[-1]->child('stderr');
  open my $saved, '>&', \*STDERR or die 'cannot dup STDERR: '.$!;
  open STDERR, '>', "$log" or die 'cannot redirect STDERR: '.$!;
  my $err = error_of($code);
  open STDERR, '>&', $saved or die 'cannot restore STDERR: '.$!;
  return ( $log->slurp_raw, $err );
}

# The reason of the first detail whose field matches, or ''.
sub reason_of {
  my ( $err, $field ) = @_;
  return '' unless blessed $err && $err->can('details');
  my ($hit) = grep { ref $_ eq 'HASH' && ( $_->{field} // '' ) =~ $field } @{ $err->details || [] };
  return $hit ? $hit->{reason} // '' : '';
}

sub has_field {
  my ( $err, $field ) = @_;
  return 0 unless blessed $err && $err->can('details');
  return scalar grep { ref $_ eq 'HASH' && ( $_->{field} // '' ) =~ $field } @{ $err->details || [] };
}

subtest 'load: a relative dir counts from the directory of the file, not the cwd' => sub {
  my $file = write_config("dir: data\n");
  push @TEMP, tempdir;
  my $elsewhere = $TEMP[-1];
  my $cwd       = Path::Tiny->cwd;
  my $want      = $file->parent->child('data')->stringify;

  chdir "$elsewhere" or die 'cannot chdir: '.$!;
  my $config = eval { MCP::Data::Config->load("$file") };
  my $err    = $@;
  # The file given by a relative name, from its own parent's parent.
  chdir $file->parent->parent->stringify or die 'cannot chdir: '.$!;
  my $rel_name = $file->parent->basename.'/'.$file->basename;
  my $config2  = eval { MCP::Data::Config->load($rel_name) };
  my $err2     = $@;
  chdir "$cwd" or die 'cannot chdir back: '.$!;

  ok( blessed $config, 'absolute file name: accepted' ) or diag $err;
  is( eval { $config->dir }, $want, 'absolute file name: dir is next to the file' );
  ok( blessed $config2, 'relative file name: accepted' ) or diag $err2;
  is( eval { $config2->dir }, $want, 'relative file name: dir is next to the file, absolute' );
};

subtest 'a name used in api.keys and in api.users' => sub {
  my $err = error_of( sub {
    MCP::Data::Config->new(
      dir => '/tmp/x',
      api => {
        keys  => [ { name => 'frank', key          => $SECRET_FILE, access => 'read' } ],
        users => [ { name => 'frank', password_env => $ENV_PW,      access => 'write' } ],
      },
    );
  } );
  config_error_ok( $err, qr/^api\.users\[0\]\.name$/, 'frank in keys and users' );
  no_secret_ok( $err, 'frank in keys and users' );
};

subtest 'openapi and swagger_ui must be booleans' => sub {
  my $err = error_of( sub {
    MCP::Data::Config->new( dir => '/tmp/x', api => { openapi => 'yes', swagger_ui => 'on' } );
  } );
  config_error_ok( $err, qr/^api\.openapi$/,    'openapi yes' );
  config_error_ok( $err, qr/^api\.swagger_ui$/, 'swagger_ui on' );

  $err = error_of( sub { MCP::Data::Config->new( dir => '/tmp/x', api => { swagger_ui => {} } ) } );
  config_error_ok( $err, qr/^api\.swagger_ui$/, 'swagger_ui a mapping' );

  # YAML 1.2 Core: yes is a string, true a boolean.
  my $file = write_config("dir: /tmp/x\napi:\n  openapi: yes\n");
  $err = error_of( sub { MCP::Data::Config->load("$file") } );
  config_error_ok( $err, qr/^api\.openapi$/, 'openapi: yes in YAML' );

  $file = write_config("dir: /tmp/x\napi:\n  openapi: true\n  swagger_ui: false\n");
  my $config = eval { MCP::Data::Config->load("$file") };
  ok( blessed $config, 'true and false accepted' ) or return diag $@;
  is( $config->api->{openapi},    1, 'openapi true is 1' );
  is( $config->api->{swagger_ui}, 0, 'swagger_ui false is 0' );
};

subtest 'swagger_ui needs openapi' => sub {
  my $err = error_of( sub { MCP::Data::Config->new( dir => '/tmp/x', api => { openapi => 0, swagger_ui => 1 } ) } );
  config_error_ok( $err, qr/^api\.swagger_ui$/, 'openapi false, swagger_ui true' );
  like( $err->details->[0]{reason} // '', qr/openapi/, 'the reason names openapi' );

  my $file = write_config("dir: /tmp/x\napi:\n  openapi: false\n  swagger_ui: true\n");
  $err = error_of( sub { MCP::Data::Config->load("$file") } );
  config_error_ok( $err, qr/^api\.swagger_ui$/, 'the same in a file' );

  my $config = eval { MCP::Data::Config->new( dir => '/tmp/x', api => { swagger_ui => 1 } ) };
  ok( blessed $config, 'swagger_ui with the default openapi is fine' ) or diag $@;
  $config = eval { MCP::Data::Config->new( dir => '/tmp/x', api => { openapi => 0, swagger_ui => 0 } ) };
  ok( blessed $config, 'both off is fine' ) or diag $@;
};

subtest 'a *_env variable that is set but empty' => sub {
  my $empty = 'MCP_DATA_TEST_K38_EMPTY';
  local $ENV{$empty} = '';
  my $err = error_of( sub {
    MCP::Data::Config->new(
      dir => '/tmp/x',
      api => {
        keys  => [ { name => 'reporting', key_env      => $empty, access => 'read' } ],
        users => [ { name => 'frank',     password_env => $empty, access => 'write' } ],
      },
    );
  } );
  config_error_ok( $err, qr/^api\.keys\[0\]\.key_env$/,       'empty key_env' );
  config_error_ok( $err, qr/^api\.users\[0\]\.password_env$/, 'empty password_env' );
  like( "$err", qr/\Q$empty\E/, 'the message names the variable' );
};

subtest 'a ":" in an HTTP Basic user name' => sub {
  my $err = error_of( sub {
    MCP::Data::Config->new(
      dir => '/tmp/x',
      api => { users => [ { name => 'fr:ank', password_env => $ENV_PW, access => 'write' } ] },
    );
  } );
  config_error_ok( $err, qr/^api\.users\[0\]\.name$/, 'fr:ank' );
  no_secret_ok( $err, 'fr:ank' );
};

subtest 'types.X.name must be X' => sub {
  my $err = error_of( sub {
    MCP::Data::Config->new( dir => '/tmp/x', types => { book => { %{ book_type() }, name => 'buch' } } );
  } );
  config_error_ok( $err, qr/^types\.book\.name$/, 'name buch under key book' );

  my $config = eval {
    MCP::Data::Config->new( dir => '/tmp/x', types => { book => { %{ book_type() }, name => 'book' } } );
  };
  ok( blessed $config, 'name equal to the key accepted' ) or diag $@;
};

subtest 'embedding without engine' => sub {
  my $err = error_of( sub {
    MCP::Data::Config->new( dir => '/tmp/x', embedding => { model => 'text-embedding-3-small' } );
  } );
  config_error_ok( $err, qr/^embedding\.engine$/, 'model without engine' );
};

subtest 'type definition problems: field path versus type-level key' => sub {
  my $bad = book_type();
  $bad->{fields}{year} = { type => 'decimal' };
  my $err = error_of( sub { MCP::Data::Config->new( dir => '/tmp/x', types => { book => $bad } ) } );
  config_error_ok( $err, qr/^types\.book\.fields\.year\b/, 'unknown field type' );
  ok( !has_field( $err, qr/^types\.book\.year$/ ), 'a field problem is not reported as types.book.year' )
    or diag explain $err->details;

  $bad = book_type();
  $bad->{fields}{year} = { type => 'integer', bogus => 1 };
  $err = error_of( sub { MCP::Data::Config->new( dir => '/tmp/x', types => { book => $bad } ) } );
  config_error_ok( $err, qr/^types\.book\.fields\.year\b/, 'unknown key in a field' );

  $err = error_of( sub {
    MCP::Data::Config->new( dir => '/tmp/x', types => { book => { %{ book_type() }, year => 1 } } );
  } );
  config_error_ok( $err, qr/^types\.book\.year$/, 'unknown type-level key year' );
  ok( !has_field( $err, qr/^types\.book\.fields\./ ), 'a type-level key is not reported under fields' )
    or diag explain $err->details;
};

subtest 'YAML error from a tab: line and column, not the line' => sub {
  my $file = write_config("dir: /tmp/x\napi:\n\tkeys: $SECRET_FILE\n");
  my $err  = error_of( sub { MCP::Data::Config->load("$file") } );
  config_error_ok( $err, qr/^file$/, 'tab-indented line' );
  my $reason = reason_of( $err, qr/^file$/ );
  like( $reason, qr/\bline 3\b/,   'reason names line 3' );
  like( $reason, qr/\bcolumn 1\b/, 'reason names column 1' );
  unlike( "$err\n".$reason, qr/keys:/, 'the text of the line is not quoted' );
  no_secret_ok( $err, 'tab-indented line' );
};

subtest 'a %directive line with a secret: not on stderr, not in the error' => sub {
  for my $case (
    [ 'valid document',  "%FOO $SECRET_FILE\n---\ndir: /tmp/x\n" ],
    [ 'broken document', "%FOO $SECRET_FILE\n---\ndir: [unclosed\n" ],
  ) {
    my ( $label, $text ) = @$case;
    my $file = write_config($text);
    my ( $stderr, $err ) = stderr_of( sub { MCP::Data::Config->load("$file") } );
    unlike( $stderr, qr/\Q$SECRET_FILE\E/, $label.': no secret on stderr' );
    config_error_ok( $err, qr/^file$/, $label.' after a directive' );
    no_secret_ok( $err, $label );
  }
  # A document that parses but carries a directive the parser only warns about is
  # still refused, and the reason says why.
  my $file = write_config("%FOO $SECRET_FILE\n---\ndir: /tmp/x\n");
  my ( undef, $err ) = stderr_of( sub { MCP::Data::Config->load("$file") } );
  like( reason_of( $err, qr/^file$/ ), qr/unknown directive/, 'valid document: the reason names the unknown directive' )
    or diag explain( blessed $err ? $err->details : $err );
};

# YAML::PP errors that carry no Line/Column/Message block (an alias without anchor,
# an undefined tag handle, a second %YAML) fall back to the bare reason; the raw
# parser text would quote the secret and the parser's file paths.
subtest 'YAML errors without a position: the bare fallback reason' => sub {
  for my $case (
    [ 'alias without anchor as a value',    "dir: /tmp/x\nkey: *$SECRET_FILE\n" ],
    [ 'alias without anchor in a sequence', "dir: /tmp/x\nkeys:\n  - *$SECRET_FILE\n" ],
    [ 'alias without anchor as a key',      "dir: /tmp/x\n*$SECRET_FILE : 1\n" ],
    [ 'undefined tag handle',               "dir: /tmp/x\nkey: !e!$SECRET_FILE x\n" ],
    [ 'second %YAML directive',             "%YAML 1.2\n%YAML 1.2\n---\ndir: /tmp/x # $SECRET_FILE\n" ],
  ) {
    my ( $label, $text ) = @$case;
    my $file = write_config($text);
    my ( $stderr, $err ) = stderr_of( sub { MCP::Data::Config->load("$file") } );
    config_error_ok( $err, qr/^file$/, $label );
    is( reason_of( $err, qr/^file$/ ), 'not valid YAML', $label.': reason is exactly "not valid YAML"' );
    no_secret_ok( $err, $label );
    unlike( $stderr, qr/\Q$SECRET_FILE\E/, $label.': no secret on stderr' );
    my $text_out = blessed $err ? $err->message."\n".$json->encode( $err->details ) : "$err";
    unlike( $text_out, qr{/},    $label.': no path separator in message or details' );
    unlike( $text_out, qr/\.pm\b/, $label.': no .pm in message or details' );
  }
};

subtest 'load with an empty file name' => sub {
  my $err = error_of( sub { MCP::Data::Config->load('') } );
  config_error_ok( $err, qr/^file$/, q{load('')} );
};

subtest 'a file that is not UTF-8' => sub {
  push @TEMP, tempdir;
  my $file = $TEMP[-1]->child('latin1.yaml');
  $file->spew_raw("dir: /tmp/Stra\xdfe\xff\n");
  my $err = error_of( sub { MCP::Data::Config->load("$file") } );
  config_error_ok( $err, qr/^file$/, 'invalid UTF-8' );
  like( reason_of( $err, qr/^file$/ ), qr/UTF-?8/i, 'the reason says UTF-8' );
};

done_testing;
