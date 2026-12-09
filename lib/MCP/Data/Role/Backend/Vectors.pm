package MCP::Data::Role::Backend::Vectors;
# ABSTRACT: The optional interface of a backend that stores and compares vectors

use Moo::Role;

our $VERSION = '0.001';

requires qw(
  vector_state
  reset_vectors
  put_vector
  delete_vector
  nearest_vectors
);

1;
