package MCP::Data::Embedder;
# ABSTRACT: Turns text into a vector through a Langertha embedding engine

use Moo;
use Scalar::Util qw( looks_like_number );
use MCP::Data::Error;
use namespace::clean;

our $VERSION = '0.001';

=synopsis

  use MCP::Data::Embedder;

  my $embedder = MCP::Data::Embedder->from_options(
    engine => 'Ollama',
    url    => 'http://localhost:11434',
    model  => 'nomic-embed-text',
  );

  my $vector = $embedder->embed('name: Ada Lovelace');    # [ 0.0123, -0.0456, ... ]
  my $model  = $embedder->model;                          # 'nomic-embed-text'

=description

Wraps a L<Langertha> engine that can embed, for L<MCP::Data::Search>. L<Langertha> is
not a hard dependency of L<MCP::Data>: it is loaded only by L</from_options>, that is
only when an embedding is configured.

Any other object with C<embed($text)> returning a list of numbers and C<model> returning
text or undef can stand in for this class where L<MCP::Data::Search> takes an embedder.

=cut

has engine => (
  is       => 'ro',
  required => 1,
);

=head1 ATTRIBUTES

=attr engine

Required. The engine object. It needs C<simple_embedding($text)>, which returns a list of
numbers, and C<embedding_model>, as a L<Langertha> engine that can embed has them.

=cut

sub embed {
  my ( $self, $text ) = @_;
  my $vector;
  MCP::Data::Error->throw(
    code    => 'embedding_failed',
    message => 'embedding failed: '.$self->error_text($@),
  ) unless eval { $vector = $self->engine->simple_embedding($text); 1 };
  MCP::Data::Error->throw(
    code    => 'embedding_failed',
    message => 'embedding failed: the engine returned no list of numbers',
  ) unless $self->_is_vector($vector);
  return [ map { 0 + $_ } @$vector ];
}

=head1 METHODS

=method embed

  my $vector = $embedder->embed($text);

Returns the embedding of the text as a list of numbers. Throws C<embedding_failed> when
the engine dies or returns anything but a non-empty list of finite numbers; the message
carries the first line of the engine's error with its file locations removed, as
L</error_text> describes.

=cut

sub model {
  my ( $self ) = @_;
  return $self->engine->embedding_model // '';
}

=method model

  my $name = $embedder->model;

Returns the engine's embedding model name, or an empty text when the engine names none.
L<MCP::Data::Search> writes it into the vector index and builds the index again when it
changes.

=cut

sub from_options {
  my ( $self, %opt ) = @_;
  my $name = $opt{engine};
  MCP::Data::Error->throw(
    code    => 'invalid_argument',
    message => 'embedding engine name must match ^[A-Za-z][A-Za-z0-9]*$',
    details => [{ field => 'engine', reason => 'not a valid engine name' }],
  ) unless defined $name && !ref $name && $name =~ /\A[A-Za-z][A-Za-z0-9]*\z/;
  MCP::Data::Error->throw(
    code    => 'invalid_argument',
    message => 'embedding engine '.$name.' needs Langertha, which is not installed',
    details => [{ field => 'engine', reason => 'Langertha is not installed' }],
  ) unless eval { require Langertha; 1 };
  my $class = 'Langertha::Engine::'.$name;
  ( my $file = $class.'.pm' ) =~ s{::}{/}g;
  unless ( eval { require $file; 1 } ) {
    my $err = $@;
    MCP::Data::Error->throw(
      code    => 'invalid_argument',
      message => 'no Langertha engine "'.$name.'" installed',
      details => [{ field => 'engine', reason => 'no such Langertha engine' }],
    ) if $err =~ /\ACan't locate \Q$file\E in \@INC/;
    MCP::Data::Error->throw(
      code    => 'invalid_argument',
      message => 'Langertha engine "'.$name.'" failed to load: '.$self->error_text($err),
      details => [{ field => 'engine', reason => 'engine failed to load' }],
    );
  }
  MCP::Data::Error->throw(
    code    => 'invalid_argument',
    message => 'Langertha engine '.$name.' cannot embed',
    details => [{ field => 'engine', reason => 'engine has no embedding' }],
  ) unless $class->can('simple_embedding');
  my $engine = eval {
    $class->new(
      defined $opt{model} ? ( embedding_model => $opt{model} ) : (),
      defined $opt{url}   ? ( url             => $opt{url} )   : (),
    );
  };
  MCP::Data::Error->throw(
    code    => 'invalid_argument',
    message => 'embedding engine '.$name.' could not be set up: '.$self->error_text($@),
    details => [{ field => 'engine', reason => 'engine could not be set up' }],
  ) unless $engine;
  return $self->new( engine => $engine );
}

=method from_options

  my $embedder = MCP::Data::Embedder->from_options(
    engine => 'OpenAI',                     # required
    model  => 'text-embedding-3-small',     # optional
    url    => 'https://...',                # optional; some engines (Ollama) need it
  );

Loads L<Langertha> and the engine class C<< Langertha::Engine::<engine> >>, builds the
engine and returns a new embedder around it. C<model> is passed to the engine as
C<embedding_model>, C<url> as C<url>; without them the engine's own defaults apply, and
an engine that has no default C<url> cannot be built: with L<Langertha> 0.505, C<Ollama>
needs C<url> and throws C<invalid_argument> (C<Attribute (url) is required>) without it.
Other options are ignored. API
keys are not passed here: each engine reads its key from its own environment variable,
for example C<LANGERTHA_OPENAI_API_KEY> for C<OpenAI> in L<Langertha> 0.505.

Throws C<invalid_argument> when the engine name does not match C<^[A-Za-z][A-Za-z0-9]*$>,
when L<Langertha> or the engine is not installed or fails to load, when the engine cannot
embed (has no C<simple_embedding>), and when the engine cannot be built; the error of a
failed load or build is cleaned by L</error_text>. The API key is not checked here: with
the C<OpenAI> engine of L<Langertha> 0.505, a missing key makes the first L</embed> fail,
not the build.

=cut

sub _is_vector {
  my ( $self, $vector ) = @_;
  return 0 unless ref $vector eq 'ARRAY' && @$vector;
  for my $n (@$vector) {
    return 0 unless defined $n && !ref $n && looks_like_number($n);
    return 0 unless $n == $n && $n * 0 == 0;    # no NaN, no Inf
  }
  return 1;
}

sub error_text {
  my ( $self, $err ) = @_;
  my $text = defined $err ? "$err" : '';
  my $nl   = index $text, "\n";
  $text = substr $text, 0, $nl if $nl >= 0;    # first line, no stack trace
  # Cut before any regex: the patterns below grow quadratic with the length.
  # The leading space lets a location at the very start match " at ".
  $text = ' '.substr $text, 0, 2000;
  $text =~ s/ ?\(\@INC.*//;    # no @INC directories, even one with ")" in its name
  # Moo: " at reader X (defined at FILE line N) line M."
  $text =~ s/ at (?:(?! at )[^()])*? \(defined at .*? line \d+\)(?: line \d+)?\.?//g;
  # A location starts at " at " before FILE: its first word has a "/" or "\", it starts
  # with a drive "X:" or "(eval", or it is a Perl file.
  my $at = qr{
    \ at\ (?= [A-Za-z]: | \S*[/\\] | \(eval | (?:(?!\ at\ ).)*?\.(?:pm|pl|t|pmc)\ line\ \d )
  }x;
  # every " at FILE line N.": it ends at the first " line N" that no folder name can go
  # on from (no "/", "\", word or space after it)
  $text =~ s{ $at .*?\ line\ \d+(?![\w/\\ ]|\.[\w/\\]) \.? }{}gx;
  # Safety net: a location start with no such end left (a folder named like "x line 5",
  # a location the cut broke off) takes everything after it.
  $text =~ s{ $at .* }{}x;
  $text =~ s/\A //;
  # A path inside the message itself: every path-like word becomes "[path]" (k35).
  $text =~ s{(\S+)}{ $self->_path_word($1) }ge;
  return length $text ? $text : 'unknown error';
}

# One word of error text: "[path]" in place of its core when that is path-like,
# the punctuation around the core kept. An http(s) URL stays whole. No regex
# here can backtrack over the word more than once.
sub _path_word {
  my ( $self, $word ) = @_;
  my ( $start, $end ) = ( 0, length $word );
  $start++ while $start < $end && substr( $word, $start, 1 ) =~ /[^\w\/\\~.]/;
  $end-- while $end > $start && substr( $word, $end - 1, 1 ) =~ /[^\w\/\\]/;
  my $core = substr $word, $start, $end - $start;
  return $word if $core =~ m{\Ahttps?://}i;
  # Also a "/" or "\" on just one side of a word: "lib/" or "data\" is what is
  # left of a path the cut at 2000 characters broke off.
  return $word unless $core =~ m{ \A (?: [/\\] | ~/ | \.\.?[/\\] | [A-Za-z]:[/\\] ) | \w[/\\] | [/\\]\w }x;
  return substr( $word, 0, $start ).'[path]'.substr( $word, $end );
}

=method error_text

  my $text = MCP::Data::Embedder->error_text($@);    # "request failed: 401"

Returns the first line of an error without the file locations Perl adds, so that it can
go to an AI client. Lines after the first are dropped, the first line is cut to 2000 characters, and everything from C<(@INC> to the
end is dropped, so no C<@INC> directory comes through. Every location C<at FILE ... line N>
is removed wherever it stands, also at the very start of the line, where the first word
of FILE contains C</> or C<\> (C</x/Y.pm>, C<bin/mcp-data>, C<./x>, C<C:\x\run>), starts
with a drive C<X:> or with C<(eval>, or FILE is a file ending in C<.pm>, C<.pmc>, C<.pl>
or C<.t>; so is Moo's C<at reader X (defined at FILE line N)>. Text after C<at> that is
none of these stays: C<unauthorized at host api.example: 401> and C<look at the docs>
come back whole.

A location runs from its C<at> to the first C<line N> that is followed by neither C</>,
C<\>, a word character, a space nor a C<.> before one of these, so a folder named like
C<x line 5> goes with it. A location
without such a C<line N> (a folder named like C<x line 5> before C<during global
destruction>, a location the cut broke off) takes everything after it to the end. A
path-like word after C<at> therefore takes everything up to a later location, or to the
end, with it: from C<look at /docs please. Error at /x/J.pm line 3.> only C<look> is
left. When in doubt it removes too much rather than too little. Text after a location,
such as Perl's C<< , <$fh> line 3. >>, stays. Returns C<unknown error> when nothing is
left.

A path that is part of the message itself is replaced by C<[path]> after the locations
are gone: every word that starts with C</> or C<\> (so also C<\\server>), C<~/>, C<./>,
C<../>, or a drive C<X:\> or C<X:/>, and every word with a C</> or C<\> next to a word
character (C<lib/Foo.pm>, C<data\x>, also C<lib/> as the cut at 2000 characters can
leave it). Quotes, brackets and punctuation around the path stay:
C<cannot open "/x/key": No such file> comes back as
C<cannot open "[path]": No such file>. A word that is an C<http://> or C<https://> URL
stays whole. Words are split at white space, so of a path with spaces in it each part
that looks like a path is replaced, and a part between two spaces stays: of
C</x/my secret notes/k> C<[path] secret [path]> is left.

=cut

1;
