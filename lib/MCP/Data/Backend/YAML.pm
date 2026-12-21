package MCP::Data::Backend::YAML;
# ABSTRACT: A backend that keeps one directory per type and one YAML file per record

use Moo;
use Carp qw( croak );
use Encode qw( decode );
use Fcntl qw( LOCK_EX );
use MCP::Data::Embedder;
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

=synopsis

  use MCP::Data;
  use MCP::Data::Backend::YAML;

  my $backend = MCP::Data::Backend::YAML->new( dir => './data' );
  my $data    = MCP::Data->new( backend => $backend );

=description

The backend that ships with L<MCP::Data>: one directory per type, one YAML file per
record, so a human can read and edit the data with any text editor, and nothing needs a
database. It does L<MCP::Data::Role::Backend> and L<MCP::Data::Role::Backend::Vectors>;
the methods behave as documented there. L</DATA DIRECTORY> describes the files and how
to edit them by hand.

There is no cache. Every call reads the files, so a file changed by hand counts from the
next call on. A query reads all record files of the type and applies the
L<MCP::Data::Filter> in Perl; a similarity search compares vectors in plain Perl.

Every path is built from a type name or record id that passed
L<MCP::Data::Type/valid_name> or L<MCP::Data::Type/valid_id>, so no request reaches a
file outside the type's directory. The messages of the errors it throws name the type and
the record id, never a path.

=cut

has dir => (
  is       => 'ro',
  required => 1,
  coerce   => sub { path( $_[0] ) },
);

=head1 ATTRIBUTES

=attr dir

Required. The data directory, as a path string or L<Path::Tiny> object; it is stored as
L<Path::Tiny>. A relative path is taken from the current directory. The directory is
created, with its parents, when the backend is built.

=cut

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

# True while this object holds the write lock: a nested with_write_lock runs
# its code without locking again. rw: with_write_lock sets and clears it.
has _write_locked => (
  is      => 'rw',
  default => 0,
);

sub BUILD {
  my ( $self ) = @_;
  $self->dir->mkpath;
}

sub error_class { 'MCP::Data::Error' }
sub type_class  { 'MCP::Data::Type' }

=head1 METHODS

=method error_class

Returns C<MCP::Data::Error>, the class of the errors this backend throws. Where it reads
a type definition or checks a record, an exception that is no L<MCP::Data::Error> is not
turned into C<unreadable_type> or a warning but thrown on; every L<MCP::Data::Error> is, also
when this class is a subclass's own. A subclass can return its own.

=method type_class

Returns C<MCP::Data::Type>, the class that checks names and ids and that C<load_type>
builds. C<save_type> and C<find_records> take only an object of this class and throw
C<invalid_argument> for anything else. A subclass can return its own.

=cut

#### Write lock

sub with_write_lock {
  my ( $self, $code ) = @_;
  croak __PACKAGE__.'->with_write_lock needs a code reference' unless ref $code eq 'CODE';
  return $code->() if $self->_write_locked;
  # Locked by hand, not with Path::Tiny's locked option: that one goes on
  # without a lock where flock is not supported (docs/research/rest-api.md §5.2).
  # A data directory removed since BUILD comes back, as save_type's mkpath did before.
  $self->dir->mkpath;
  my $fh = $self->_lock_file->opena_raw;
  flock( $fh, LOCK_EX ) or croak __PACKAGE__.'->with_write_lock cannot lock the data directory: '.$!;
  $self->_write_locked(1);
  my $want = wantarray;
  my @result;
  my $ok = eval {
    @result = $want ? $code->() : defined $want ? scalar $code->() : do { $code->(); () };
    1;
  };
  my $err = $@;
  $self->_write_locked(0);
  close $fh;
  # die, not croak: the code's exception goes on unchanged, a text one too.
  die $err unless $ok;
  return $want ? @result : $result[0];
}

sub _lock_file {
  my ( $self ) = @_;
  return $self->dir->child('.lock');
}

=method with_write_lock

  my $id = $backend->with_write_lock( sub { $backend->create_record( 'contact', undef, $data ) } );

Runs the code under an exclusive C<flock> on the file C<.lock> in L</dir>, created when
missing, and returns what the code returns, in the caller's context. A data directory
removed since the backend was built is created again first, empty but for C<.lock>.
Every process that writes to the directory through this method waits for the others, so
two processes do not pick the same record id or overwrite each other's changes.
L<MCP::Data> runs every writing tool, and C<record_search>, inside it
(L<MCP::Data::Role::Backend/with_write_lock>).

The lock is released when the code returns or dies; an exception of the code is thrown
on. A call inside the code of another one on the same object runs its code at once,
without locking again. Two backend objects on one directory in one process exclude each
other like two processes, so the code of one must not call the other.

Throws, without running the code, when the lock cannot be taken, for instance on a file
system without C<flock>: no write runs unlocked. It throws too when C<.lock> cannot be
opened for writing: on a data directory the process may only read, unless a writable
C<.lock> is already there, and when C<.lock> itself is read-only. Since L<MCP::Data> runs
C<record_search> inside this method as well, that tool then fails with C<internal> like
the writing tools, unless a writable C<.lock> is already there: then it works only while
the vector index needs no write, and otherwise answers from the index there is with a
warning C<index not updated>. C<type_list>, C<type_get>, C<record_get> and C<record_query>
still work.

C<flock> is advisory: a person editing files by hand, or a program that does not take the
lock, is not held back. Over NFS it depends on the server's lock support. A data
directory on a network file system (NFS, SMB), and editing files by hand while a server
writes, are not supported.

=cut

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

# The *.yaml files of a type directory, as ( \@ids, \@misnamed ), each sorted as
# text: @ids are record ids, @misnamed the names before .yaml that are no valid
# id, a newline included. _type.yaml, _index.yaml, hidden files (a leading ".",
# macOS ._0001.yaml too), other files (notes, backups, temporary files) and
# directories are passed over.
sub _scan_records {
  my ( $self, $dir ) = @_;
  my ( @ids, @misnamed );
  for my $file ( grep { -f $_ } $dir->children ) {
    next if $file->basename =~ /\A\./;
    my ( $id ) = $file->basename =~ /\A(.+)\.yaml\z/s or next;
    next if $id eq '_type' || $id eq '_index';
    push @{ $self->type_class->valid_id($id) ? \@ids : \@misnamed }, $id;
  }
  return ( [ sort @ids ], [ sort @misnamed ] );
}

sub _record_ids {
  my ( $self, $dir ) = @_;
  my ( $ids ) = $self->_scan_records($dir);
  return $ids;
}

#### Files

# ( $doc ) or ( undef, $reason ); the reason names no path.
sub _read_yaml {
  my ( $self, $file ) = @_;
  my $raw = eval { $file->slurp_raw };
  return ( undef, 'cannot be read' ) unless defined $raw;
  my $text = eval { decode( 'UTF-8', $raw, Encode::FB_CROAK ) };
  return ( undef, 'is not valid UTF-8' ) unless defined $text;
  my @docs = eval { $self->_yaml->load_string($text) };
  return ( undef, 'is not valid YAML: '.$self->_yaml_reason($@) ) if $@;
  return ( undef, 'holds '.scalar(@docs).' YAML documents, expected one' ) unless @docs == 1;
  return ( $docs[0] );
}

# The parser's message in one line, cleaned as MCP::Data::Embedder->error_text
# cleans any foreign text: its "YAML" line quotes the file, which may hold a path (k35).
sub _yaml_reason {
  my ( $self, $err ) = @_;
  my $reason = join ' ', grep { !/\AWhere\s*:/ } split /\n/, ''.$err;
  $reason =~ s/\s+at \S+ line \d+\.?//g;
  $reason =~ s/\s+/ /g;
  $reason =~ s/\A\s+|\s+\z//g;
  return $self->_error_text_class->error_text($reason);
}

# The class whose error_text cleans a parser message.
sub _error_text_class { 'MCP::Data::Embedder' }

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
  $self->_throw( unreadable_type => 'definition of type "'.$name.'" '.$reason ) if defined $reason;
  # A broken stored definition is a broken file, not a wrong request: no
  # invalid_type or invalid_name reaches the client from here.
  my $type = eval { $self->type_class->from_definition($def) };
  if ( my $err = $@ ) {
    croak $err unless blessed $err && $err->isa('MCP::Data::Error');
    $self->_throw( unreadable_type => 'definition of type "'.$name.'" is not a valid type definition: '.$err->message );
  }
  $self->_throw( unreadable_type => 'definition of type "'.$name.'" names the type '.$self->_show( $type->name ) )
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

  my ( $ids, $misnamed ) = $self->_scan_records($dir);
  my ( @records, @warnings );
  for my $id (@$ids) {
    my $data = eval { $type->check_record( $self->_read_record( $dir->child( $id.'.yaml' ), $id ) ) };
    if ( my $err = $@ ) {
      croak $err unless blessed $err && $err->isa('MCP::Data::Error');
      push @warnings, { id => $id, reason => $err->message };
      next;
    }
    push @records, { id => $id, data => $data };
  }
  push @warnings, map { { id => $_, reason => 'file name is not a valid record id' } } @$misnamed;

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

=head1 DATA DIRECTORY

=head2 Directory layout

  data/
    .lock              the lock file of with_write_lock, empty
    contact/
      _type.yaml       the type definition
      _index.yaml      the vector index, only with an embedding
      0001.yaml        one record
      0002.yaml
    company/
      _type.yaml
      analytical.yaml

C<new> creates the data directory; L</with_write_lock> creates C<.lock> on its first
call, and the directory too when it was removed since C<new>. Removed while a server
runs, the directory comes back empty but for C<.lock> at the next writing tool or
C<record_search>; the reading tools do not create it, and C<type_list> fails with
C<internal> until then.

A directory is a type when its name is a valid type name and it holds a C<_type.yaml>.
Files next to the type directories, C<.lock> among them, are passed over. In a type directory, a file is a record when it is named C<< <id>.yaml >> and C<< <id> >>
is a valid record id; C<count_records> counts these files, readable or not. A file named
C<< <name>.yaml >> whose C<< <name> >> is no valid record id (C<Ada.yaml>, C<_notes.yaml>)
is no record either, but C<find_records> names it in its warnings, see
L</Editing files by hand>. Everything else in there (notes, backups, files that do not
end in C<.yaml>, hidden files whose name starts with C<.> such as the C<._0001.yaml>
macOS leaves behind, subdirectories) is passed over without a warning. The names
C<_type.yaml> and C<_index.yaml> are reserved; no record id can take them, since ids
never start with C<_>.

A type file holds the definition as L<MCP::Data::Type/to_definition> writes it:

  # data/contact/_type.yaml
  description: People we deal with
  fields:
    born:
      type: date
    company:
      ref_type: company
      type: ref
    name:
      required: true
      type: string
    zip:
      type: string
  name: contact

A record file holds only the fields, without id or type:

  # data/contact/0001.yaml
  born: 1815-12-10
  company: analytical
  name: Ada Lovelace
  zip: '01234'

The index file holds the model, the vector length and per record id the hash of the
embedded text and the vector:

  # data/contact/_index.yaml
  dimensions: 1536
  model: text-embedding-3-small
  records:
    '0001':
      hash: 9f2c...
      vector:
      - 0.0123
      - -0.0456

The index is derived data. A missing or broken C<_index.yaml> reads as an empty index,
a broken entry as no entry, and the next search builds it again (see
L<MCP::Data::Search>); deleting the file loses nothing.

=head2 YAML

Files are read and written as UTF-8 with L<YAML::PP> and its Core schema, one YAML
document per file. C<true> and C<false> are booleans; C<yes>, C<no> and C<on> are text.
Text that YAML would read back as something else (C<01234>, C<null>, C<~>, C<1e3>,
C<true>) is quoted when written. Keys are written sorted.

C<create_record> and C<update_record> pass the data through the type's
L<MCP::Data::Type/check_record> once more before they write it, so every value is written
as the YAML type of its field. Data that does not fit throws C<invalid_data> there.

Every file is written to a temporary file in the same directory first and then renamed
(C<spew_utf8> of L<Path::Tiny>), so an aborted write leaves the old file whole, and a
reader sees either the old or the new file. The methods themselves take no lock; several
processes can write to one directory when each runs its writes inside
L</with_write_lock>, as L<MCP::Data> does; on a data directory the process may only
read, that is what makes C<record_search> fail too (see there). A write that fails (a
full disk, no permission) is no domain error; L<MCP::Data> reports it as C<internal>.

=head2 Unreadable files

A record file, or a C<_type.yaml>, cannot be read when it

=over 4

=item *

cannot be opened (C<cannot be read>),

=item *

is not valid UTF-8 (C<is not valid UTF-8>),

=item *

is not valid YAML (C<is not valid YAML: ...> with the parser's reason, without a path),

=item *

holds no YAML document, as an empty file does, or more than one (C<holds 0 YAML
documents, expected one>),

=item *

or, for a record, holds no mapping of field names to values (C<is not a mapping of
fields>).

=back

The message starts with C<record "0007"> or C<definition of type "contact">. For a
record it is C<unreadable_record> from C<get_record>, a warning in C<find_records>. A
record that reads well but does not fit its type is passed by C<get_record> as it is and
is a warning in C<find_records>, with the reason C<check_record> gives. For a
C<_type.yaml> it is C<unreadable_type> from C<load_type>, which also throws it when the
file holds no valid definition (C<is not a valid type definition: ...>) or names another
type (C<names the type "...">).

=head2 Editing files by hand

=over 4

=item *

Quote text that looks like a number: YAML reads C<zip: 01234> as the number 1234, and a
C<string> field then holds C<"1234">. Write C<zip: '01234'>.

=item *

Write booleans as C<true> and C<false>; C<yes> is text and does not fit a C<boolean>
field. Dates can stay unquoted (C<born: 1815-12-10>); the Core schema reads them as
text.

=item *

Name a new record file after the id rule, C<^[a-z0-9][a-z0-9_-]{0,63}$> plus C<.yaml>:
lower case letters, digits, C<_> and C<->, starting with a letter or digit. A file such as
C<Ada.yaml> or C<my notes.yaml> is not a record: it is not counted, and C<record_query>
and C<record_search> name it in C<warnings> as
C<< { "id": "Ada", "reason": "file name is not a valid record id" } >>. That C<id> is the
file name without C<.yaml>, not a record id, so C<record_get> refuses it with
C<invalid_name>. Such a file does not stop C<type_define> from replacing the type's
definition.

=item *

Write only fields the type knows. A record file that cannot be read is
C<unreadable_record> for C<record_get> and C<record_update>. One that does not fit its
type is C<unreadable_record> for C<record_get>, and C<record_update> refuses it with
C<invalid_data> unless the change makes the whole record fit. C<record_query> and
C<record_search> skip either kind and name it in C<warnings> with the reason, and
C<type_define> refuses to replace the definition while one is there
(C<type_incompatible>).

=item *

The C<name> in C<_type.yaml> must equal the directory name. A C<_type.yaml> that cannot
be read, is no valid definition or names another type makes C<load_type> throw
C<unreadable_type>. Every tool that names that type then fails with C<unreadable_type>:
C<type_get>, C<type_define>, C<type_delete>, the record tools, and C<record_create> or
C<record_update> setting a ref field whose C<ref_type> it is. C<type_list> leaves the type
out and names it in C<warnings>; C<type_delete> of another type does the same and does
not see the refs of the broken type. Since C<type_define> and C<type_delete> refuse the
type too, fix or remove the file by hand.

=back

=head2 Record ids

Without an id from the client, C<create_record> takes the next number: the highest
all-digit id of 1 to 18 digits in the directory, plus one, padded to four digits
(C<0001>); after C<9999> comes C<10000>. Ids with letters and longer all-digit ids do not
count.

=head2 Deleting a type

C<delete_type> removes C<_type.yaml> and C<_index.yaml> only. The directory goes too
when nothing else is left in it; any other file stays, and the directory with it.

=cut
