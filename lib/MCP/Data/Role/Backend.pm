package MCP::Data::Role::Backend;
# ABSTRACT: The interface every MCP::Data backend implements

use Moo::Role;

our $VERSION = '0.001';

requires qw(
  type_names
  load_type
  save_type
  delete_type
  count_records
  create_record
  get_record
  update_record
  delete_record
  find_records
);

1;
