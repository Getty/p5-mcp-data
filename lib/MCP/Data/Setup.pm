package MCP::Data::Setup;
# ABSTRACT: What mcp-data and mcp-data-api do the same way at start

use Moo;
use Scalar::Util qw( blessed );
use MCP::Data;
use MCP::Data::Backend::YAML;
use MCP::Data::Config;
use namespace::clean;

our $VERSION = '0.001';

=synopsis

  use MCP::Data::Setup;

  my $setup  = MCP::Data::Setup->new( program => 'mcp-data', usage => $usage );
  my $config = $setup->load_config('/etc/mcp-data.yaml');
  my $data   = $setup->load_data(
    dir    => $config->dir,
    where  => 'dir '.$config->dir,
    config => $config,
  );

=description

The part of the start of L<mcp-data> and L<mcp-data-api> that both do the same way:
reading the configuration file, opening the data directory and the messages of a start
that fails. It is written for these two programs: a method that fails prints its
message to stderr and ends the process.

=cut

has program => (
  is       => 'ro',
  required => 1,
);

=attr program

Required. The name of the program, which starts every message.

=cut

has usage => (
  is       => 'ro',
  required => 1,
);

=attr usage

Required. The usage text of the program, as L</usage_error> prints it.

=cut

sub usage_error {
  my ( $self, $message ) = @_;
  print STDERR $self->program.': '.$message."\n" if defined $message;
  print STDERR $self->usage;
  exit 2;
}

=method usage_error

  $setup->usage_error('unexpected argument: foo');

For a wrong command line: prints the message, when one is given, and the usage, and
exits with status 2.

=cut

# A wrong configuration file is no wrong command line: its problems, one per
# line, without the usage. MCP::Data::Config keeps every secret out of them.
sub config_error {
  my ( $self, $file, $err ) = @_;
  my $head = $self->program.': --config '.$file.': ';
  if ( blessed $err && $err->isa('MCP::Data::Error') ) {
    print STDERR $head.$err->code."\n";
    print STDERR '- '.$_->{field}.': '.$_->{reason}."\n" for @{ $err->details || [] };
  }
  else {
    print STDERR $head.$err;
    print STDERR "\n" unless $err =~ /\n\z/;
  }
  exit 2;
}

=method config_error

  $setup->config_error( $file, $error );

For a configuration file that cannot be used: prints the code and one line per detail
of an L<MCP::Data::Error>, or the text of any other error, and exits with status 2.

=cut

sub load_config {
  my ( $self, $file ) = @_;
  my $config = eval { MCP::Data::Config->load($file) };
  $self->config_error( $file, $@ ) unless $config;
  return $config;
}

=method load_config

  my $config = $setup->load_config($file);

The L<MCP::Data::Config> of the file; a file that does not load ends the program
through L</config_error>.

=cut

sub load_data {
  my ( $self, %arg ) = @_;
  my $config  = $arg{config};
  my $backend = eval { MCP::Data::Backend::YAML->new( dir => $arg{dir} ) };
  $self->_dir_error( $arg{where}, $@ ) unless $backend;
  # new brings the types of the file into the directory; one it cannot bring
  # there (stored records that do not fit) stops the program with the reasons.
  my $data = eval {
    MCP::Data->new(
      backend => $backend,
      $arg{embedder} ? ( embedder => $arg{embedder} ) : (),
      $config ? ( schema => $config->schema, protected_types => $config->types ) : (),
    );
  };
  $self->_dir_error( $arg{where}, $@ ) unless $data;
  return $data;
}

=method load_data

  my $data = $setup->load_data(
    dir      => $dir,                 # the data directory
    where    => '--dir '.$dir,        # how a message names it
    config   => $config,              # optional, for schema and types
    embedder => $embedder,            # optional
  );

An L<MCP::Data> on L<MCP::Data::Backend::YAML> in C<dir>. When the directory cannot be
used, or a type of the configuration cannot be brought to its definition there, the
program ends with status 1 and a message that names C<where>.

=cut

sub _dir_error {
  my ( $self, $where, $err ) = @_;
  my $head = $self->program.': cannot use '.$where.': ';
  if ( blessed $err && $err->isa('MCP::Data::Error') ) {
    print STDERR $head.$err->code.': '.$err->message."\n";
    print STDERR '- '.( $_->{field} // $_->{id} // '' ).': '.( $_->{reason} // '' )."\n" for @{ $err->details || [] };
  }
  else {
    print STDERR $head._without_location($err)."\n";
  }
  exit 1;
}

# The program's own place ("at lib/X.pm line 12.") ends a Perl error; it helps
# nobody who runs the program.
sub _without_location {
  my ( $text ) = @_;
  $text =~ s/\s+at \S+ line \d+\.?\s*\z//;
  $text =~ s/\s+\z//;
  return $text;
}

1;
