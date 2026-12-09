package MCP::Data::Error;
# ABSTRACT: A domain error with code, message and details

use Moo;
use Carp qw( croak );
use namespace::clean;
use overload
  '""'     => 'as_string',
  fallback => 1;

our $VERSION = '0.001';

has code => (
  is       => 'ro',
  required => 1,
);

has message => (
  is       => 'ro',
  required => 1,
);

has details => (
  is => 'ro',
);

sub throw {
  my ( $self, %arg ) = @_;
  croak $self->new(%arg);
}

sub as_string {
  my ( $self ) = @_;
  return $self->code.': '.$self->message;
}

1;
