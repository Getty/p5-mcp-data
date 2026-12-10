use strict;
use warnings;
use Test::More;
use IPC::Run qw( run timeout );
use JSON::MaybeXS qw( decode_json encode_json );
use Path::Tiny qw( path tempdir );

# bin/mcp-data --config FILE (plan docs/superpowers/plans/2026-12-10-config-and-rest-api.md,
# Aufgabe 1): the file gives what the command line does not, the command line wins, a
# configuration error ends the program with status 2 and a message on stderr that carries
# no secret. Protocol framing as in t/cli-stdio.t (docs/research/mcp-spec.md §1.3, §1.6).

my $BIN     = 'bin/mcp-data';
my $TIMEOUT = 30;
my $ROOT    = path('.')->absolute;

delete $ENV{MOJO_MCP_VERSION};

my $SECRET_FILE = 'file-secret-Pq2wE7rT';
my $SECRET_ENV  = 'env-secret-Zm5xC8vB';
my $ENV_KEY     = 'MCP_DATA_TEST_K38_CLI_KEY';
my $ENV_UNSET   = 'MCP_DATA_TEST_K38_CLI_UNSET';
$ENV{$ENV_KEY} = $SECRET_ENV;
delete $ENV{$ENV_UNSET};

my %META = (
  'io.modelcontextprotocol/protocolVersion'    => '2026-07-28',
  'io.modelcontextprotocol/clientCapabilities' => {},
);

sub call_line {
  my ( $id, $tool, $arguments ) = @_;
  return encode_json({
    jsonrpc => '2.0',
    id      => $id,
    method  => 'tools/call',
    params  => { name => $tool, arguments => $arguments, _meta => {%META} },
  })."\n";
}

sub run_bin {
  my ( $input, @args ) = @_;
  return run_bin_with( {}, $input, @args );
}

# Like run_bin, with options: cwd (the directory the program starts in) and inc
# (extra library directories, searched after lib).
sub run_bin_with {
  my ( $opt, $input, @args ) = @_;
  my ( $out, $err ) = ( '', '' );
  my @inc  = map { '-I'.$_ } @{ $opt->{inc} || [] };
  my @init = $opt->{cwd} ? ( init => sub { chdir $opt->{cwd} or die 'cannot chdir: '.$! } ) : ();
  my $finished = eval {
    run [ $^X, '-I'.$ROOT->child('lib'), @inc, ''.$ROOT->child($BIN), @args ], @init,
      \$input, \$out, \$err, timeout($TIMEOUT);
    1;
  };
  diag('mcp-data did not finish: '.$@) unless $finished;
  return { finished => $finished, exit => ( $finished ? $? >> 8 : undef ), out => $out, err => $err };
}

sub write_config {
  my ( $dir, $text ) = @_;
  my $file = $dir->child('mcp-data.yaml');
  $file->spew_utf8($text);
  return $file;
}

my $define = call_line(1, type_define => {
  name   => 'firma',
  fields => { name => { type => 'string', required => JSON::MaybeXS::true } },
});

ok( -f $BIN, $BIN.' exists' );

subtest 'dir from the config file' => sub {
  my $tmp  = tempdir;
  my $data = $tmp->child('data');
  my $file = write_config($tmp, 'dir: '.$data."\n");

  my $run = run_bin($define, '--config', "$file");
  ok( $run->{finished}, 'process ends' );
  is( $run->{exit}, 0, 'exit code 0' ) or diag $run->{err};
  my $res = eval { decode_json( ( split /\n/, $run->{out} )[0] // '' ) } // {};
  ok( $res->{result} && !$res->{result}{isError}, 'type_define answered without error' ) or diag $run->{out};
  ok( -d $data->child('firma'), 'the type is stored in the dir of the file' );
};

subtest '--dir on the command line wins' => sub {
  my $tmp      = tempdir;
  my $from_cfg = $tmp->child('from-config');
  my $from_cli = $tmp->child('from-cli');
  my $file     = write_config($tmp, 'dir: '.$from_cfg."\n");

  my $run = run_bin($define, '--config', "$file", '--dir', "$from_cli");
  ok( $run->{finished}, 'process ends' );
  is( $run->{exit}, 0, 'exit code 0' ) or diag $run->{err};
  ok( -d $from_cli->child('firma'), 'the type is stored in --dir' );
  ok( !-e $from_cfg->child('firma'), 'nothing in the dir of the file' );
};

subtest 'no dir in the file and no --dir' => sub {
  my $tmp  = tempdir;
  my $file = write_config($tmp, "schema: open\n");
  my $run  = run_bin('', '--config', "$file");
  ok( $run->{finished}, 'process ends' );
  is( $run->{exit}, 2, 'exit code 2' );
  is( $run->{out}, '', 'stdout empty' );
  like( $run->{err}, qr/--dir/, 'stderr names --dir' );
};

subtest 'config error: exit 2, message on stderr, no secret' => sub {
  my $tmp  = tempdir;
  my $data = $tmp->child('data');
  my $file = write_config($tmp, <<"YAML");
dir: $data
api:
  keys:
    - name: admin
      key: "$SECRET_FILE"
      access: root
    - name: reporting
      key_env: $ENV_KEY
      acess: read
    - name: other
      key_env: $ENV_UNSET
      access: read
YAML
  my $run = run_bin('', '--config', "$file");
  ok( $run->{finished}, 'process ends' );
  is( $run->{exit}, 2, 'exit code 2' );
  is( $run->{out}, '', 'stdout empty' );
  like( $run->{err}, qr/invalid_config/, 'stderr carries the code' );
  like( $run->{err}, qr/api\.keys\[0\]\.access/, 'stderr names the field' );
  like( $run->{err}, qr/\Q$ENV_UNSET\E/, 'stderr names the unset variable' );
  unlike( $run->{err}, qr/\Q$SECRET_FILE\E/, 'no secret from the file on stderr' );
  unlike( $run->{err}, qr/\Q$SECRET_ENV\E/, 'no secret from the environment on stderr' );
  ok( !-e $data, 'no data directory created' );
};

subtest 'missing config file: exit 2' => sub {
  my $tmp = tempdir;
  my $run = run_bin('', '--config', ''.$tmp->child('nope.yaml'));
  ok( $run->{finished}, 'process ends' );
  is( $run->{exit}, 2, 'exit code 2' );
  is( $run->{out}, '', 'stdout empty' );
  like( $run->{err}, qr/invalid_config/, 'stderr carries the code' );
};

subtest '--help lists --config' => sub {
  my $run = run_bin('', '--help');
  ok( $run->{finished}, 'process ends' );
  is( $run->{exit}, 0, 'exit code 0' );
  like( $run->{out}, qr/--config\b/, 'usage names --config' );
};

subtest 'relative dir in the file: from the directory of the file, not the cwd' => sub {
  my $tmp       = tempdir;
  my $conf_dir  = $tmp->child('conf');
  my $elsewhere = $tmp->child('elsewhere');
  $_->mkpath for $conf_dir, $elsewhere;
  my $file = write_config($conf_dir, "dir: data\n");

  for my $case ( [ 'absolute --config', "$file" ], [ 'relative --config', '../conf/mcp-data.yaml' ] ) {
    my ( $label, $name ) = @$case;
    my $run = run_bin_with( { cwd => "$elsewhere" }, $define, '--config', $name );
    ok( $run->{finished}, $label.': process ends' );
    is( $run->{exit}, 0, $label.': exit code 0' ) or diag $run->{err};
    ok( -d $conf_dir->child('data')->child('firma'), $label.': the type is stored next to the file' );
    ok( !-e $elsewhere->child('data'), $label.': nothing under the cwd' );
  }
};

# Two fake Langertha engines that write the class and the arguments they were
# built with to the file in MCP_DATA_TEST_K38_PROBE, so the test sees which
# embedding settings reached the engine.
sub probe_lib {
  my $lib = tempdir;
  for my $name (qw( K38ProbeA K38ProbeB )) {
    my $pm = $lib->child( 'Langertha', 'Engine', $name.'.pm' );
    $pm->parent->mkpath;
    $pm->spew_utf8(<<"PERL");
package Langertha::Engine::$name;
use strict;
use warnings;
use JSON::MaybeXS qw( encode_json );
use Path::Tiny qw( path );
sub new {
  my ( \$class, %arg ) = \@_;
  path( \$ENV{MCP_DATA_TEST_K38_PROBE} )->spew_utf8( encode_json( { class => \$class, %arg } ) );
  return bless {%arg}, \$class;
}
sub simple_embedding { [ 0, 1 ] }
1;
PERL
  }
  return $lib;
}

subtest 'embedding options on the command line win over the file, one by one' => sub {
  my $tmp   = tempdir;
  my $lib   = probe_lib();
  my $probe = $tmp->child('probe.json');
  local $ENV{MCP_DATA_TEST_K38_PROBE} = "$probe";
  my $file = write_config($tmp, <<"YAML");
dir: ${\ $tmp->child('data') }
embedding:
  engine: K38ProbeA
  model: file-model
  url: file-url
YAML

  my @cases = (
    [ 'file only',          [],                                     'K38ProbeA', 'file-model', 'file-url' ],
    [ '--embedding-engine', [ '--embedding-engine', 'K38ProbeB' ],  'K38ProbeB', 'file-model', 'file-url' ],
    [ '--embedding-model',  [ '--embedding-model',  'cli-model' ],  'K38ProbeA', 'cli-model',  'file-url' ],
    [ '--embedding-url',    [ '--embedding-url',    'cli-url' ],    'K38ProbeA', 'file-model', 'cli-url' ],
  );
  for my $case (@cases) {
    my ( $label, $cli, $class, $model, $url ) = @$case;
    $probe->remove;
    my $run = run_bin_with( { inc => ["$lib"] }, '', '--config', "$file", @$cli );
    ok( $run->{finished}, $label.': process ends' );
    is( $run->{exit}, 0, $label.': exit code 0' ) or diag $run->{err};
    my $got = -f $probe ? eval { decode_json( $probe->slurp_utf8 ) } // {} : {};
    is( $got->{class},           'Langertha::Engine::'.$class, $label.': engine' );
    is( $got->{embedding_model}, $model,                       $label.': model' );
    is( $got->{url},             $url,                         $label.': url' );
  }
};

subtest 'a %directive line with a secret: not on stderr' => sub {
  my $tmp = tempdir;
  for my $case (
    [ 'valid document',  "%FOO $SECRET_FILE\n---\ndir: ${\ $tmp->child('data') }\n" ],
    [ 'broken document', "%FOO $SECRET_FILE\n---\ndir: [unclosed\n" ],
  ) {
    my ( $label, $text ) = @$case;
    my $file = write_config($tmp, $text);
    my $run  = run_bin('', '--config', "$file");
    ok( $run->{finished}, $label.': process ends' );
    unlike( $run->{err}, qr/\Q$SECRET_FILE\E/, $label.': no secret on stderr' );
    unlike( $run->{out}, qr/\Q$SECRET_FILE\E/, $label.': no secret on stdout' );
  }
};

# k39: schema and types from the file reach MCP::Data (plan Aufgabe 2): with
# schema: locked tools/list has no type_define / type_delete, and a type from
# types: is created and protected.
subtest 'schema: locked and types: from the file' => sub {
  my $tmp  = tempdir;
  my $data = $tmp->child('data');
  my $file = write_config($tmp, <<"YAML");
dir: $data
schema: locked
types:
  buch:
    description: Ein Buch
    fields:
      titel: { type: string, required: true }
YAML
  my $input = encode_json({
    jsonrpc => '2.0',
    id      => 1,
    method  => 'tools/list',
    params  => { _meta => {%META} },
  })."\n"
    .call_line(2, type_get => { name => 'buch' })
    .call_line(3, type_define => { name => 'notiz', fields => { text => { type => 'string' } } })
    .call_line(4, record_create => { type => 'buch', data => { titel => 'Momo' } });

  my $run = run_bin($input, '--config', "$file");
  ok( $run->{finished}, 'process ends' );
  is( $run->{exit}, 0, 'exit code 0' ) or diag $run->{err};
  my %res = map { $_->{id} => $_ } grep { ref $_ eq 'HASH' && defined $_->{id} }
    map { eval { decode_json($_) } } split /\n/, $run->{out};

  my %tool = map { $_->{name} => 1 } @{ ( $res{1}{result} // {} )->{tools} // [] };
  ok( $tool{type_get} && $tool{record_create}, 'tools/list answered with the reading and record tools' )
    or diag $run->{out};
  ok( !$tool{type_define}, 'tools/list has no type_define' );
  ok( !$tool{type_delete}, 'tools/list has no type_delete' );

  my $type = ( ( $res{2}{result} // {} )->{structuredContent} // {} )->{type} // {};
  is( $type->{name}, 'buch', 'type_get: the configured type exists' ) or diag $run->{out};
  ok( $type->{protected}, 'type_get: the configured type is protected' );
  ok( -f $data->child('buch', '_type.yaml'), 'the type is stored in the dir' );

  # Not offered, so unknown to the protocol: -32602 (docs/research/mcp-spec.md).
  ok( $res{3} && ( $res{3}{error} || ( $res{3}{result} // {} )->{isError} ), 'type_define: refused' )
    or diag $run->{out};
  ok( !-e $data->child('notiz'), 'no notiz type stored' );

  ok( ( $res{4}{result} && !$res{4}{result}{isError} ), 'record_create in the configured type works' )
    or diag $run->{out};
};

# { relative path => bytes } of every file under $dir.
sub files_of {
  my ( $dir ) = @_;
  my %files;
  $dir->visit( sub { $files{ $_->relative($dir).'' } = $_->slurp_raw if $_->is_file }, { recurse => 1 } );
  return \%files;
}

# k39: configured types whose stored records do not fit: exit 1, one line per
# problem on stderr ("- type/id: reason"), nothing in the directory changed.
subtest 'types: whose stored records do not fit: exit 1, the reasons, files unchanged' => sub {
  my $tmp  = tempdir;
  my $data = $tmp->child('data');
  my $open = write_config($tmp, 'dir: '.$data."\n");
  my $fill = join '',
    map {
      my ( $id, $type ) = @$_;
      call_line($id, ( $id <= 2 ? 'type_define' : 'record_create' ) => ( $id <= 2
        ? { name => $type, fields => { titel => { type => 'string', required => JSON::MaybeXS::true } } }
        : { type => $type, data => { titel => 'T'.$id } } ));
    } [ 1, 'buch' ], [ 2, 'heft' ], [ 3, 'buch' ], [ 4, 'buch' ], [ 5, 'heft' ];
  my $setup = run_bin($fill, '--config', "$open");
  is( $setup->{exit}, 0, 'setup: types and records stored' ) or diag $setup->{err};
  is( scalar( () = $setup->{out} =~ /"isError":true/g ), 0, 'setup: no tool failed' ) or diag $setup->{out};

  my $before = files_of($data);
  ok( scalar( grep { m{\A(?:buch|heft)/[0-9]+\.yaml\z} } keys %$before ) == 3, 'setup: three record files' )
    or diag( join ', ', sort keys %$before );

  my $stricter = <<"YAML";
dir: $data
types:
YAML
  $stricter .= "  $_:\n    fields:\n      titel: { type: string, required: true }\n      isbn: { type: string, required: true }\n"
    for qw( buch heft );
  my $strict = $tmp->child('strict');
  $strict->mkpath;
  my $file = write_config($strict, $stricter);

  my $run = run_bin('', '--config', "$file");
  ok( $run->{finished}, 'process ends' );
  is( $run->{exit}, 1, 'exit code 1' ) or diag $run->{err};
  is( $run->{out}, '', 'stdout empty' );
  like( $run->{err}, qr/type_incompatible/, 'stderr carries the code' );
  my @lines = grep { /\A- / } split /\n/, $run->{err};
  is_deeply( [ sort map { m{\A- ([^:]+):} ? $1 : $_ } @lines ], [qw( buch/0001 buch/0002 heft/0001 )],
    'one "- type/id:" line per record that does not fit' ) or diag $run->{err};
  like( $_, qr/isbn/, 'the reason names the field: '.$_ ) for @lines;
  unlike( $run->{err}, qr/\Q$data\E\//, 'no file path below the data directory on stderr' );

  is_deeply( files_of($data), $before, 'every file in the data directory as before' );
};

done_testing;
