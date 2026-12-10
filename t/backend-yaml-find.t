use strict;
use warnings;
use Test::More;
use JSON::MaybeXS qw( JSON );
use Path::Tiny qw( tempdir );

use MCP::Data::Backend::YAML;
use MCP::Data::Filter;
use MCP::Data::Type;

my $type = MCP::Data::Type->from_definition( {
  name   => 'kontakt',
  fields => {
    name  => { type => 'string', required => JSON->true },
    alter => { type => 'integer' },
  },
} );

my $tmp     = tempdir();
my $dir     = $tmp->child('data');
my $backend = MCP::Data::Backend::YAML->new( dir => $dir->stringify );
$backend->save_type($type);
$backend->create_record( 'kontakt', '0001', { name => 'Ada',     alter => 36 } );
$backend->create_record( 'kontakt', '0002', { name => 'Charles', alter => 79 } );

my $kdir = $dir->child('kontakt');
$kdir->child('kaputt.yaml')->spew_utf8("name: [nicht zu\n  : :\n");
$kdir->child('falsch.yaml')->spew_utf8("name: Falsch\nalter: abc\n");
$kdir->child('hand.yaml')->spew_utf8("name: Hand\nalter: '5'\n");
# k20: a .yaml file whose name is no valid record id is no record, but a warning
$kdir->child('Foo.yaml')->spew_utf8("name: Foo\n");
# not records: must appear neither in records nor in warnings
$kdir->child('notiz.txt')->spew("nur eine Notiz\n");
$kdir->child('_index.yaml')->spew_utf8("model: x\ndimensions: 1\nrecords: {}\n");

sub ids { [ map { $_->{id} } @{ $_[0] } ] }

subtest 'unreadable and invalid files become warnings' => sub {
  my $res = $backend->find_records( $type, undef );
  is_deeply( ids( $res->{records} ), [ qw( 0001 0002 hand ) ], 'the valid records come, sorted by id' );
  is( $res->{total}, 3, 'total counts only the valid records' );

  my %warn = map { $_->{id} => $_->{reason} } @{ $res->{warnings} || [] };
  is_deeply( [ sort keys %warn ], [ qw( Foo falsch kaputt ) ], 'warnings name exactly the three bad files by id' );
  ok( length( $warn{kaputt} // '' ), 'the broken file has a reason' );
  is( $warn{Foo}, 'file name is not a valid record id', 'the misnamed file has its fixed reason' );
  like( $warn{falsch} // '', qr/alter/, 'the reason for the wrong field type names the field' );
  unlike( join( ' ', values %warn ), qr/\Q$tmp\E/, 'no reason contains the path of the data directory' );
};

subtest 'records come normalized' => sub {
  my $res  = $backend->find_records( $type, MCP::Data::Filter->build( $type, { filter => { id => 'hand' } } ) );
  my $json = JSON::MaybeXS->new( canonical => 1, convert_blessed => 1 );
  is( $json->encode( $res->{records} ), $json->encode( [ { id => 'hand', data => { name => 'Hand', alter => 5 } } ] ),
    'alter "5" from a hand-written file comes as the number 5' );
};

subtest 'a filter applies to the valid records only' => sub {
  my $res = $backend->find_records( $type, MCP::Data::Filter->build( $type, { filter => { alter => { gt => 10 } } } ) );
  is_deeply( ids( $res->{records} ), [ qw( 0001 0002 ) ], 'gt filter' );
  is( $res->{total}, 2, 'gt filter: total' );
  is_deeply( [ sort map { $_->{id} } @{ $res->{warnings} } ], [ qw( Foo falsch kaputt ) ], 'gt filter: still all three warnings' );
};

subtest 'a file changed by hand counts on the next call' => sub {
  $kdir->child('0001.yaml')->spew_utf8("name: Ada King\nalter: 37\n");
  my $res = $backend->find_records( $type, MCP::Data::Filter->build( $type, { filter => { id => '0001' } } ) );
  is( $res->{records}[0]{data}{name}, 'Ada King', 'the changed name comes' );

  $kdir->child('kaputt.yaml')->spew_utf8("name: Repariert\n");
  $res = $backend->find_records( $type, undef );
  is_deeply( ids( $res->{records} ), [ qw( 0001 0002 hand kaputt ) ], 'a repaired file comes as a record' );
  is_deeply( [ sort map { $_->{id} } @{ $res->{warnings} } ], [ qw( Foo falsch ) ], 'and leaves the warnings' );
};

# k35: YAML::PP quotes the broken line of the file; a path-like word in it
# becomes "[path]" in the warning, as in every foreign error text.
subtest 'a path in the broken YAML line is no path in the warning' => sub {
  my $pdir = tempdir()->child('data');
  my $pb   = MCP::Data::Backend::YAML->new( dir => $pdir->stringify );
  $pb->save_type($type);
  $pdir->child( 'kontakt', 'kaputt.yaml' )->spew_utf8("name: x\n  bad: /QZ/secret.key\n");
  my $res    = $pb->find_records( $type, undef );
  my ($warn) = grep { $_->{id} eq 'kaputt' } @{ $res->{warnings} || [] };
  my $reason = $warn ? $warn->{reason} : '';
  like( $reason, qr/\Arecord "kaputt" is not valid YAML: /, 'the broken file has its YAML reason' ) or diag $reason;
  like( $reason, qr/\[path\]/, 'the path in the quoted line is [path]' ) or diag $reason;
  unlike( $reason, qr{/|QZ|secret}, 'no part of the path' ) or diag $reason;
};

done_testing;
