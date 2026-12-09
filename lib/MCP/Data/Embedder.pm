package MCP::Data::Embedder;
# ABSTRACT: Turns text into a vector through a Langertha embedding engine

use Moo;
use Scalar::Util qw( looks_like_number );
use MCP::Data::Error;
use namespace::clean;

our $VERSION = '0.001';

has engine => (
  is       => 'ro',
  required => 1,
);

sub embed {
  my ( $self, $text ) = @_;
  my $vector;
  MCP::Data::Error->throw(
    code    => 'embedding_failed',
    message => 'embedding failed: '.$self->_error_text($@),
  ) unless eval { $vector = $self->engine->simple_embedding($text); 1 };
  MCP::Data::Error->throw(
    code    => 'embedding_failed',
    message => 'embedding failed: the engine returned no list of numbers',
  ) unless $self->_is_vector($vector);
  return [ map { 0 + $_ } @$vector ];
}

sub model {
  my ( $self ) = @_;
  return $self->engine->embedding_model // '';
}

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
      message => 'Langertha engine "'.$name.'" failed to load: '.$self->_error_text($err),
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
    message => 'embedding engine '.$name.' could not be set up: '.$self->_error_text($@),
    details => [{ field => 'engine', reason => 'engine could not be set up' }],
  ) unless $engine;
  return $self->new( engine => $engine );
}

sub _is_vector {
  my ( $self, $vector ) = @_;
  return 0 unless ref $vector eq 'ARRAY' && @$vector;
  for my $n (@$vector) {
    return 0 unless defined $n && !ref $n && looks_like_number($n);
    return 0 unless $n == $n && $n * 0 == 0;    # no NaN, no Inf
  }
  return 1;
}

sub _error_text {
  my ( $self, $err ) = @_;
  my ( $text ) = split /\n/, defined $err ? "$err" : '';    # first line, no stack trace
  $text = '' unless defined $text;
  $text =~ s/ \(\@INC (?:contains|entries checked):.*?\)//g;  # no @INC directories
  $text =~ s/ at .+? line \d+\.?(?=,|\z)//g;             # no local file paths, spaces too
  return length $text ? $text : 'unknown error';
}

1;
