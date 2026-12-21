use strict;
use warnings;
use Test::More;

use File::Temp qw( tempdir );
use FindBin;
use lib $FindBin::Bin.'/lib';

use JSON::MaybeXS qw( JSON is_bool );
use MCP::Data;
use MCP::Data::Backend::YAML;
use MCP::Data::TestHelper qw(
  capture_stderr
  json_text
  new_app
  rpc
  rpc_request
  tool_error
  tool_ok
);
use Path::Tiny qw( path );
use Scalar::Util qw( blessed );

# k39: MCP::Data->new( protected_types => { name => definition } ) (plan
# docs/superpowers/plans/2026-12-10-config-and-rest-api.md, Aufgabe 2; design
# docs/superpowers/specs/2026-12-10-config-and-rest-api-design.md, "Vorgegebene
# Typen"). new brings each protected type to its definition by the rules of
# type_define, or dies with the reasons and changes nothing. Afterwards
# type_define and type_delete on it are type_protected, its records stay
# writable, and type_list / type_get mark it with "protected": true.
#
# The definitions carry their name, as MCP::Data::Config->types gives them.

#### Fixtures

sub buch_definition {
  return {
    name        => 'buch',
    description => 'Ein Buch',
    fields      => {
      titel => { type => 'string', required => JSON->true },
    },
  };
}

# buch with an added optional field: fits every record of buch_definition.
sub buch_wider {
  my $def = buch_definition();
  $def->{fields}{jahr} = { type => 'integer' };
  return $def;
}

# buch with an added required field: no record of buch_definition fits.
sub buch_stricter {
  my $def = buch_definition();
  $def->{fields}{isbn} = { type => 'string', required => JSON->true };
  return $def;
}

sub notiz_definition {
  return {
    name   => 'notiz',
    fields => { text => { type => 'string' } },
  };
}

# ( $backend, $dir ): a YAML store in which an open MCP::Data defined buch and
# stored $records records in it.
sub store_with_buch {
  my ( $records ) = @_;
  my ( $open, $backend, $dir ) = new_app();
  tool_ok( $open, 'type_define', buch_definition() );
  tool_ok( $open, 'record_create', { type => 'buch', data => { titel => 'Buch '.$_ } } ) for 1 .. $records // 0;
  return ( $backend, $dir );
}

sub protected_app {
  my ( $dir, %types ) = @_;
  return MCP::Data->new(
    backend         => MCP::Data::Backend::YAML->new( dir => $dir ),
    protected_types => \%types,
  );
}

# { relative path => bytes } of every file under $dir, "(dir)" for a directory.
sub snapshot {
  my ( $dir ) = @_;
  my %files;
  path($dir)->visit(
    sub { $files{ $_->relative($dir).'' } = $_->is_file ? $_->slurp_raw : '(dir)' },
    { recurse => 1 },
  );
  return \%files;
}

# The text of a tools/call answered through MCP::Server->handle.
sub call_text {
  my ( $app, $name, $args ) = @_;
  my $response = rpc( $app, rpc_request( 'tools/call', { name => $name, arguments => $args } ) );
  my $result   = ( $response // {} )->{result} // {};
  return ( $result, join "\n", map { $_->{text} // '' } @{ $result->{content} // [] } );
}

#### new brings protected types to their definition

subtest 'a missing protected type is created at new' => sub {
  my ( undef, undef, $dir ) = new_app();
  my $app = eval { protected_app( $dir, buch => buch_definition() ) };
  ok( $app, 'new succeeds' ) or return diag( 'error: '.$@ );
  ok( MCP::Data::Backend::YAML->new( dir => $dir )->load_type('buch'), 'the type is stored' );
  my $got = tool_ok( $app, 'type_get', { name => 'buch' } );
  is( ( ( ( $got->{type} // {} )->{fields} // {} )->{titel} // {} )->{type}, 'string', 'with its fields' );
  is( ( $got->{type} // {} )->{description}, 'Ein Buch', 'and its description' );
};

subtest 'a protected type with another definition is redefined at new' => sub {
  my ( $backend, $dir ) = store_with_buch(3);
  my $app = eval { protected_app( $dir, buch => buch_wider() ) };
  ok( $app, 'new succeeds: the records fit the wider definition' ) or return diag( 'error: '.$@ );
  my $got = tool_ok( $app, 'type_get', { name => 'buch' } );
  is( ( ( ( $got->{type} // {} )->{fields} // {} )->{jahr} // {} )->{type}, 'integer', 'type_get shows the new field' );
  my $stored = MCP::Data::Backend::YAML->new( dir => $dir )->load_type('buch');
  ok( $stored && $stored->to_definition->{fields}{jahr}, 'the stored definition has the new field' );
  my $query = tool_ok( $app, 'record_query', { type => 'buch' } );
  is( scalar @{ $query->{records} // [] }, 3, 'the records are still there' ) or diag( json_text($query) );
};

subtest 'protected records that do not fit: new dies with the reasons, nothing on disk changes' => sub {
  my ( $backend, $dir ) = store_with_buch(2);
  my $before = snapshot($dir);

  # aaa_neu is missing and sorts before buch: it must not be created either.
  my $err = eval {
    protected_app( $dir, aaa_neu => { %{ notiz_definition() }, name => 'aaa_neu' }, buch => buch_stricter() );
    1;
  } ? undef : $@;
  ok( blessed($err) && $err->isa('MCP::Data::Error'), 'new dies with an MCP::Data::Error' )
    or diag( defined $err ? 'got: '.$err : 'new did not die' );
  if ( blessed($err) && $err->isa('MCP::Data::Error') ) {
    is( $err->code, 'type_incompatible', 'code type_incompatible, as type_define gives it' );
    like( $err->message, qr/"buch"/, 'the message names the type' );
    my $details = $err->details // [];
    is_deeply( [ sort map { $_->{id} // '' } @$details ], [qw( 0001 0002 )], 'one detail per record' )
      or diag( 'details: '.json_text($details) );
    like( $_->{reason} // '', qr/isbn/, 'detail '.( $_->{id} // '?' ).': the reason names the field' ) for @$details;
    unlike( "$err".json_text($details), qr/\Q$dir\E/, 'no path of the store in the error' );
  }

  is_deeply( snapshot($dir), $before, 'every file under the store has the same bytes, no file added' );
};

subtest 'an identical protected type: new succeeds and leaves its file alone' => sub {
  my ( $backend, $dir ) = store_with_buch(1);
  my $file = path( $dir, 'buch', '_type.yaml' );
  my $past = time - 3600;
  utime $past, $past, "$file" or die 'cannot set mtime: '.$!;
  my $before = snapshot($dir);

  ok( eval { protected_app( $dir, buch => buch_definition() ); 1 }, 'new succeeds' ) or diag( 'error: '.$@ );
  is( $file->stat->mtime, $past, 'the type file was not written again (mtime unchanged)' );
  is_deeply( snapshot($dir), $before, 'every file under the store has the same bytes' );
};

# A subclass of the YAML backend that records, for each save_type, whether it
# ran inside with_write_lock, and can make the n-th save_type die, before or
# after it wrote.
{
  package MCP::Data::Test::Backend::Recording;
  use Moo;
  extends 'MCP::Data::Backend::YAML';
  has in_lock  => ( is => 'rw', default => 0 );
  has saves    => ( is => 'ro', default => sub { [] } );
  has die_on   => ( is => 'ro' );
  has die_when => ( is => 'ro', default => 'before' );
  around with_write_lock => sub {
    my ( $orig, $self, $code ) = @_;
    my $outer = $self->in_lock;
    $self->in_lock(1);
    my @ret = eval { $self->$orig($code) };
    my $err = $@;
    $self->in_lock($outer);
    die $err if $err;
    return wantarray ? @ret : $ret[0];
  };
  around save_type => sub {
    my ( $orig, $self, $type ) = @_;
    push @{ $self->saves }, [ $type->name, $self->in_lock ];
    my $fail = defined $self->die_on && @{ $self->saves } == $self->die_on;
    die "save_type failed on purpose\n" if $fail && $self->die_when eq 'before';
    $self->$orig($type);
    die "save_type failed on purpose\n" if $fail;
    return;
  };
}

subtest 'the start-up sync runs inside with_write_lock' => sub {
  my ( undef, $dir ) = store_with_buch(1);
  my $backend = MCP::Data::Test::Backend::Recording->new( dir => $dir );
  ok( eval {
    MCP::Data->new( backend => $backend, protected_types => { buch => buch_wider(), notiz => notiz_definition() } );
    1;
  }, 'new succeeds' ) or diag( 'error: '.$@ );
  my $saves = $backend->saves;
  is_deeply( [ sort map { $_->[0] } @$saves ], [qw( buch notiz )], 'save_type ran for buch and notiz' );
  ok( !grep( { !$_->[1] } @$saves ), 'every save_type ran inside with_write_lock' )
    or diag( 'saves [name, in lock]: '.json_text($saves) );
};

subtest 'a save_type that dies at start: new dies, everything is rolled back' => sub {
  for my $when (qw( before after )) {
    # aaa_neu is created, buch redefined, ccc_neu created; the 2nd save (buch) dies.
    my ( undef, $dir ) = store_with_buch(2);
    my $before  = snapshot($dir);
    my $backend = MCP::Data::Test::Backend::Recording->new( dir => $dir, die_on => 2, die_when => $when );
    my $died    = !eval {
      MCP::Data->new(
        backend         => $backend,
        protected_types => {
          aaa_neu => { %{ notiz_definition() }, name => 'aaa_neu' },
          buch    => buch_wider(),
          ccc_neu => { %{ notiz_definition() }, name => 'ccc_neu' },
        },
      );
      1;
    };
    ok( $died, 'dies '.$when.' writing: new dies' );
    is_deeply( snapshot($dir), $before, 'dies '.$when.' writing: every file and directory as before' )
      or diag( 'saves: '.json_text( $backend->saves ) );
  }
};

# The Recording backend, and the rollback itself can fail: delete_type of the
# named type dies, or its second save_type (the one that restores it) does.
{
  package MCP::Data::Test::Backend::RollbackFails;
  use Moo;
  extends 'MCP::Data::Test::Backend::Recording';
  has fail_delete_of => ( is => 'ro' );
  has fail_restore_of => ( is => 'ro' );
  has _saved_of => ( is => 'ro', default => sub { {} } );
  around delete_type => sub {
    my ( $orig, $self, $name ) = @_;
    die 'cannot delete '.$self->dir->child($name)." on purpose\n"
      if defined $self->fail_delete_of && $name eq $self->fail_delete_of;
    return $self->$orig($name);
  };
  around save_type => sub {
    my ( $orig, $self, $type ) = @_;
    die 'cannot restore '.$self->dir->child( $type->name )." on purpose\n"
      if defined $self->fail_restore_of && $type->name eq $self->fail_restore_of
      && ++$self->_saved_of->{ $type->name } > 1;
    return $self->$orig($type);
  };
}

subtest 'a rollback step that fails: the rest still runs and new dies with the original error' => sub {
  # aaa_neu is created, buch redefined, ccc_neu created; the 3rd save (ccc_neu)
  # dies after it wrote. The rollback runs ccc_neu, buch, aaa_neu.
  my %types = (
    aaa_neu => { %{ notiz_definition() }, name => 'aaa_neu' },
    buch    => buch_wider(),
    ccc_neu => { %{ notiz_definition() }, name => 'ccc_neu' },
  );
  for my $case (
    [ 'the first step (delete ccc_neu) fails', { fail_delete_of => 'ccc_neu' }, 'ccc_neu',
      sub {
        my ( $dir, $before ) = @_;
        ok( -d "$dir/ccc_neu", 'ccc_neu is still there' );
        ok( !-e "$dir/aaa_neu", 'aaa_neu is deleted' );
        is( path( $dir, 'buch', '_type.yaml' )->slurp_raw, $before->{'buch/_type.yaml'}, 'buch has its stored definition again' );
      } ],
    [ 'the middle step (restore buch) fails', { fail_restore_of => 'buch' }, 'buch',
      sub {
        my ( $dir, $before ) = @_;
        ok( !-e "$dir/ccc_neu", 'ccc_neu is deleted' );
        ok( !-e "$dir/aaa_neu", 'aaa_neu is deleted' );
        isnt( path( $dir, 'buch', '_type.yaml' )->slurp_raw, $before->{'buch/_type.yaml'}, 'buch could not be restored' );
      } ],
  ) {
    my ( $label, $fail, $failing_type, $check ) = @$case;
    my ( undef, $dir ) = store_with_buch(1);
    my $before  = snapshot($dir);
    my $backend = MCP::Data::Test::Backend::RollbackFails->new(
      dir => $dir, die_on => 3, die_when => 'after', %$fail,
    );
    my ( $stderr, $err ) = capture_stderr( sub {
      eval { MCP::Data->new( backend => $backend, protected_types => \%types ); 1 } ? undef : $@;
    } );
    is( $err, "save_type failed on purpose\n", $label.': new dies with the error of the failed save, unchanged' );
    like( $stderr, qr/rollback of protected type "\Q$failing_type\E" failed/, $label.': the failed step goes to stderr' );
    $check->( $dir, $before );
  }
};

subtest 'several protected types fail: code of the first by name, all messages, ids as type/id' => sub {
  my ( undef, $dir ) = store_with_buch(2);
  # aaa_kaputt sorts first and its stored definition cannot be read.
  path( $dir, 'aaa_kaputt', '_type.yaml' )->touchpath->spew_utf8("name: [nicht zu\n  : :\n");
  my $before = snapshot($dir);

  my $err = eval {
    protected_app( $dir, aaa_kaputt => { %{ notiz_definition() }, name => 'aaa_kaputt' }, buch => buch_stricter() );
    1;
  } ? undef : $@;
  ok( blessed($err) && $err->isa('MCP::Data::Error'), 'new dies with an MCP::Data::Error' )
    or return diag( defined $err ? 'got: '.$err : 'new did not die' );
  is( $err->code, 'unreadable_type', 'the code of aaa_kaputt, the first by name' );
  my @parts = split /; /, $err->message;
  ok( @parts >= 2, 'the messages are joined with "; "' ) or diag( 'message: '.$err->message );
  unlike( $parts[0] // '', qr/"buch"/, 'the message of aaa_kaputt comes first' );
  like( $parts[-1] // '', qr/"buch"/, 'the message of buch comes after it' );
  my @ids = sort grep { defined } map { $_->{id} } @{ $err->details // [] };
  is_deeply( [ grep { m{\Abuch/} } @ids ], [qw( buch/0001 buch/0002 )], 'the records of buch as buch/0001, buch/0002' )
    or diag( 'details: '.json_text( $err->details ) );
  ok( !grep( { !m{/} } @ids ), 'every record id carries its type' ) or diag( 'ids: '.join( ', ', @ids ) );
  unlike( "$err".json_text( $err->details ), qr/\Q$dir\E/, 'no path of the store in the error' );
  is_deeply( snapshot($dir), $before, 'nothing on disk changed' );
};

subtest 'protected_types of a wrong shape: new is invalid_argument with the field paths' => sub {
  my @cases = (
    [ 'an array',                  [ buch_definition() ],                   ['protected_types'] ],
    [ 'a string',                  'buch',                                  ['protected_types'] ],
    [ 'undef',                     undef,                                   ['protected_types'] ],
    [ 'a definition that is text', { buch => 'string' },                    ['protected_types.buch'] ],
    [ 'a definition that is a list', { buch => [] },                        ['protected_types.buch'] ],
    [ 'name differs from the key', { buch => { %{ buch_definition() }, name => 'heft' } }, ['protected_types.buch.name'] ],
    [ 'a wrong field type',
      { buch => { name => 'buch', fields => { titel => { type => 'zahl' } } } },
      ['protected_types.buch.fields.titel'] ],
    [ 'a bad type name',           { 'Buch' => { fields => { titel => { type => 'string' } } } }, ['protected_types.Buch'] ],
  );
  for my $case (@cases) {
    my ( $label, $types, $fields ) = @$case;
    my $dir = tempdir( CLEANUP => 1 );
    my $err = eval {
      MCP::Data->new( backend => MCP::Data::Backend::YAML->new( dir => $dir ), protected_types => $types );
      1;
    } ? undef : $@;
    ok( blessed($err) && $err->isa('MCP::Data::Error'), $label.': new dies with an MCP::Data::Error' )
      or diag( defined $err ? 'got: '.$err : 'new did not die' );
    next unless blessed($err) && $err->isa('MCP::Data::Error');
    is( $err->code, 'invalid_argument', $label.': code invalid_argument' );
    is_deeply( [ map { $_->{field} } @{ $err->details // [] } ], $fields, $label.': field '.join( ', ', @$fields ) )
      or diag( 'details: '.json_text( $err->details ) );
    is_deeply( snapshot($dir), {}, $label.': nothing written' );
  }
};

#### Protected types afterwards

subtest 'type_define / type_delete on a protected type are type_protected' => sub {
  my ( $backend, $dir ) = store_with_buch(0);
  my $app = protected_app( $dir, buch => buch_definition() );
  tool_error( $app, 'type_define', buch_wider(), 'type_protected', 'type_define of the protected type' );
  tool_error( $app, 'type_delete', { name => 'buch' }, 'type_protected', 'type_delete of the protected type (no records)' );
  my $got = tool_ok( $app, 'type_get', { name => 'buch' } );
  ok( !exists( ( ( $got->{type} // {} )->{fields} // {} )->{jahr} ), 'the definition is unchanged' );
  ok( -d "$dir/buch", 'the type directory is still there' );
};

subtest 'type_protected: the isError text through tools/call' => sub {
  my ( $backend, $dir ) = store_with_buch(0);
  my $app = protected_app( $dir, buch => buch_definition() );
  for my $case ( [ type_define => buch_wider() ], [ type_delete => { name => 'buch' } ] ) {
    my ( $name, $args ) = @$case;
    my ( $result, $text ) = call_text( $app, $name, $args );
    ok( $result->{isError}, $name.': isError is true' ) or diag( 'got: '.json_text($result) );
    like( $text, qr/\Atype_protected: \S/, $name.': text starts with "type_protected: "' )
      or diag( 'text: '.$text );
    like( $text, qr/buch/, $name.': the text names the type' );
    unlike( $text, qr/\Q$dir\E/, $name.': no path of the store in the text' );
  }
};

subtest 'records of a protected type stay writable' => sub {
  my ( $backend, $dir ) = store_with_buch(0);
  my $app     = protected_app( $dir, buch => buch_definition() );
  my $created = tool_ok( $app, 'record_create', { type => 'buch', data => { titel => 'Momo' } } );
  my $id      = ( $created->{record} // {} )->{id};
  ok( defined $id, 'record_create gives an id' );
  tool_ok( $app, 'record_update', { type => 'buch', id => $id, data => { titel => 'Momo (neu)' } } );
  tool_ok( $app, 'record_delete', { type => 'buch', id => $id } );
};

subtest 'other types: still definable and deletable while the schema is open' => sub {
  my ( $backend, $dir ) = store_with_buch(0);
  my $app = protected_app( $dir, buch => buch_definition() );
  tool_ok( $app, 'type_define', notiz_definition(), 'type_define of another type' );
  my $wider = notiz_definition();
  $wider->{fields}{datum} = { type => 'date' };
  tool_ok( $app, 'type_define', $wider, 'type_define redefines the other type' );
  tool_ok( $app, 'type_delete', { name => 'notiz' }, 'type_delete of the other type' );
};

subtest 'type_list and type_get: protected => true only for protected types' => sub {
  my ( $backend, $dir ) = store_with_buch(0);
  my $app = protected_app( $dir, buch => buch_definition() );
  tool_ok( $app, 'type_define', notiz_definition() );

  my $list  = tool_ok( $app, 'type_list', {} );
  my %entry = map { $_->{name} => $_ } @{ $list->{types} // [] };
  ok( is_bool( ( $entry{buch} // {} )->{protected} ) && $entry{buch}{protected}, 'type_list: buch has protected => JSON true' )
    or diag( 'got: '.json_text( $entry{buch} ) );
  ok( $entry{notiz} && !exists $entry{notiz}{protected}, 'type_list: notiz has no protected key' )
    or diag( 'got: '.json_text( $entry{notiz} ) );

  my $buch = tool_ok( $app, 'type_get', { name => 'buch' } );
  ok( is_bool( ( $buch->{type} // {} )->{protected} ) && $buch->{type}{protected}, 'type_get buch: protected => JSON true' )
    or diag( 'got: '.json_text($buch) );
  my $notiz = tool_ok( $app, 'type_get', { name => 'notiz' } );
  ok( !exists( ( $notiz->{type} // {} )->{protected} ), 'type_get notiz: no protected key' )
    or diag( 'got: '.json_text($notiz) );

  my ( $open ) = new_app();
  tool_ok( $open, 'type_define', notiz_definition() );
  my $plain_list = tool_ok( $open, 'type_list', {} );
  ok( !grep( { exists $_->{protected} } @{ $plain_list->{types} // [] } ), 'without protected_types: no protected key' );
};

subtest 'is_protected' => sub {
  my ( $backend, $dir ) = store_with_buch(0);
  my $app = protected_app( $dir, buch => buch_definition() );
  can_ok( $app, 'is_protected' ) or return;
  tool_ok( $app, 'type_define', notiz_definition() );
  ok( $app->is_protected('buch'),        'buch is protected' );
  ok( !$app->is_protected('notiz'),      'notiz is not' );
  ok( !$app->is_protected('gibtsnicht'), 'an unknown type is not' );

  my ( $open ) = new_app();
  ok( !$open->is_protected('buch'), 'without protected_types nothing is protected' );
};

done_testing;
