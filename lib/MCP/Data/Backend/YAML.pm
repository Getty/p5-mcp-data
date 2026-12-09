package MCP::Data::Backend::YAML;
# ABSTRACT: A backend that keeps one directory per type and one YAML file per record

use Moo;
use Carp qw( croak );
use Encode qw( decode );
use MCP::Data::Error;
use MCP::Data::Type;
use Path::Tiny qw( path );
use Scalar::Util qw( blessed looks_like_number );
use YAML::PP;
use namespace::clean;

our $VERSION = '0.001';

with qw(
  MCP::Data::Role::Backend
  MCP::Data::Role::Backend::Vectors
);

has dir => (
  is       => 'ro',
  required => 1,
  coerce   => sub { path( $_[0] ) },
);

# Core schema: a string that would read back as something else (yes stays text,
# but "null", "~", "1e3", "01234" get quoted) is quoted on dump.
has _yaml => (
  is => 'lazy',
);

sub _build__yaml {
  return YAML::PP->new(
    schema  => ['Core'],
    boolean => 'JSON::PP',
    header  => 0,
  );
}

sub BUILD {
  my ( $self ) = @_;
  $self->dir->mkpath;
}

sub error_class { 'MCP::Data::Error' }
sub type_class  { 'MCP::Data::Type' }

#### Errors and names

sub _throw {
  my ( $self, $code, $message, $details ) = @_;
  $self->error_class->throw(
    code    => $code,
    message => $message,
    $details ? ( details => $details ) : (),
  );
}

sub _show {
  my ( $self, $value ) = @_;
  return !defined $value ? 'null'
    : ref $value ? 'a '.( ref $value eq 'ARRAY' ? 'list' : ref $value eq 'HASH' ? 'object' : 'reference' )
    : '"'.$value.'"';
}

# Every path is built here, from a checked name or id only.
sub _type_dir {
  my ( $self, $name ) = @_;
  $self->_throw( invalid_name => 'invalid type name '.$self->_show($name) )
    unless $self->type_class->valid_name($name);
  return $self->dir->child($name);
}

sub _known_type_dir {
  my ( $self, $name ) = @_;
  my $dir = $self->_type_dir($name);
  $self->_throw( unknown_type => 'no such type "'.$name.'"' ) unless -f $dir->child('_type.yaml');
  return $dir;
}

sub _record_file {
  my ( $self, $dir, $id ) = @_;
  $self->_throw( invalid_name => 'invalid record id '.$self->_show($id) )
    unless $self->type_class->valid_id($id);
  return $dir->child( $id.'.yaml' );
}

# Ids of the record files in a type directory, sorted as text; anything else in
# there (_type.yaml, _index.yaml, notes, backups, temporary files) is passed over.
sub _record_ids {
  my ( $self, $dir ) = @_;
  my @ids = grep { $self->type_class->valid_id($_) }
    map { $_->basename =~ /\A(.+)\.yaml\z/ ? $1 : () }
    grep { -f $_ } $dir->children;
  return [ sort @ids ];
}

#### Files

# ( $doc ) or ( undef, $reason ); the reason names no path.
sub _read_yaml {
  my ( $self, $file ) = @_;
  my $text = eval { decode( 'UTF-8', $file->slurp_raw, Encode::FB_CROAK ) };
  return ( undef, 'is not valid UTF-8' ) unless defined $text;
  my @docs = eval { $self->_yaml->load_string($text) };
  return ( undef, 'is not valid YAML: '.$self->_yaml_reason($@) ) if $@;
  return ( undef, 'holds '.scalar(@docs).' YAML documents, expected one' ) unless @docs == 1;
  return ( $docs[0] );
}

sub _yaml_reason {
  my ( $self, $err ) = @_;
  my $reason = join ' ', grep { !/\AWhere\s*:/ } split /\n/, ''.$err;
  $reason =~ s/\s+at \S+ line \d+\.?//g;
  $reason =~ s/\s+/ /g;
  $reason =~ s/\A\s+|\s+\z//g;
  return $reason;
}

# Path::Tiny spew writes a temporary file in the same directory and renames it.
sub _write_yaml {
  my ( $self, $file, $data ) = @_;
  $file->spew_utf8( $self->_yaml->dump_string($data) );
}

sub _read_record {
  my ( $self, $file, $id ) = @_;
  my ( $doc, $reason ) = $self->_read_yaml($file);
  $self->_throw( unreadable_record => 'record "'.$id.'" '.$reason ) if defined $reason;
  $self->_throw( unreadable_record => 'record "'.$id.'" is not a mapping of fields' ) unless ref $doc eq 'HASH';
  return $doc;
}

# Fresh scalars of the field types: a string Perl once used as a number would
# otherwise be written as a YAML number.
sub _normalize {
  my ( $self, $name, $data ) = @_;
  return $self->load_type($name)->check_record($data);
}

#### Types

sub type_names {
  my ( $self ) = @_;
  my @names = grep { $self->type_class->valid_name($_) && -f $self->dir->child( $_, '_type.yaml' ) }
    map { $_->basename }
    grep { -d $_ } $self->dir->children;
  return [ sort @names ];
}

sub load_type {
  my ( $self, $name ) = @_;
  my $file = $self->_type_dir($name)->child('_type.yaml');
  return undef unless -f $file; ## no critic (ProhibitExplicitReturnUndef) -- callers expect undef in list context too
  my ( $def, $reason ) = $self->_read_yaml($file);
  $self->_throw( internal => 'definition of type "'.$name.'" '.$reason ) if defined $reason;
  # A broken stored definition is the server's fault, not the client's: no
  # invalid_type or invalid_name reaches the client from here.
  my $type = eval { $self->type_class->from_definition($def) };
  if ( my $err = $@ ) {
    croak $err unless blessed $err && $err->isa( $self->error_class );
    $self->_throw( internal => 'definition of type "'.$name.'" is not a valid type definition: '.$err->message );
  }
  $self->_throw( internal => 'definition of type "'.$name.'" names the type '.$self->_show( $type->name ) )
    unless $type->name eq $name;
  return $type;
}

sub save_type {
  my ( $self, $type ) = @_;
  $self->_throw( invalid_argument => 'save_type needs an '.$self->type_class.' object' )
    unless blessed $type && $type->isa( $self->type_class );
  my $dir = $self->_type_dir( $type->name );
  $dir->mkpath;
  $self->_write_yaml( $dir->child('_type.yaml'), $type->to_definition );
  return;
}

# The caller has checked that the type holds no records. Only the files this
# backend owns are removed; the directory goes when nothing else is left in it.
sub delete_type {
  my ( $self, $name ) = @_;
  my $dir = $self->_known_type_dir($name);
  $dir->child('_index.yaml')->remove;
  $dir->child('_type.yaml')->remove;
  rmdir $dir->stringify unless $dir->children;
  return;
}

#### Records

sub count_records {
  my ( $self, $name ) = @_;
  return scalar @{ $self->_record_ids( $self->_known_type_dir($name) ) };
}

sub create_record {
  my ( $self, $name, $id, $data ) = @_;
  my $dir = $self->_known_type_dir($name);
  if ( defined $id ) {
    $self->_throw( record_exists => 'record "'.$id.'" of type "'.$name.'" exists already' )
      if -e $self->_record_file( $dir, $id );
  }
  else {
    $id = $self->_next_id($dir);
  }
  my $record = $self->_normalize( $name, $data );
  $self->_write_yaml( $self->_record_file( $dir, $id ), $record );
  return $id;
}

# Highest purely numeric id + 1, at least four digits. Only ids of up to 18
# digits count: a longer one stays a valid id but would overflow the counter.
sub _next_id {
  my ( $self, $dir ) = @_;
  my $max = 0;
  for my $id ( grep { /\A[0-9]{1,18}\z/ } @{ $self->_record_ids($dir) } ) {
    $max = $id if $id > $max;
  }
  return sprintf '%04d', $max + 1;
}

sub get_record {
  my ( $self, $name, $id ) = @_;
  my $file = $self->_record_file( $self->_known_type_dir($name), $id );
  return undef unless -f $file; ## no critic (ProhibitExplicitReturnUndef) -- callers expect undef in list context too
  return $self->_read_record( $file, $id );
}

sub update_record {
  my ( $self, $name, $id, $data ) = @_;
  my $file = $self->_record_file( $self->_known_type_dir($name), $id );
  $self->_throw( unknown_record => 'no record "'.$id.'" of type "'.$name.'"' ) unless -f $file;
  $self->_write_yaml( $file, $self->_normalize( $name, $data ) );
  return;
}

sub delete_record {
  my ( $self, $name, $id ) = @_;
  my $file = $self->_record_file( $self->_known_type_dir($name), $id );
  $self->_throw( unknown_record => 'no record "'.$id.'" of type "'.$name.'"' ) unless -f $file;
  $file->remove;
  return;
}

#### Query

sub find_records {
  my ( $self, $type, $filter ) = @_;
  $self->_throw( invalid_argument => 'find_records needs an '.$self->type_class.' object' )
    unless blessed $type && $type->isa( $self->type_class );
  my $dir = $self->_known_type_dir( $type->name );

  my ( @records, @warnings );
  for my $id ( @{ $self->_record_ids($dir) } ) {
    my $data = eval { $type->check_record( $self->_read_record( $dir->child( $id.'.yaml' ), $id ) ) };
    if ( my $err = $@ ) {
      croak $err unless blessed $err && $err->isa( $self->error_class );
      push @warnings, { id => $id, reason => $err->message };
      next;
    }
    push @records, { id => $id, data => $data };
  }

  my ( $page, $total ) = $filter ? $filter->apply( \@records ) : ( \@records, scalar @records );
  return {
    records  => $page,
    total    => $total,
    warnings => \@warnings,
  };
}

#### Vectors

sub _empty_index {
  return { model => undef, dimensions => undef, records => {} };
}

sub _index_file {
  my ( $self, $name ) = @_;
  return $self->_known_type_dir($name)->child('_index.yaml');
}

sub _is_number {
  my ( $self, $value ) = @_;
  return 0 unless defined $value && !ref $value && looks_like_number($value);
  my $n = 0 + $value;
  return $n == $n && $n != 9**9**9 && $n != -9**9**9 ? 1 : 0;
}

sub _is_vector {
  my ( $self, $vector, $dimensions ) = @_;
  return 0 unless ref $vector eq 'ARRAY';
  return 0 if defined $dimensions && @$vector != $dimensions;
  return 0 if grep { !$self->_is_number($_) } @$vector;
  return 1;
}

# The index is derived data: a missing or broken file reads as the empty
# state, a broken entry as no entry; MCP::Data::Search builds it again.
sub _read_index {
  my ( $self, $name ) = @_;
  my $file = $self->_index_file($name);
  return $self->_empty_index unless -f $file;
  my ( $doc ) = $self->_read_yaml($file);
  return $self->_empty_index
    unless ref $doc eq 'HASH'
    && defined $doc->{dimensions} && !ref $doc->{dimensions} && $doc->{dimensions} =~ /\A[1-9][0-9]*\z/
    && ( !defined $doc->{model} || !ref $doc->{model} )
    && ( !defined $doc->{records} || ref $doc->{records} eq 'HASH' );
  my $dimensions = 0 + $doc->{dimensions};
  my %records;
  for my $id ( keys %{ $doc->{records} // {} } ) {
    my $entry = $doc->{records}{$id};
    next unless $self->type_class->valid_id($id)
      && ref $entry eq 'HASH'
      && defined $entry->{hash} && !ref $entry->{hash}
      && $self->_is_vector( $entry->{vector}, $dimensions );
    $records{$id} = { hash => ''.$entry->{hash}, vector => [ map { 0 + $_ } @{ $entry->{vector} } ] };
  }
  return { model => $doc->{model} // '', dimensions => $dimensions, records => \%records };
}

sub _write_index {
  my ( $self, $name, $index ) = @_;
  $self->_write_yaml( $self->_index_file($name), $index );
}

sub vector_state {
  my ( $self, $name ) = @_;
  my $index = $self->_read_index($name);
  return {
    model      => $index->{model},
    dimensions => $index->{dimensions},
    hashes     => { map { $_ => $index->{records}{$_}{hash} } keys %{ $index->{records} } },
  };
}

sub reset_vectors {
  my ( $self, $name, $model, $dimensions ) = @_;
  $self->_index_file($name);
  $self->_throw( invalid_argument => 'dimensions must be a positive integer, got '.$self->_show($dimensions),
    [ { field => 'dimensions', reason => 'must be a positive integer' } ] )
    unless defined $dimensions && !ref $dimensions && $dimensions =~ /\A[1-9][0-9]*\z/;
  $self->_throw( invalid_argument => 'model must be text, got '.$self->_show($model),
    [ { field => 'model', reason => 'must be text' } ] )
    if ref $model;
  $self->_write_index( $name, {
    model      => defined $model ? ''.$model : '',
    dimensions => 0 + $dimensions,
    records    => {},
  } );
  return;
}

sub put_vector {
  my ( $self, $name, $id, $hash, $vector ) = @_;
  $self->_record_file( $self->_known_type_dir($name), $id );
  my $index = $self->_read_index($name);
  $self->_throw( invalid_argument => 'type "'.$name.'" has no vector index, reset_vectors comes first' )
    unless defined $index->{dimensions};
  $self->_throw( invalid_argument => 'hash must be text, got '.$self->_show($hash),
    [ { field => 'hash', reason => 'must be text' } ] )
    unless defined $hash && !ref $hash;
  $self->_throw( invalid_argument => 'vector must be a list of '.$index->{dimensions}.' numbers',
    [ { field => 'vector', reason => 'must be a list of '.$index->{dimensions}.' numbers' } ] )
    unless $self->_is_vector( $vector, $index->{dimensions} );
  $index->{records}{$id} = { hash => ''.$hash, vector => [ map { 0 + $_ } @$vector ] };
  $self->_write_index( $name, $index );
  return;
}

sub delete_vector {
  my ( $self, $name, $id ) = @_;
  $self->_record_file( $self->_known_type_dir($name), $id );
  my $index = $self->_read_index($name);
  return unless exists $index->{records}{$id};
  delete $index->{records}{$id};
  $self->_write_index( $name, $index );
  return;
}

sub nearest_vectors {
  my ( $self, $name, $vector, $limit, $ids ) = @_;
  my $index = $self->_read_index($name);
  $self->_throw( invalid_argument => 'limit must be a non-negative integer, got '.$self->_show($limit),
    [ { field => 'limit', reason => 'must be a non-negative integer' } ] )
    unless defined $limit && !ref $limit && $limit =~ /\A[0-9]+\z/;
  $self->_throw( invalid_argument => 'ids must be a list of record ids or undef',
    [ { field => 'ids', reason => 'must be a list or undef' } ] )
    if defined $ids && ref $ids ne 'ARRAY';
  return [] unless defined $index->{dimensions};
  $self->_throw( invalid_argument => 'vector must be a list of '.$index->{dimensions}.' numbers',
    [ { field => 'vector', reason => 'must be a list of '.$index->{dimensions}.' numbers' } ] )
    unless $self->_is_vector( $vector, $index->{dimensions} );

  my $records = $index->{records};
  my %seen;
  my @candidates = defined $ids
    ? grep { defined $_ && !ref $_ && exists $records->{$_} && !$seen{$_}++ } @$ids
    : keys %$records;

  my @scored = sort { $b->{score} <=> $a->{score} || $a->{id} cmp $b->{id} }
    map { { id => $_, score => $self->_cosine( $vector, $records->{$_}{vector} ) } } @candidates;
  splice @scored, $limit if @scored > $limit;
  return \@scored;
}

# Cosine similarity in plain Perl; a zero vector on either side scores 0.
sub _cosine {
  my ( $self, $x, $y ) = @_;
  my ( $dot, $xx, $yy ) = ( 0, 0, 0 );
  for my $i ( 0 .. $#$x ) {
    $dot += $x->[$i] * $y->[$i];
    $xx  += $x->[$i]**2;
    $yy  += $y->[$i]**2;
  }
  return $xx && $yy ? $dot / sqrt( $xx * $yy ) : 0;
}

1;
