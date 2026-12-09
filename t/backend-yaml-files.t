use strict;
use warnings;
use utf8;
use Test::More;
use JSON::MaybeXS qw( JSON );
use Path::Tiny qw( path tempdir );
use Scalar::Util qw( blessed );
use YAML::PP;

use MCP::Data::Backend::YAML;
use MCP::Data::Type;

my $kontakt_definition = {
  name   => 'kontakt',
  fields => {
    name  => { type => 'string', required => JSON->true },
    alter => { type => 'integer' },
    aktiv => { type => 'boolean' },
    tags  => { type => 'list', items => 'string' },
  },
};

sub kontakt { MCP::Data::Type->from_definition($kontakt_definition) }

sub error_code {
  my ( $code ) = @_;
  my $ok  = eval { $code->(); 1 };
  my $err = $@;
  return $ok ? undef
    : blessed($err) && $err->isa('MCP::Data::Error') ? $err->code
    : 'not an MCP::Data::Error: '.$err;
}

# { code, message } of the MCP::Data::Error the code throws; code undef otherwise
sub error_of {
  my ( $code ) = @_;
  my $ok  = eval { $code->(); 1 };
  my $err = $@;
  return { code => undef, message => 'no exception' } if $ok;
  return { code => undef, message => 'not an MCP::Data::Error: '.$err }
    unless blessed($err) && $err->isa('MCP::Data::Error');
  return { code => $err->code, message => $err->message };
}

# one line, control characters escaped: safe for diag
sub dumped { JSON::MaybeXS->new( canonical => 1, allow_nonref => 1 )->encode( $_[0] ) }

sub children {[ sort map { $_->basename } path(@_)->children ] }

# a backend in <tmp>/data, with kontakt saved; keep the third value (the
# tempdir object) in scope, or <tmp> is deleted as soon as it goes out of scope
sub fresh {
  my $parent  = tempdir();
  my $backend = MCP::Data::Backend::YAML->new( dir => $parent->child('data')->stringify );
  $backend->save_type( kontakt() );
  return ( $backend, $parent->child('data'), $parent );
}

subtest 'dir is created when missing' => sub {
  my $tmp  = tempdir();
  my $deep = $tmp->child( 'neu', 'tief' );
  MCP::Data::Backend::YAML->new( dir => $deep->stringify );
  ok( -d $deep, 'new(dir => <tmp>/neu/tief) creates the directory' );
};

subtest 'files on disk' => sub {
  my ( $backend, $dir, $parent ) = fresh();
  $backend->create_record( 'kontakt', undef,
    { name => 'Ada', alter => 36, aktiv => JSON->true, tags => [ qw( a b ) ] } );

  ok( -f $dir->child( 'kontakt', '_type.yaml' ), 'kontakt/_type.yaml exists' );
  ok( -f $dir->child( 'kontakt', '0001.yaml' ),  'kontakt/0001.yaml exists' );

  my $file = YAML::PP->new( boolean => 'JSON::PP' )->load_file( $dir->child( 'kontakt', '0001.yaml' )->stringify );
  is_deeply( [ sort keys %$file ], [ qw( aktiv alter name tags ) ], 'the record file holds exactly the fields, no id' );
  is( $file->{name}, 'Ada', 'name in the file' );
  ok( $file->{alter} == 36, 'alter in the file' );
  ok( $file->{aktiv}, 'aktiv in the file is true' );
  is_deeply( $file->{tags}, [ qw( a b ) ], 'tags in the file' );
};

subtest 'hand-written files' => sub {
  my ( $backend, $dir, $parent ) = fresh();

  $dir->child( 'kontakt', 'hand.yaml' )->spew_utf8("name: Händisch\nalter: 7\n");
  is_deeply( $backend->get_record( 'kontakt', 'hand' ), { name => 'Händisch', alter => 7 },
    'get_record reads a file written by hand, UTF-8 included' );

  $dir->child( 'kontakt', 'kaputt.yaml' )->spew_utf8("name: [nicht zu\n  : :\n");
  is( error_code( sub { $backend->get_record( 'kontakt', 'kaputt' ) } ), 'unreadable_record',
    'broken YAML throws unreadable_record' );

  $dir->child( 'kontakt', 'liste.yaml' )->spew_utf8("- a\n- b\n");
  is( error_code( sub { $backend->get_record( 'kontakt', 'liste' ) } ), 'unreadable_record',
    'a file that is not a mapping throws unreadable_record' );
};

subtest 'values are normalized before they are written' => sub {
  my ( $backend, $dir, $parent ) = fresh();
  my $json = JSON::MaybeXS->new( canonical => 1 );

  my $s = '42';
  my $x = $s + 0;    # Perl now also holds $s as a number
  my $id = $backend->create_record( 'kontakt', undef, { name => $s } );
  is( $json->encode( $backend->get_record( 'kontakt', $id ) ), '{"name":"42"}',
    'a string once used as a number is written as the string "42"' );
  my $file = YAML::PP->new( schema => ['Core'] )->load_file( $dir->child( 'kontakt', $id.'.yaml' )->stringify );
  is( $json->encode($file), '{"name":"42"}', 'the file holds the string "42", not the number 42' );

  is( error_code( sub { $backend->create_record( 'kontakt', undef, { name => [1] } ) } ), 'invalid_data',
    'a list for a string field throws invalid_data' );
  is( $backend->count_records('kontakt'), 1, 'the rejected record is not written' );
};

# k19: a broken stored definition is a domain error of its own, as a broken
# record file is unreadable_record; type_list turns it into a warning.
subtest 'a broken _type.yaml throws unreadable_type, naming the type, not the path' => sub {
  my %broken = (
    'unreadable YAML'         => "name: [nicht zu\n  : :\n",
    'fields: 5'               => "name: kontakt\nfields: 5\n",
    'name: other in kontakt/' => "name: other\nfields:\n  name:\n    type: string\n",
  );
  for my $case ( sort keys %broken ) {
    my ( $backend, $dir, $parent ) = fresh();
    $dir->child( 'kontakt', '_type.yaml' )->spew_utf8( $broken{$case} );
    my $ok  = eval { $backend->load_type('kontakt'); 1 };
    my $err = $@;
    my $is_error = !$ok && blessed($err) && $err->isa('MCP::Data::Error');
    is( $is_error ? $err->code : undef, 'unreadable_type', $case.': load_type throws unreadable_type' )
      or diag( $ok ? 'no exception' : 'exception: '.$err );
    my $message = $is_error ? $err->message : '';
    like( $message, qr/kontakt/, $case.': the message names kontakt' );
    unlike( $message, qr{/}, $case.': the message holds no path' );
  }
};

# k19: one broken type does not hide the others.
subtest 'a broken _type.yaml next to a good type' => sub {
  my ( $backend, $dir, $parent ) = fresh();
  $dir->child( 'kaputt', '_type.yaml' )->touchpath->spew_utf8("name: [nicht zu\n  : :\n");
  $dir->child( 'falsch', '_type.yaml' )->touchpath->spew_utf8("name: falsch\nfields: 5\n");

  my $names = eval { $backend->type_names };
  is_deeply( $names, [ qw( falsch kaputt kontakt ) ], 'type_names still names the broken types' ) or diag($@);
  my $type = eval { $backend->load_type('kontakt') };
  ok( blessed($type) && $type->isa('MCP::Data::Type'), 'the good type still loads' ) or diag($@);
  is( error_code( sub { $backend->load_type($_) } ), 'unreadable_type', 'load_type of '.$_.' throws unreadable_type' )
    for qw( kaputt falsch );
};

# k20: a .yaml file whose name is no valid record id is named in the warnings;
# the reserved files and files of other kinds are passed over silently.
subtest 'a record file with an invalid id as name is a warning' => sub {
  my ( $backend, $dir, $parent ) = fresh();
  $backend->create_record( 'kontakt', undef, { name => 'Eins' } );
  $backend->create_record( 'kontakt', undef, { name => 'Zwei' } );

  my $type_dir = $dir->child('kontakt');
  $type_dir->child('Ada.yaml')->spew_utf8("name: Ada\n");
  $type_dir->child('x y.yaml')->spew_utf8("name: X Y\n");
  $type_dir->child('_index.yaml')->spew_utf8("dimensions: 3\nmodel: fake\nrecords: {}\n");
  $type_dir->child('notiz.txt')->spew("nur eine Notiz\n");
  $type_dir->child('0001.yaml~')->spew_utf8("name: Sicherung\n");
  $type_dir->child('0001.yaml.bak')->spew_utf8("name: Sicherung\n");
  $type_dir->child('ordner.yaml')->mkpath;

  my $found = eval { $backend->find_records( kontakt(), undef ) };
  diag($@) unless $found;
  $found //= {};
  is_deeply( [ map { $_->{id} } @{ $found->{records} // [] } ], [ qw( 0001 0002 ) ], 'the good records come' );
  is( $found->{total}, 2, 'total counts only the good records' );
  is_deeply(
    [ sort { $a->{id} cmp $b->{id} } @{ $found->{warnings} // [] } ],
    [
      { id => 'Ada', reason => 'file name is not a valid record id' },
      { id => 'x y', reason => 'file name is not a valid record id' },
    ],
    'Ada.yaml and "x y.yaml" are warnings; _type.yaml, _index.yaml, other files and directories are not',
  ) or diag( explain( $found->{warnings} ) );
  is( eval { $backend->count_records('kontakt') }, 2, 'count_records still counts only the good records' );
};

# k25: a name with a newline is a misnamed file like any other; the warning's id
# is the file name without .yaml, newline included.
subtest 'a record file whose name holds a newline is a warning' => sub {
  my ( $backend, $dir, $parent ) = fresh();
  $backend->create_record( 'kontakt', undef, { name => 'Eins' } );
  $dir->child( 'kontakt', "a\nb.yaml" )->spew_utf8("name: Zeilenumbruch\n");

  my $found = eval { $backend->find_records( kontakt(), undef ) };
  diag($@) unless $found;
  $found //= {};
  is_deeply( [ map { $_->{id} } @{ $found->{records} // [] } ], [ qw( 0001 ) ], 'only the good record comes' );
  is_deeply(
    $found->{warnings},
    [ { id => "a\nb", reason => 'file name is not a valid record id' } ],
    'the file a<newline>b.yaml is a warning with the id a<newline>b',
  ) or diag( dumped( $found->{warnings} ) );
};

# k25: dot files (hidden files, macOS ._ resource forks) are passed over silently.
subtest 'files starting with a dot are passed over without a warning' => sub {
  my ( $backend, $dir, $parent ) = fresh();
  $backend->create_record( 'kontakt', undef, { name => 'Eins' } );
  $dir->child( 'kontakt', '.hidden.yaml' )->spew_utf8("name: Versteckt\n");
  $dir->child( 'kontakt', '._0001.yaml' )->spew_raw("\x00\x05\x16\x07\xff\xfe");

  my $found = eval { $backend->find_records( kontakt(), undef ) };
  diag($@) unless $found;
  $found //= {};
  is_deeply( [ map { $_->{id} } @{ $found->{records} // [] } ], [ qw( 0001 ) ], 'only the good record comes' );
  is_deeply( $found->{warnings}, [], '.hidden.yaml and ._0001.yaml give no warning' )
    or diag( dumped( $found->{warnings} ) );
  is( eval { $backend->count_records('kontakt') }, 1, 'count_records does not count them' );
};

# k16: the reason names the cause: a file without read permission "cannot be
# read", a file with bytes that are no UTF-8 "is not valid UTF-8"; never a path.
subtest 'a record file that is not valid UTF-8' => sub {
  my ( $backend, $dir, $parent ) = fresh();
  $dir->child( 'kontakt', '0001.yaml' )->spew_raw("name: \xff\xfe\n");

  my $err = error_of( sub { $backend->get_record( 'kontakt', '0001' ) } );
  is( $err->{code}, 'unreadable_record', 'get_record throws unreadable_record' );
  like( $err->{message}, qr/is not valid UTF-8/, 'the message says it is not valid UTF-8' );

  my $found = eval { $backend->find_records( kontakt(), undef ) } // {};
  like( ( $found->{warnings} // [] )->[0]{reason} // '', qr/is not valid UTF-8/,
    'find_records warns that it is not valid UTF-8' );
};

SKIP: {
  skip 'running as root: a file without read permission is still readable', 2 if $> == 0;

  subtest 'a record file without read permission' => sub {
    my ( $backend, $dir, $parent ) = fresh();
    $backend->create_record( 'kontakt', undef, { name => 'Eins' } );
    $backend->create_record( 'kontakt', undef, { name => 'Zwei' } );
    my $file = $dir->child( 'kontakt', '0002.yaml' );
    $file->chmod(0000);

    my $err = error_of( sub { $backend->get_record( 'kontakt', '0002' ) } );
    is( $err->{code}, 'unreadable_record', 'get_record throws unreadable_record' );
    like( $err->{message}, qr/cannot be read/, 'the message says it cannot be read' );
    unlike( $err->{message}, qr/UTF-8/, 'the message does not blame UTF-8' );
    unlike( $err->{message}, qr{/}, 'the message holds no path' );

    my $found = eval { $backend->find_records( kontakt(), undef ) };
    diag($@) unless $found;
    $found //= {};
    is_deeply( [ map { $_->{id} } @{ $found->{records} // [] } ], [ qw( 0001 ) ], 'the readable record comes' );
    my @warnings = @{ $found->{warnings} // [] };
    is( scalar @warnings, 1, 'one warning' ) or diag( dumped( \@warnings ) );
    is( $warnings[0]{id}, '0002', 'the warning names 0002' );
    my $reason = $warnings[0]{reason} // '';
    like( $reason, qr/cannot be read/, 'the reason says it cannot be read' );
    unlike( $reason, qr/UTF-8/, 'the reason does not blame UTF-8' );
    unlike( $reason, qr{/}, 'the reason holds no path' );

    $file->chmod(0644);
  };

  subtest 'a _type.yaml without read permission' => sub {
    my ( $backend, $dir, $parent ) = fresh();
    my $file = $dir->child( 'kontakt', '_type.yaml' );
    $file->chmod(0000);

    my $err = error_of( sub { $backend->load_type('kontakt') } );
    is( $err->{code}, 'unreadable_type', 'load_type throws unreadable_type' );
    like( $err->{message}, qr/kontakt/, 'the message names kontakt' );
    like( $err->{message}, qr/cannot be read/, 'the message says it cannot be read' );
    unlike( $err->{message}, qr/UTF-8/, 'the message does not blame UTF-8' );
    unlike( $err->{message}, qr{/}, 'the message holds no path' );

    $file->chmod(0644);
  };
}

subtest 'foreign things in the data directory are passed over' => sub {
  my ( $backend, $dir, $parent ) = fresh();
  $backend->create_record( 'kontakt', undef, { name => 'Ada' } );

  $dir->child( '.git', 'HEAD' )->touchpath->spew("ref: refs/heads/main\n");
  $dir->child('README.md')->spew("# Daten\n");
  $dir->child('leer')->mkpath;
  $dir->child( 'Gross', '_type.yaml' )->touchpath->spew_utf8("name: Gross\nfields:\n  name:\n    type: string\n");
  $dir->child( 'kontakt', 'notiz.txt' )->spew("nur eine Notiz\n");
  $dir->child( 'kontakt', 'Foo.yaml' )->spew_utf8("name: Foo\n");
  $dir->child( 'kontakt', '0003.yaml~' )->spew_utf8("name: Sicherung\n");

  my $names = eval { $backend->type_names };
  is_deeply( $names, [ qw( kontakt ) ], 'type_names counts only kontakt' ) or diag($@);
  my $count = eval { $backend->count_records('kontakt') };
  is( $count, 1, 'count_records counts only real record files' ) or diag($@);
  my $id = eval { $backend->create_record( 'kontakt', undef, { name => 'Zwei' } ) };
  is( $id, '0002', 'the next id ignores 0003.yaml~' ) or diag($@);
};

subtest 'no temporary file is left behind' => sub {
  my ( $backend, $dir, $parent ) = fresh();
  $backend->create_record( 'kontakt', undef, { name => 'Ada' } );
  $backend->update_record( 'kontakt', '0001', { name => 'Ada King' } );
  $backend->create_record( 'kontakt', 'analytical', { name => 'Analytical' } );
  $backend->delete_record( 'kontakt', 'analytical' );
  $backend->save_type( kontakt() );
  is_deeply( children( $dir, 'kontakt' ), [ qw( 0001.yaml _type.yaml ) ],
    'only the record and the type file are in the type directory' );
  is_deeply( children($dir), [ qw( kontakt ) ], 'only the type directory is in the data directory' );
};

subtest 'nothing is written outside the data directory' => sub {
  my ( $backend, $dir, $parent ) = fresh();
  $backend->create_record( 'kontakt', '0001', { name => 'Ada' } );
  $parent->child('nachbar')->mkpath;
  $parent->child( 'nachbar', 'datei.yaml' )->spew_utf8("name: Nachbar\n");

  my $snapshot = sub {
    my %seen;
    my $iter = $parent->iterator( { recurse => 1 } );
    while ( my $p = $iter->() ) {
      $seen{ $p->relative($parent)->stringify } = -f $p ? $p->slurp_raw : 'dir';
    }
    return \%seen;
  };
  my $before = $snapshot->();

  my @attacks = (
    sub { $backend->create_record( '../nachbar', undef, { name => 'X' } ) },
    sub { $backend->create_record( '..', 'nachbar', { name => 'X' } ) },
    sub { $backend->create_record( 'kontakt', '../../nachbar/datei', { name => 'X' } ) },
    sub { $backend->update_record( 'kontakt', '../../nachbar/datei', { name => 'X' } ) },
    sub { $backend->delete_record( 'kontakt', '../../nachbar/datei' ) },
    sub { $backend->delete_record( '../nachbar', 'datei' ) },
    sub { $backend->delete_type('../nachbar') },
    sub { $backend->get_record( 'kontakt', '../../etc/passwd' ) },
    sub { $backend->count_records('../nachbar') },
  );
  for my $i ( 0 .. $#attacks ) {
    is( error_code( $attacks[$i] ), 'invalid_name', 'attack '.( $i + 1 ).' throws invalid_name' );
  }

  is_deeply( $snapshot->(), $before, 'the parent of the data directory is unchanged' );
};

done_testing;
