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

#### error text: relative locations, kept text (k25) ##########################

subtest 'relative locations and other location forms cut, plain text kept' => sub {
  my %case = (
    'relative, no ending'           => [ "boom at bin/mcp-data line 3.\n",  'boom' ],
    './x'                           => [ "boom at ./x line 3.\n",           'boom' ],
    '../x/script'                   => [ "boom at ../x/script line 3.\n",   'boom' ],
    '.pmc ending'                   => [ "boom at x/Foo.pmc line 3.\n",     'boom' ],
    'message starts with a location' => [ "at /only.pm line 1.\n",          'unknown error' ],
    'empty first line'              => [ "\n",                              'unknown error' ],
    'folder name with " line N"'    => [ "boom at /tmp/x line 5 y/Foo.pm line 7.\n", 'boom' ],
    'folder " line N", text after'  => [
      "boom at /QZ/x line 5 y/Foo.pm line 7 during global destruction.\n", 'boom',
    ],
    'bare Foo.pmc'                  => [ "boom at Foo.pmc line 3.\n",       'boom' ],
    'at host: kept whole'           => [
      "unauthorized at host api.example: 401\n", 'unauthorized at host api.example: 401',
    ],
    'look at the docs: kept'        => [ "look at the docs\n", 'look at the docs' ],
  );
  for my $label ( sort keys %case ) {
    my ( $raw, $want ) = @{ $case{$label} };
    my $err = error_of { embedder_returning( sub { die $raw } )->embed('x') };
    is code_of($err), 'embedding_failed', $label.': embedding_failed';
    is blessed $err ? $err->message : '', 'embedding failed: '.$want, $label.': exact message';
  }
};

#### error text: very long first line (k25) ###################################
# The first line is cut to 2000 characters before any location is looked for,
# so a line of hundreds of KB costs no more than one of 2000 characters.

my $prefix = 'embedding failed: ';

# The error of embed($text) on an engine that dies with $raw, or the plain
# text "timed out after 30 s" (no MCP::Data::Error, so code_of fails) when the
# hang guard fires. No wall-clock limit is asserted: 30 s only stops a hang.
sub error_guarded {
  my ( $raw ) = @_;
  my $timed_out = 0;
  local $SIG{ALRM} = sub { $timed_out = 1; die "timed out\n" };
  alarm 30;
  my $err = error_of { embedder_returning( sub { die $raw } )->embed('x') };
  alarm 0;
  return $timed_out ? 'timed out after 30 s' : $err;
}

subtest 'long first line, " at /a" without " line N": only the text before it' => sub {
  # " at /a" looks like the start of a location but no " line N" ever follows;
  # from the first such " at " to the end everything goes.
  my $raw = ( 'x at /a line x' x 30_000 )."\n";
  ok length $raw > 400_000, 'fixture: first line over 400 KB';
  my $err = error_guarded($raw);
  is code_of($err), 'embedding_failed', 'embedding_failed, no hang';
  my $message = blessed $err ? $err->message : '';
  ok $message eq $prefix.'x', 'only the text before the first " at /"'
    or diag 'got '.length($message).' characters: '.substr( $message, 0, 60 ).'...';
};

subtest 'long first line ending in a location: cut, no path' => sub {
  # words, not one long word: the word the cut breaks off is dropped (k45)
  my $raw = ( 'x ' x 200_000 )." at /home/secret/Foo.pm line 3.\n";
  my $err = error_of { embedder_returning( sub { die $raw } )->embed('x') };
  is code_of($err), 'embedding_failed', 'embedding_failed';
  my $message = blessed $err ? $err->message : '';
  ok length $message <= length($prefix) + 2000, 'message at most prefix + 2000 characters'
    or diag length $message;
  like $message, qr/\A\Q$prefix\E(?:x )*x\z/, 'only the x are left';
  unlike $message, qr{/}, 'no "/"';
  unlike $message, qr/secret/, 'no part of the path';
};

# Not in the card's decisions, added by the test writer: cutting the line at
# 2000 characters must not leave the start of a location behind (" at /home/se"
# has no " line N" left to be recognised by). Every cut point through the
# location is tried, also through folder names that hold " line N" (k25
# review 1). An alarm firing fails the case (code_of of a plain text).
subtest 'cut at 2000 characters through a location leaves no part of its path' => sub {
  for my $location (
    ' at /home/secret/Foo.pm line 3.',
    ' at /a line 5 b/F.pm line 3.',
    ' at /QZ/my line notes/QZFoo.pm line 3.',
  ) {
    for my $lead ( 2000 - length($location) .. 1999 ) {
      my $raw = ( 'y' x $lead ).$location." more text\n";
      my $label = '"'.$location.'" cut after '.( 2000 - $lead ).' characters';
      my $err = error_guarded($raw);
      is code_of($err), 'embedding_failed', $label.': embedding_failed, no hang';
      # the run of y holds no path; shortened, a failure shows only the rest
      my $message = ( blessed $err ? $err->message : '' ) =~ s/y{10,}/y.../r;
      unlike $message, qr{[/\\]}, $label.': no "/" or "\"';
      unlike $message, qr/QZ|secret/, $label.': no part of the path';
    }
  }
};

subtest 'cut inside the line N of a folder named like "x line 5": no path' => sub {
  my $raw = ( 'y' x 1968 )." at /QZ/x line 5 QZ/Foo.pm line 7.\n";
  my $err = error_of { embedder_returning( sub { die $raw } )->embed('x') };
  is code_of($err), 'embedding_failed', 'embedding_failed';
  my $message = ( blessed $err ? $err->message : '' ) =~ s/y{10,}/y.../r;
  unlike $message, qr{[/\\]}, 'no "/" or "\"';
  unlike $message, qr/QZ/, 'no part of the path';
};

subtest '@INC list: cut through it, or with ")" in a directory: no path' => sub {
  my $missing = q{Can't locate X.pm in @INC (you may need to install the X module)};
  my %case = (
    'list cut at 2000 characters' => $missing.' (@INC entries checked: '
      .join( ' ', map { '/QZ/lib'.$_ } 1 .. 400 ).') at /QZ/E.pm line 3.'."\n",
    'directory with ")"'          => $missing
      .' (@INC contains: /QZ/a(1)/lib /QZ/b) at /QZ/c/E.pm line 3.'."\n",
  );
  my $raw_cut = $case{'list cut at 2000 characters'};
  ok length $raw_cut > 3000 && index( $raw_cut, '(@INC' ) < 2000
    && index( $raw_cut, ') at ' ) > 2000, 'fixture: the cut at 2000 lands inside the list';
  for my $label ( sort keys %case ) {
    my $err = error_of { embedder_returning( sub { die $case{$label} } )->embed('x') };
    is code_of($err), 'embedding_failed', $label.': embedding_failed';
    my $message = blessed $err ? $err->message : '';
    unlike $message, qr{[/\\]}, $label.': no "/" or "\"' or diag $message;
    unlike $message, qr/QZ/, $label.': no part of a directory';
  }
};

#### error text: locations without "/" first, "line 3.5/", kept text (k27) ####

subtest 'location kinds and kept text: exact message' => sub {
  my %case = (
    # the safety net also takes a relative location with no end left
    'relative, folder " line N", global destruction' => [
      "boom at QZ/x line 5 QZ/F.pm line 7 during global destruction.\n", 'boom',
    ],
    # "line 3.5/lib" is no end: a folder name goes on after the dot
    '"line 3.5/" inside the path'  => [ "boom at /opt/app line 3.5/lib/F.pm line 7.\n", 'boom' ],
    'text after the location kept' => [ "boom at /QZ/F.pm line 3, <\$fh> line 3.\n", 'boom, <$fh> line 3.' ],
    'text between two locations'   => [
      "boom at /QZ/a line 3. Then more at /QZ/x line 4.\n", 'boom Then more',
    ],
    # every location goes in the main pass, so text after the second stays
    'text after the second location kept' => [
      "boom at /QZ/a line 3. Then more at /QZ/F.pm line 4, <\$fh> line 3.\n",
      'boom Then more, <$fh> line 3.',
    ],
  );
  for my $label ( sort keys %case ) {
    my ( $raw, $want ) = @{ $case{$label} };
    my $err = error_of { embedder_returning( sub { die $raw } )->embed('x') };
    is code_of($err), 'embedding_failed', $label.': embedding_failed';
    is blessed $err ? $err->message : '', 'embedding failed: '.$want, $label.': exact message';
  }
};

subtest 'cut at 2000 characters through a location not starting with "/": no path' => sub {
  for my $location (
    ' at ../x/script line 3.',
    ' at bin/mcp-data line 3.',
    ' at C:\\x\\run line 3.',
    ' at (eval 12)[/x/Foo.pm:5] line 3.',
  ) {
    for my $lead ( 2000 - length($location) .. 1999 ) {
      my $raw = ( 'y' x $lead ).$location." more text\n";
      my $label = '"'.$location.'" cut after '.( 2000 - $lead ).' characters';
      my $err = error_guarded($raw);
      is code_of($err), 'embedding_failed', $label.': embedding_failed, no hang';
      my $message = ( blessed $err ? $err->message : '' ) =~ s/y{10,}/y.../r;
      unlike $message, qr{[/\\]}, $label.': no "/" or "\"';
    }
  }
};

#### error text: paths inside the message text (k35) #########################
# After the locations are gone, every path-like word left becomes "[path]":
# a word starting with "/", "~/", "./", "../", "X:\", "X:/" or "\\", or with a
# "/" or "\" between word characters. http:// and https:// URLs stay whole;
# punctuation around the path stays.

subtest 'path-like words in the message become [path]: exact message' => sub {
  my %case = (
    'absolute path before ":"'   => [
      "cannot open /home/me/secret.key: No such file\n", 'cannot open [path]: No such file',
    ],
    'quoted absolute path'       => [
      qq{cannot open "/x/y": No such file\n}, 'cannot open "[path]": No such file',
    ],
    '../ and drive with "\\"'    => [
      "bad ../etc/passwd and C:\\Users\\me\\k.txt\n", 'bad [path] and [path]',
    ],
    'relative, "/" between words' => [
      "failed in lib/Foo/Bar.pm somewhere\n", 'failed in [path] somewhere',
    ],
    '~/ and ./'                  => [ "no ~/QZ/k.txt or ./QZ/run here\n", 'no [path] or [path] here' ],
    'drive with "/"'             => [ "read D:/QZ/data failed\n",           'read [path] failed' ],
    'UNC "\\\\server"'           => [ "share \\\\QZ\\data gone\n",          'share [path] gone' ],
    '"\\" between words'         => [ "bad QZ\\conf.ini found\n",           'bad [path] found' ],
    'parens and final period'    => [ "cannot read (/QZ/a) or /QZ/b.\n",    'cannot read ([path]) or [path].' ],
    'https URL kept whole'       => [
      "Can't connect to https://api.example.com/v1/embeddings\n",
      "Can't connect to https://api.example.com/v1/embeddings",
    ],
    'http URL kept, path after it replaced' => [
      "GET http://localhost:11434/api/embed failed, see /var/QZ/log\n",
      'GET http://localhost:11434/api/embed failed, see [path]',
    ],
    'location removal still first' => [ "boom at /x/F.pm line 3.\n", 'boom' ],
    'path in the text, location after it' => [
      "cannot open /QZ/k: denied at /QZ/F.pm line 3.\n", 'cannot open [path]: denied',
    ],
  );
  for my $label ( sort keys %case ) {
    my ( $raw, $want ) = @{ $case{$label} };
    my $err = error_of { embedder_returning( sub { die $raw } )->embed('x') };
    is code_of($err), 'embedding_failed', $label.': embedding_failed';
    is blessed $err ? $err->message : '', 'embedding failed: '.$want, $label.': exact message';
  }
};

subtest 'error_text called directly: path replaced, URL kept' => sub {
  is( MCP::Data::Embedder->error_text("cannot open /home/me/secret.key: No such file\n"),
    'cannot open [path]: No such file', 'path replaced' );
  is( MCP::Data::Embedder->error_text('see https://example.com/a/b'),
    'see https://example.com/a/b', 'URL kept' );
};

subtest 'line of 2000 characters full of paths: no path left, no hang' => sub {
  # one word over 2000 characters is the word the cut breaks off: dropped,
  # nothing is left (k45)
  my %case = (
    'absolute paths, spaced' => [ '/QZ/a/b ' x 400,    qr/\[path\]/ ],
    'one long relative word' => [ 'QZ/a' x 1000,       qr/\A\Q$prefix\Eunknown error\z/ ],
    'backslash paths'        => [ 'C:\\QZ\\b ' x 400,  qr/\[path\]/ ],
    '"/" runs and words'     => [ 'a/' x 3000,         qr/\A\Q$prefix\Eunknown error\z/ ],
    'quoted paths'           => [ '"/QZ/x", ' x 400,   qr/\[path\]/ ],
  );
  for my $label ( sort keys %case ) {
    my ( $fixture, $want ) = @{ $case{$label} };
    my $raw = $fixture."\n";
    ok length $raw > 2000, $label.': fixture over 2000 characters';
    my $err = error_guarded($raw);
    is code_of($err), 'embedding_failed', $label.': embedding_failed, no hang';
    my $message = blessed $err ? $err->message : '';
    like $message, $want, $label.': paths replaced or the cut word dropped';
    unlike $message, qr{[/\\]}, $label.': no "/" or "\"' or diag substr( $message, 0, 120 );
    unlike $message, qr/QZ/, $label.': no part of a path';
  }
};

#### error text: gaps left after k35 (k45) ####################################
# (1) a "/" or "\" on one side of a word only is a path too; (2) only a word
# that is an http(s) URL as a whole stays; (3) a "/" or "\" with no word
# character beside it inside a word is a path too; (4) the word the cut at
# 2000 characters breaks off is dropped; (5) a kept URL loses "user:password@"
# and everything from "?" or "#".

subtest 'gaps after k35: exact message' => sub {
  my %case = (
    '(1) "/" after the word only'  => [ "cannot create cache/ dir\n",       'cannot create [path] dir' ],
    '(1) "\\" after the word only' => [ "cannot create cache\\ dir\n",      'cannot create [path] dir' ],
    '(1) "/" before the word only' => [ "cannot create /cache dir\n",       'cannot create [path] dir' ],
    '(2) URL with a path after it' => [
      qq{GET "https://h/"/home/QZ/k failed\n}, 'GET "[path] failed',
    ],
    '(2) URL with "\\" in it'      => [ "GET https://h/x\\QZ\\k failed\n",  'GET [path] failed' ],
    '(2) whole URL still kept'     => [
      "GET https://api.example.com/v1/embed failed\n", 'GET https://api.example.com/v1/embed failed',
    ],
    '(3) "-/-" inside a word'      => [ "bad data-/-QZ here\n",             'bad [path] here' ],
    '(3) ")/(" inside a word'      => [ "open Backup(1)/(QZ).pem failed\n", 'open [path] failed' ],
    '(3) "=/" at the word end'     => [ "set file=/ now\n",                 'set [path] now' ],
    '(5) user:password@ removed'   => [
      "GET https://me:QZpass\@h.example/v1 failed\n", 'GET https://h.example/v1 failed',
    ],
    '(5) user@ removed'            => [ "GET http://QZ\@h/x failed\n",      'GET http://h/x failed' ],
    '(5) query removed'            => [
      "GET https://h.example/v1?key=QZ&x=1 failed\n", 'GET https://h.example/v1 failed',
    ],
    '(5) fragment removed'         => [ "GET https://h/v1#QZ failed\n",     'GET https://h/v1 failed' ],
    '(5) punctuation around kept'  => [ "see (https://h/x?k=QZ).\n",        'see (https://h/x).' ],
    '(5) all of it, path after "?"' => [
      "GET https://u:QZ\@h/v1?k=/home/QZ#/QZ failed\n", 'GET https://h/v1 failed',
    ],
    # k45 review 1: the "@" at the word end is userinfo, not punctuation
    '(5) userinfo at the word end'   => [ "bad URL https://u:QZpass\@ in config\n", 'bad URL [path]@ in config' ],
    '(5) quoted userinfo at the end' => [ qq{bad URL "https://u:QZpass\@"\n},      'bad URL "[path]@"' ],
    '(5) "@" in the password'        => [ "GET https://u:p\@QZss\@h/v1 failed\n",   'GET https://h/v1 failed' ],
    # a URL with no host is a path
    '(2) no host, "///"'             => [ "GET https:///home/QZ/.ssh/id_rsa x\n", 'GET [path] x' ],
    '(2) no host, http'              => [ "GET http:///etc/QZ x\n",               'GET [path] x' ],
    '(2) no host after userinfo'     => [ "GET https://u:QZ\@/home/x x\n",        'GET [path] x' ],
    '(2) "HTTPS://" kept'            => [ "GET HTTPS://QZ:pw\@H/x failed\n",      'GET HTTPS://H/x failed' ],
    '(2) "%" and "+" kept'           => [ "GET https://h/a%2Fb+c failed\n",       'GET https://h/a%2Fb+c failed' ],
  );
  for my $label ( sort keys %case ) {
    my ( $raw, $want ) = @{ $case{$label} };
    my $err = error_of { embedder_returning( sub { die $raw } )->embed('x') };
    is code_of($err), 'embedding_failed', $label.': embedding_failed';
    is blessed $err ? $err->message : '', $prefix.$want, $label.': exact message';
  }
};

#### error text: raw "/", "?", "#" in a URL password (k48) ####################
# A kept URL loses everything up to the last "@", even when the password holds
# a raw "/"; a raw "?" or "#" before the "@" makes the word a path. What is
# left before the first "/" must be a host with an optional ":digits" port,
# else the word is a path.

subtest 'k48: password with raw "/", "?", "#"; host and port; punctuation' => sub {
  my %case = (
    '(a) "/" in the password'  => [ "GET https://u:pa/QZ\@h/x failed\n", 'GET https://h/x failed' ],
    # a raw "?" or "#" before the "@": the word is a path, not rebuilt as a URL
    '(b) "?" in the password'  => [ "GET https://u:pa?QZ\@h/x failed\n", 'GET [path] failed' ],
    '(c) "#" in the password'  => [ "GET https://u:pa#QZ\@h/x failed\n", 'GET [path] failed' ],
    '(d) port not digits'      => [ "GET https://h:QZ failed\n",          'GET [path] failed' ],
    '(d) digit port kept'      => [ "GET https://h:8080/x failed\n",      'GET https://h:8080/x failed' ],
    # m14 (k48 review 1): a digit password at the word end is no port
    '(d) digit userinfo at the end' => [ "bad URL https://u:1234\@ here\n", 'bad URL [path]@ here' ],
    # m15 (k45 review 2): the punctuation after a kept URL stays outside it
    '(e) "." after a kept URL' => [ "see https://h/x.\n",                 'see https://h/x.' ],
    '(e) kept URL in "(...)"'  => [ "see (https://h/x)\n",                'see (https://h/x)' ],
  );
  for my $label ( sort keys %case ) {
    my ( $raw, $want ) = @{ $case{$label} };
    my $err = error_of { embedder_returning( sub { die $raw } )->embed('x') };
    my $msg = blessed $err ? $err->message : '';
    is code_of($err), 'embedding_failed', $label.': embedding_failed';
    is $msg, $prefix.$want, $label.': exact message';
    unlike $msg, qr/QZ|1234/, $label.': no "QZ" or "1234" left';
  }
};

subtest '(4) the word the cut at 2000 characters breaks off is dropped' => sub {
  my $lead = 'y ' x 999;    # 1998 characters
  my %case = (
    # the cut falls right before the "/": "QZ" alone looks like no path
    'cut before a separator' => [ $lead."QZ/secret/k more\n", join( ' ', ('y') x 999 ) ],
    'cut inside a word'      => [ $lead."aQZbc more\n",       join( ' ', ('y') x 999 ) ],
    # the white space before the dropped word goes with it
    'spaces before the cut word' => [ 'y'.( ' ' x 1997 )."QZ/secret more\n", 'y' ],
    # the 2001st character is a space: the last word is whole and stays
    'cut at a word end'      => [ $lead."ok /QZ/secret\n",    $lead.'ok' ],
    'no cut: last word kept' => [ "y QZ\n",                   'y QZ' ],
  );
  for my $label ( sort keys %case ) {
    my ( $raw, $want ) = @{ $case{$label} };
    my $err = error_of { embedder_returning( sub { die $raw } )->embed('x') };
    is code_of($err), 'embedding_failed', $label.': embedding_failed';
    is blessed $err ? $err->message : '', $prefix.$want, $label.': exact message';
  }
};

subtest 'error_text shows a text the engine repeats once' => sub {
  my $conn = "Can't connect to 127.0.0.1:1 (Connection refused)";
  for my $case (
    [ 'X - X inside the message',
      "Langertha::Engine::Ollama request failed: 500 $conn - $conn Connection refused at /x/LWP/Protocol/http.pm line 49. at /x/Ollama.pm line 114.",
      "Langertha::Engine::Ollama request failed: 500 $conn Connection refused" ],
    [ 'X - X at the start', "$conn - $conn", $conn ],
    [ 'different texts around the dash stay', 'request failed - connection refused', 'request failed - connection refused' ],
    [ 'a short repeat stays', 'a - a', 'a - a' ],
    [ 'text after the repeat stays', "$conn - $conn and more", "$conn and more" ],
    [ 'a dash inside a word is no separator', 'timeout-timeout', 'timeout-timeout' ],
    [ 'the second text is only a part of the first', "$conn - Can't connect", "$conn - Can't connect" ],
    [ 'two separators, the first repeats', "$conn - $conn - done", "$conn - done" ],
  ) {
    my ( $label, $in, $want ) = @$case;
    is( MCP::Data::Embedder->error_text($in), $want, $label );
  }
  my $engine = bless {}, 'Local::Dies';
  {
    package Local::Dies;
    sub simple_embedding { die "refused here - refused here\n" }
    sub embedding_model  { 'm' }
  }
  my $err = eval { MCP::Data::Embedder->new( engine => $engine )->embed('x'); 1 } ? undef : $@;
  is( blessed($err) ? $err->message : '', 'embedding failed: refused here', 'embed: the message says it once' );
};

subtest 'is_vector: a non-empty list of finite numbers' => sub {
  ok( MCP::Data::Embedder->is_vector($_), 'a vector: '.join( ',', @$_ ) ) for [ 1 ], [ 0, -1.5, '2e3' ];
  ok( !MCP::Data::Embedder->is_vector($_), 'no vector: '.( defined $_ ? ref $_ || $_ : 'undef' ) )
    for undef, 'x', {}, [], [ 'a' ], [ undef ], [ [1] ], [ 'nan' ], [ 'inf' ], [ 9**9**9 ];
};

done_testing;
