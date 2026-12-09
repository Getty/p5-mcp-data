use strict;
use warnings;
use Test::More;
use Carp qw( confess );
use Path::Tiny;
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

subtest 'engine name check is anchored at both ends' => sub {
  for my $case (
    [ 'OpenAI/../Foo', 'OpenAI/../Foo' ],
    [ 'OpenAI\n',      "OpenAI\n" ],
    [ 'a reference',   [] ],
  ) {
    my ( $label, $name ) = @$case;
    my @loaded_before = sort keys %INC;
    my $err = error_of { MCP::Data::Embedder->from_options( engine => $name ) };
    is code_of($err), 'invalid_argument', $label.': invalid_argument';
    my $message = blessed $err ? $err->message : '';
    like $message, qr/engine name must match/, $label.': refused as an invalid name'
      or diag $message;
    is_deeply [ sort keys %INC ], \@loaded_before, $label.': nothing loaded';
  }
};

subtest 'engine not installed: short message, no @INC' => sub {
  my $err = error_of { MCP::Data::Embedder->from_options( engine => 'GibtEsNicht' ) };
  is code_of($err), 'invalid_argument', 'invalid_argument';
  my $message = blessed $err ? $err->message : '';
  is $message, 'no Langertha engine "GibtEsNicht" installed', 'exact message';
  unlike $message, qr/\@INC/, 'no @INC';
  unlike $message, qr{/}, 'no path';
};

subtest 'engine needs a missing module: message names it, no @INC list' => sub {
  # A Langertha engine that exists but uses a module that does not.
  my $lib = Path::Tiny->tempdir;
  path( $lib, 'Langertha', 'Engine', 'BrauchtModul.pm' )->touchpath->spew_utf8(
    "package Langertha::Engine::BrauchtModul;\nuse Local::Fehlt::Modul;\n1;\n",
  );
  local @INC = ( "$lib", @INC );
  my $err = error_of { MCP::Data::Embedder->from_options( engine => 'BrauchtModul' ) };
  is code_of($err), 'invalid_argument', 'invalid_argument';
  my $message = blessed $err ? $err->message : '';
  like $message, qr/Local::Fehlt::Modul/, 'message names the missing module' or diag $message;
  unlike $message, qr/no Langertha engine/, 'not reported as a missing engine';
  unlike $message, qr/\(\@INC (?:contains|entries checked)/, 'no @INC list';
  unlike $message, qr/ at \S+ line \d+/, 'no "at FILE line N"';
  # Absolute entries only: a relative one such as "." (PERL_USE_UNSAFE_INC=1
  # under "make test") is a substring of any sentence that ends in a dot.
  my @dirs = grep { !ref && length && path($_)->is_absolute } @INC;
  ok scalar(@dirs), 'there are absolute @INC directories to look for';
  is_deeply [ grep { index( $message, $_ ) >= 0 } @dirs ], [], 'no @INC directory in the message';
};

subtest 'error text keeps " at " inside the message, cuts only "at FILE line N"' => sub {
  my $err = error_of {
    embedder_returning(
      sub { die "request failed at host api.example: 401 at /x/HTTP.pm line 88.\n" },
    )->embed('x');
  };
  is code_of($err), 'embedding_failed', 'embedding_failed';
  is blessed $err ? $err->message : '', 'embedding failed: request failed at host api.example: 401',
    'status code kept, file path cut';
};

#### error text: no path ever #################################################
# The engines below live in files under a temporary directory, so every
# "at FILE line N" Perl adds carries a real absolute path.

sub engine_in {
  my ( $dir, $package, $code ) = @_;
  ( my $file = $package.'.pm' ) =~ s{::}{/}g;
  path( $dir, $file )->touchpath->spew_utf8($code);
  local @INC = ( "$dir", @INC );
  require $file;
  return $package->new;
}

sub path_free_ok {
  my ( $message, $dir, $label ) = @_;
  unlike $message, qr{/}, $label.': no "/"';
  unlike $message, qr/line \d/, $label.': no "line N"';
  my @parts = grep { length >= 3 } split m{/| at }, "$dir";
  is_deeply [ grep { index( $message, $_ ) >= 0 } @parts ], [], $label.': no part of the path';
}

subtest 'nested croak: both "at FILE line N" cut' => sub {
  my $dir = Path::Tiny->tempdir;
  my $engine = engine_in( $dir, 'Local::Nested::Engine', <<'PERL' );
package Local::Nested::Client;
use Carp qw( croak );
sub _connect { die 'connection refused' }
sub request {
  my $in = eval { _connect(); 1 } ? '' : $@;
  chomp $in;
  croak 'embedding request failed: '.$in;
}
package Local::Nested::Engine;
sub new { bless {}, shift }
sub embedding_model { 'nested-1' }
sub simple_embedding { Local::Nested::Client->request }
1;
PERL
  my $raw = error_of { $engine->simple_embedding('x') };
  like $raw, qr{\A\Qembedding request failed: connection refused at \E/.+ line \d+\. at /.+ line \d+\.$},
    'fixture: the engine error carries two "at FILE line N"' or diag $raw;

  my $err = error_of { MCP::Data::Embedder->new( engine => $engine )->embed('x') };
  is code_of($err), 'embedding_failed', 'embedding_failed';
  my $message = blessed $err ? $err->message : '';
  is $message, 'embedding failed: embedding request failed: connection refused', 'exact message';
  path_free_ok( $message, $dir, 'nested croak' );
};

subtest 'path containing " at ": no part of it in the message' => sub {
  my $dir = path( Path::Tiny->tempdir, 'look at me' );
  my $engine = engine_in( $dir, 'Local::AtPath::Engine', <<'PERL' );
package Local::AtPath::Engine;
sub new { bless {}, shift }
sub embedding_model { 'at-1' }
sub simple_embedding { die 'connection refused' }
1;
PERL
  my $raw = error_of { $engine->simple_embedding('x') };
  like $raw, qr{ at /.+/look at me/.+ line \d+\.$}, 'fixture: the path has " at " in it' or diag $raw;

  my $err = error_of { MCP::Data::Embedder->new( engine => $engine )->embed('x') };
  is code_of($err), 'embedding_failed', 'embedding_failed';
  my $message = blessed $err ? $err->message : '';
  is $message, 'embedding failed: connection refused', 'exact message';
  path_free_ok( $message, $dir, 'path with " at "' );
};

subtest 'Moo "at reader X (defined at FILE line N) line N" cut whole' => sub {
  my $err = error_of {
    embedder_returning( sub {
      die 'Langertha::Engine::OpenAI requires LANGERTHA_OPENAI_API_KEY or api_key set'
        .' at reader Langertha::Engine::OpenAIBase::api_key (defined at /x/Y.pm line 12) line 30.'."\n";
    } )->embed('x');
  };
  is code_of($err), 'embedding_failed', 'embedding_failed';
  is blessed $err ? $err->message : '',
    'embedding failed: Langertha::Engine::OpenAI requires LANGERTHA_OPENAI_API_KEY or api_key set',
    'nothing after "set"';
};

subtest 'every location form cut, text between locations kept' => sub {
  my %case = (
    'drive letter, no .pm'          => [ "boom at C:\\x\\run line 3.\n", 'boom' ],
    '(eval N)'                      => [ "boom at (eval 12) line 1.\n",  'boom' ],
    'two Moo forms in one line'     => [
      'a at reader C::d (defined at /p/Q.pm line 3) line 4.'
        .' b at reader E::f (defined at /p/R.pm line 5) line 6.'."\n",
      'a b',
    ],
    'text between two locations'    => [
      "inner at /a/I.pm line 1. outer at /b/O.pm line 2.\n", 'inner outer',
    ],
  );
  for my $label ( sort keys %case ) {
    my ( $raw, $want ) = @{ $case{$label} };
    my $err = error_of { embedder_returning( sub { die $raw } )->embed('x') };
    is code_of($err), 'embedding_failed', $label.': embedding_failed';
    is blessed $err ? $err->message : '', 'embedding failed: '.$want, $label.': exact message';
  }
};

done_testing;
