use strict;
use warnings;
use Test::More;
use Carp qw( confess );
use Scalar::Util qw( blessed );

use MCP::Data::Embedder;

#### Stand-in engine ##########################################################
# Speaks the two methods of Langertha::Role::Embedding that MCP::Data::Embedder
# uses, so this test never loads Langertha.

{
  package Local::Engine;
  sub new { my ( $class, %arg ) = @_; return bless { texts => [], %arg }, $class }
  sub embedding_model { $_[0]{model} }
  sub texts { $_[0]{texts} }
  sub simple_embedding {
    my ( $self, $text ) = @_;
    push @{ $self->{texts} }, $text;
    return $self->{result}->($text);
  }
}

sub error_of(&) {
  my ( $code ) = @_;
  return undef if eval { $code->(); 1 };
  return $@;
}

sub code_of {
  my ( $err ) = @_;
  return 'lived' unless defined $err;
  return blessed $err && $err->isa('MCP::Data::Error')
    ? $err->code
    : 'not an MCP::Data::Error: '.$err;
}

sub embedder_returning {
  my ( $result ) = @_;
  return MCP::Data::Embedder->new(
    engine => Local::Engine->new( result => $result, model => 'm1' ),
  );
}

#### embed #####################################################################

subtest 'embed returns the engine vector' => sub {
  my $engine = Local::Engine->new( result => sub { [ 0.1, -0.2, 3 ] }, model => 'm1' );
  my $embedder = MCP::Data::Embedder->new( engine => $engine );
  is_deeply $embedder->embed('x'), [ 0.1, -0.2, 3 ], 'vector from simple_embedding';
  is_deeply $engine->texts, ['x'], 'engine got the text';
};

subtest 'engine dies -> embedding_failed' => sub {
  my $embedder = embedder_returning( sub { die "connection refused\n" } );
  is code_of( error_of { $embedder->embed('x') } ), 'embedding_failed';
};

my @not_a_vector = (
  [ 'text',           sub { 'text' } ],
  [ 'empty list',     sub { [] } ],
  [ 'list of text',   sub { ['a'] } ],
  [ 'number, text',   sub { [ 0.5, 'a' ] } ],
  [ 'undef',          sub { undef } ],
  [ 'hash',           sub { { a => 1 } } ],
);
for my $case (@not_a_vector) {
  my ( $label, $result ) = @$case;
  my $embedder = embedder_returning($result);
  is code_of( error_of { $embedder->embed('x') } ), 'embedding_failed',
    'engine returns '.$label.' -> embedding_failed';
}

subtest 'error text: first line, no file path' => sub {
  my $err = error_of {
    embedder_returning( sub { die "boom at /home/secret/Foo.pm line 3.\n" } )->embed('x');
  };
  is code_of($err), 'embedding_failed', 'embedding_failed';
  is blessed $err ? $err->message : '', 'embedding failed: boom', '"at FILE line N." stripped';

  $err = error_of {
    embedder_returning( sub { confess('boom') } )->embed('x');
  };
  is code_of($err), 'embedding_failed', 'confess -> embedding_failed';
  my $message = blessed $err ? $err->message : '';
  is $message, 'embedding failed: boom', 'only the first line of a stack trace'
    or diag $message;
  unlike $message, qr/\n/, 'message is one line';
};

my @not_finite = (
  [ 'Inf',  sub { [ 9**9**9 ] } ],
  [ '-Inf', sub { [ -9**9**9 ] } ],
  [ 'nan',  sub { ['nan'] } ],
);
for my $case (@not_finite) {
  my ( $label, $result ) = @$case;
  my $embedder = embedder_returning($result);
  is code_of( error_of { $embedder->embed('x') } ), 'embedding_failed',
    'engine returns '.$label.' -> embedding_failed';
}

#### model #####################################################################

is( MCP::Data::Embedder->new(
  engine => Local::Engine->new( result => sub { [1] }, model => 'm1' ),
)->model, 'm1', 'model from embedding_model' );

{
  my $model = MCP::Data::Embedder->new(
    engine => Local::Engine->new( result => sub { [1] }, model => undef ),
  )->model;
  ok defined $model, 'model defined when the engine has none';
  is $model, '', 'model is empty text when the engine has none';
}

ok !( grep { m{^Langertha(/|\.pm$)} } keys %INC ),
  'Langertha not loaded by new, embed or model';

#### from_options ##############################################################

is code_of( error_of { MCP::Data::Embedder->from_options( engine => '../Evil' ) } ),
  'invalid_argument', 'engine name ../Evil -> invalid_argument';

{
  my $err = error_of { MCP::Data::Embedder->from_options( engine => 'GibtEsNicht' ) };
  is code_of($err), 'invalid_argument', 'unknown engine -> invalid_argument';
  like blessed $err ? $err->message : '', qr/GibtEsNicht/, 'message names the engine';
}

subtest 'engine name with a path is refused before any require' => sub {
  my $err = error_of { MCP::Data::Embedder->from_options( engine => '../Role/Embedding' ) };
  is code_of($err), 'invalid_argument', 'invalid_argument';
  my $message = blessed $err ? $err->message : '';
  like $message, qr/engine name must match/, 'message says the name is invalid' or diag $message;
  unlike $message, qr/cannot embed|not found|not a Langertha engine/,
    'not refused as a missing or non-embedding engine';
  is_deeply blessed $err ? $err->details : undef,
    [ { field => 'engine', reason => 'not a valid engine name' } ], 'details name the field';
  ok !exists $INC{'Langertha/Engine/../Role/Embedding.pm'}, 'no file loaded through the name';
};

done_testing;
