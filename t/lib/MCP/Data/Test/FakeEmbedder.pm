package MCP::Data::Test::FakeEmbedder;
# Test stand-in for MCP::Data::Embedder: a fixed vector per text, counts its calls

use Moo;
use Carp qw( croak );
use namespace::clean;

has vectors => (
  is       => 'ro',
  required => 1,
);

has model => (
  is      => 'ro',
  default => 'fake-1',
);

has fail => (
  is      => 'ro',
  default => 0,
);

has calls => (
  is      => 'rwp',
  default => 0,
);

sub embed {
  my ( $self, $text ) = @_;
  $self->_set_calls( $self->calls + 1 );
  croak __PACKAGE__.'->embed fails on purpose' if $self->fail;
  my $vector = $self->vectors->{$text};
  croak __PACKAGE__.'->embed has no vector for "'.$text.'"' unless $vector;
  return [ @$vector ];
}

1;
