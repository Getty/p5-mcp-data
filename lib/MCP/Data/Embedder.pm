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
    url    => 'https://...',                # optional
  );

Loads L<Langertha> and the engine class C<< Langertha::Engine::<engine> >>, builds the
engine and returns a new embedder around it. C<model> is passed to the engine as
C<embedding_model>, C<url> as C<url>; without them the engine's own defaults apply. API
keys are not passed here: each engine reads its key from its own environment variable,
for example C<LANGERTHA_OPENAI_API_KEY> for C<OpenAI> in L<Langertha> 0.505.

Throws C<invalid_argument> when the engine name does not match C<^[A-Za-z][A-Za-z0-9]*$>,
when L<Langertha> or the engine is not installed or fails to load, when the engine cannot
embed, and when the engine cannot be built.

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
  my ( $text ) = split /\n/, defined $err ? "$err" : '';    # first line, no stack trace
  $text = '' unless defined $text;
  $text =~ s/ \(\@INC (?:contains|entries checked):.*?\)//g;  # no @INC directories
  # Moo: " at reader X (defined at FILE line N) line M."
  $text =~ s/ at (?:(?! at )[^()])*? \(defined at .*? line \d+\)(?: line \d+)?\.?//g;
  # every " at FILE line N.": FILE starts like a path or is a Perl file
  $text =~ s{
    \ at\ (?= [/\\] | [A-Za-z]:[/\\] | \(eval\ \d+\) | (?:(?!\ at\ ).)*?\.(?:pm|pl|t)\ line\ \d )
    .*?\ line\ \d+\.?
  }{}gx;
  return length $text ? $text : 'unknown error';
}

=method error_text

  my $text = MCP::Data::Embedder->error_text($@);    # "request failed: 401"

Returns the first line of an error, fit to go to an AI client. Lines after the first are
dropped, and so is the list of C<@INC> directories. Every location C<at FILE ... line N>
is removed wherever it stands, where FILE starts like a path (C</>, C<\>, a drive letter
such as C<C:\>, or C<(eval N)>) or is a relative file ending in C<.pm>, C<.pl> or C<.t>;
so is Moo's C<at reader X (defined at FILE line N)>. Text after C<at> that is neither
stays: C<unauthorized at host api.example: 401> comes back whole. A
location runs from its C<at> to the first C<line N> after it, so a path-like word after
C<at> takes everything up to a later location with it: from
C<look at /docs please. Error at /x/J.pm line 3.> only C<look> is left. When in doubt it
removes too much rather than too little. Text after a location, such as Perl's
C<< , <$fh> line 3. >>, stays, and a relative file with another ending is not recognised
as a location. Returns C<unknown error> when nothing is left.

=cut

1;
