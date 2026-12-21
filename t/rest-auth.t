use strict;
use warnings;
use Test::More;
use FindBin;
use lib $FindBin::Bin.'/lib';

use Encode qw( encode );
use Mojo::Util qw( b64_encode );

use MCP::Data::TestHelper qw( capture_stderr firma_definition );
use MCP::Data::TestREST qw( basic_header error_is notiz_definition rest_app );

# Authentication of the REST API (plan docs/superpowers/plans/2026-12-10-config-and-rest-api.md,
# Aufgabe 4 and Review-Fokus 2, 3; design docs/superpowers/specs/2026-12-10-config-and-rest-api-design.md,
# "REST-API"; RFC 6750, 7617, 9110 per docs/research/rest-api.md §4): keys as
# "Authorization: Bearer" or "X-API-Key", users as HTTP Basic; no or wrong
# credentials give 401 with one WWW-Authenticate challenge per configured kind;
# a read key may GET and query/search, every write gives 403 access_denied; no
# secret in any response or in stderr.

delete $ENV{MOJO_MCP_VERSION};

my %SECRET = (
  key_write  => 'kw-SecretAdmin-7Hq2xZ',
  key_read   => 'kr-SecretRead-9Lp4yW',
  pw_write   => 'pw-SecretFrank-3Zx8vU',
  pw_read    => 'pw-SecretLisa-5Vb1tS',
);

my %AUTH = (
  keys => [
    { name => 'admin',     key => $SECRET{key_write}, access => 'write' },
    { name => 'reporting', key => $SECRET{key_read},  access => 'read' },
  ],
  users => [
    { name => 'frank', password => $SECRET{pw_write}, access => 'write' },
    { name => 'lisa',  password => $SECRET{pw_read},  access => 'read' },
  ],
);

my %AS = (
  bearer_write => { Authorization => 'Bearer '.$SECRET{key_write} },
  bearer_read  => { Authorization => 'Bearer '.$SECRET{key_read} },
  header_write => { 'X-API-Key'   => $SECRET{key_write} },
  header_read  => { 'X-API-Key'   => $SECRET{key_read} },
  basic_write  => { Authorization => basic_header( frank => $SECRET{pw_write} ) },
  basic_read   => { Authorization => basic_header( lisa  => $SECRET{pw_read} ) },
);

# Every response is checked for every secret: status line, headers and body.
sub no_secret_in {
  my ( $t, $label ) = @_;
  local $Test::Builder::Level = $Test::Builder::Level + 1;
  my $text = $t->tx->res->to_string;
  my @found = grep { index( $text, $SECRET{$_} ) >= 0 } sort keys %SECRET;
  is_deeply( \@found, [], $label.': no secret in the response' );
}

sub req {
  my ( $t, $method, $url, $headers, @body ) = @_;
  $t->$method( $url => $headers => @body );
  no_secret_in( $t, uc( $method =~ s/_ok\z//r ).' '.$url );
  return $t;
}

sub challenges {
  my ( $t ) = @_;
  return join ', ', @{ $t->tx->res->headers->every_header('WWW-Authenticate') };
}

sub setup {
  my ( %arg ) = @_;
  my $s = rest_app( auth => \%AUTH, embedder => 1, %arg );
  for my $def ( firma_definition(), notiz_definition() ) {
    die 'type_define failed' unless $s->{data}->call_tool( type_define => $def )->{ok};
  }
  $s->{data}->call_tool( record_create => { type => 'firma', data => { name => 'ACME' } } );
  $s->{data}->call_tool( record_create => { type => 'notiz', data => { title => 'Apfel' } } );
  return $s;
}

#### 401 #######################################################################

subtest 'no credentials: 401 with a challenge per configured kind' => sub {
  my $s = setup();
  my $t = $s->{t};
  for my $url (qw( /types /types/firma /data/firma /data/firma/0001 /openapi.json )) {
    req( $t, get_ok => $url, {} );
    error_is( $t, 401, undef, 'GET '.$url.' without credentials' );
    my $challenges = challenges($t);
    like( $challenges, qr/\bBearer realm="[^"]+"/i, 'GET '.$url.': Bearer challenge' );
    like( $challenges, qr/\bBasic realm="[^"]+"/i,  'GET '.$url.': Basic challenge' );
    unlike( $challenges, qr/error=/, 'GET '.$url.': no error code when no credentials were sent (RFC 6750 §3.1)' );
  }
  req( $t, post_ok => '/data/firma', {}, json => { data => { name => 'X' } } );
  error_is( $t, 401, undef, 'POST without credentials' );
  is( $s->{data}->call_tool( record_query => { type => 'firma' } )->{result}{total}, 1, 'nothing was written' );
};

subtest 'challenges follow the configured kinds' => sub {
  my $keys_only = rest_app( auth => { keys => $AUTH{keys} } )->{t};
  req( $keys_only, get_ok => '/types', {} );
  error_is( $keys_only, 401, undef, 'keys only' );
  like( challenges($keys_only), qr/\bBearer realm=/i, 'keys only: Bearer challenge' );
  unlike( challenges($keys_only), qr/\bBasic\b/i, 'keys only: no Basic challenge' );

  my $users_only = rest_app( auth => { users => $AUTH{users} } )->{t};
  req( $users_only, get_ok => '/types', {} );
  error_is( $users_only, 401, undef, 'users only' );
  like( challenges($users_only), qr/\bBasic realm=/i, 'users only: Basic challenge' );
  unlike( challenges($users_only), qr/\bBearer\b/i, 'users only: no Bearer challenge' );

  # A key is no password and a password is no key.
  req( $keys_only, get_ok => '/types', { Authorization => basic_header( admin => $SECRET{key_write} ) } );
  error_is( $keys_only, 401, undef, 'keys only: a key as Basic password' );
  req( $users_only, get_ok => '/types', { Authorization => 'Bearer '.$SECRET{pw_write} } );
  error_is( $users_only, 401, undef, 'users only: a password as Bearer token' );
  req( $users_only, get_ok => '/types', { 'X-API-Key' => $SECRET{pw_write} } );
  error_is( $users_only, 401, undef, 'users only: a password as X-API-Key' );
};

subtest 'wrong, empty and malformed credentials: 401' => sub {
  my $t = setup()->{t};
  my @cases = (
    [ 'wrong Bearer key'            => { Authorization => 'Bearer kw-wrong' } ],
    [ 'Bearer key cut short'        => { Authorization => 'Bearer '.substr( $SECRET{key_write}, 0, -1 ) } ],
    [ 'Bearer key with more'        => { Authorization => 'Bearer '.$SECRET{key_write}.'x' } ],
    [ 'empty Bearer'                => { Authorization => 'Bearer ' } ],
    [ 'bare Bearer'                 => { Authorization => 'Bearer' } ],
    [ 'unknown scheme'              => { Authorization => 'Token '.$SECRET{key_write} } ],
    [ 'key without scheme'          => { Authorization => $SECRET{key_write} } ],
    [ 'wrong X-API-Key'             => { 'X-API-Key' => 'kw-wrong' } ],
    [ 'empty X-API-Key'             => { 'X-API-Key' => '' } ],
    [ 'wrong password'              => { Authorization => basic_header( frank => 'wrong' ) } ],
    [ 'password of another user'    => { Authorization => basic_header( frank => $SECRET{pw_read} ) } ],
    [ 'unknown user'                => { Authorization => basic_header( nobody => $SECRET{pw_write} ) } ],
    [ 'key name as user, key as pw' => { Authorization => basic_header( admin => $SECRET{key_write} ) } ],
    [ 'empty password'              => { Authorization => basic_header( frank => '' ) } ],
    [ 'Basic without colon'         => { Authorization => 'Basic '.b64_encode( 'frank'.$SECRET{pw_write}, '' ) } ],
    [ 'Basic that is no base64'     => { Authorization => 'Basic !!!' } ],
    [ 'empty Basic'                 => { Authorization => 'Basic ' } ],
  );
  for my $case (@cases) {
    my ( $label, $headers ) = @$case;
    req( $t, get_ok => '/types', $headers );
    error_is( $t, 401, undef, $label );
    like( challenges($t), qr/\b(?:Bearer|Basic)\b/i, $label.': WWW-Authenticate is set' );
  }
};

subtest 'a secret works only as what it is' => sub {
  my $t = setup()->{t};
  my @cases = (
    [ 'a password as Bearer'         => { Authorization => 'Bearer '.$SECRET{pw_write} } ],
    [ 'a password as X-API-Key'      => { 'X-API-Key' => $SECRET{pw_write} } ],
    [ 'a key as Basic user name'     => { Authorization => basic_header( $SECRET{key_write} => $SECRET{pw_write} ) } ],
    [ 'a key as Basic password'      => { Authorization => basic_header( frank => $SECRET{key_write} ) } ],
    [ 'the name of a user as Bearer' => { Authorization => 'Bearer frank' } ],
    [ 'user:password as Bearer'      => { Authorization => 'Bearer frank:'.$SECRET{pw_write} } ],
    [ 'user:password as X-API-Key'   => { 'X-API-Key' => 'frank:'.$SECRET{pw_write} } ],
    [ 'a word after the Bearer key'  => { Authorization => 'Bearer '.$SECRET{key_write}.' extra' } ],
    [ 'a word after the Basic data'  => { Authorization => basic_header( frank => $SECRET{pw_write} ).' extra' } ],
    [ 'two keys in one header'       => { Authorization => 'Bearer '.$SECRET{key_write}.' '.$SECRET{key_read} } ],
  );
  for my $case (@cases) {
    my ( $label, $headers ) = @$case;
    req( $t, get_ok => '/types', $headers );
    error_is( $t, 401, 'unauthorized', $label );
  }
};

subtest 'Authorization wins over X-API-Key' => sub {
  my $t = setup()->{t};
  req( $t, get_ok => '/types', { Authorization => 'Bearer wrong', 'X-API-Key' => $SECRET{key_write} } );
  error_is( $t, 401, 'unauthorized', 'a wrong Authorization, a right X-API-Key' );
  req( $t, get_ok => '/types', { Authorization => basic_header( frank => 'wrong' ), 'X-API-Key' => $SECRET{key_write} } );
  error_is( $t, 401, 'unauthorized', 'a wrong Basic, a right X-API-Key' );
  req( $t, get_ok => '/types', { Authorization => 'Bearer '.$SECRET{key_write}, 'X-API-Key' => 'wrong' } )
    ->status_is( 200, 'a right Authorization, a wrong X-API-Key' );
  req( $t, post_ok => '/data/firma', { Authorization => 'Bearer '.$SECRET{key_read}, 'X-API-Key' => $SECRET{key_write} },
    json => { data => { name => 'X' } } );
  error_is( $t, 403, 'access_denied', 'the access is that of Authorization, not of X-API-Key' );
};

subtest 'secrets with non-ASCII characters are compared as UTF-8' => sub {
  my %s = ( key => "Schl\x{FC}ssel-\x{E4}-\x{20AC}", user => "j\x{FC}rgen", pw => "p\x{E4}sswort-\x{F6}-\x{20AC}" );
  # Text from a configuration file is decoded text, flagged as such.
  my $latin = "p\x{E4}ss";
  utf8::upgrade($latin);
  my $t = rest_app( auth => {
    keys  => [ { name => 'uni', key => $s{key}, access => 'write' } ],
    users => [
      { name => $s{user}, password => $s{pw}, access => 'write' },
      { name => 'latin',  password => $latin, access => 'write' },
    ],
  } )->{t};
  my $bytes = sub { encode( 'UTF-8', $_[0] ) };
  $t->get_ok( '/types' => { Authorization => 'Bearer '.$bytes->( $s{key} ) } )->status_is( 200, 'key as UTF-8 bytes' );
  $t->get_ok( '/types' => { 'X-API-Key' => $bytes->( $s{key} ) } )->status_is( 200, 'X-API-Key as UTF-8 bytes' );
  $t->get_ok( '/types' => { Authorization => 'Basic '.b64_encode( $bytes->( $s{user}.':'.$s{pw} ), '' ) } )
    ->status_is( 200, 'user and password as UTF-8 bytes' );
  $t->get_ok( '/types' => { Authorization => 'Bearer '.$bytes->( $s{key} =~ s/\x{20AC}/e/r ) } );
  error_is( $t, 401, 'unauthorized', 'another key' );
  $t->get_ok( '/types' => { Authorization => 'Basic '.b64_encode( $bytes->("latin:p\x{E4}ss"), '' ) } )
    ->status_is( 200, 'a password with one umlaut as UTF-8 bytes' );
  $t->get_ok( '/types' => { Authorization => 'Basic '.b64_encode( "latin:p\xE4ss", '' ) } );
  error_is( $t, 401, 'unauthorized', 'the same text as Latin-1 bytes' );
};

#### Valid credentials #########################################################

subtest 'each kind of credentials works' => sub {
  my $t = setup()->{t};
  for my $who ( sort keys %AS ) {
    req( $t, get_ok => '/types', $AS{$who} )->status_is( 200, $who.': GET /types' );
    req( $t, get_ok => '/data/firma/0001', $AS{$who} )->status_is( 200, $who.': GET a record' )
      ->json_is( '/record/data/name' => 'ACME' );
  }
  # RFC 7235 / 9110 §11.1: the scheme name is case-insensitive.
  req( $t, get_ok => '/types', { Authorization => 'bearer '.$SECRET{key_read} } )->status_is( 200, 'scheme "bearer"' );
  req( $t, get_ok => '/types', { Authorization => 'BEARER '.$SECRET{key_read} } )->status_is( 200, 'scheme "BEARER"' );
  req( $t, get_ok => '/types', { Authorization => basic_header( lisa => $SECRET{pw_read} ) =~ s/\ABasic/basic/r } )
    ->status_is( 200, 'scheme "basic"' );
  # RFC 7617 §2: the password is everything after the first colon.
  my $s = rest_app( auth => { users => [ { name => 'colon', password => 'a:b:'.$SECRET{pw_read}, access => 'read' } ] } );
  req( $s->{t}, get_ok => '/types', { Authorization => basic_header( colon => 'a:b:'.$SECRET{pw_read} ) } )
    ->status_is( 200, 'a password with colons' );
};

subtest 'write access: every route' => sub {
  for my $who (qw( bearer_write header_write basic_write )) {
    my $s = setup();
    my $t = $s->{t};
    my $h = $AS{$who};
    req( $t, put_ok    => '/types/ort', $h, json => { fields => { name => { type => 'string' } } } )->status_is( 200, $who.': PUT /types/ort' );
    req( $t, post_ok   => '/data/firma', $h, json => { data => { name => 'B' } } )->status_is( 201, $who.': POST' );
    req( $t, put_ok    => '/data/firma/acme', $h, json => { data => { name => 'C' } } )->status_is( 201, $who.': PUT record' );
    req( $t, patch_ok  => '/data/firma/acme', $h, json => { data => { name => 'D' } } )->status_is( 200, $who.': PATCH' );
    req( $t, delete_ok => '/data/firma/acme', $h )->status_is( 200, $who.': DELETE record' );
    req( $t, delete_ok => '/types/ort', $h )->status_is( 200, $who.': DELETE /types/ort' );
    req( $t, post_ok   => '/data/firma/query', $h, json => {} )->status_is( 200, $who.': POST query' );
    req( $t, post_ok   => '/data/notiz/search', $h, json => { text => 'obst' } )->status_is( 200, $who.': POST search' );
  }
};

subtest 'read access: GET, query and search only' => sub {
  for my $who (qw( bearer_read header_read basic_read )) {
    my $s = setup( openapi => 1, swagger_ui => 1 );
    my $t = $s->{t};
    my $h = $AS{$who};
    req( $t, get_ok  => '/types', $h )->status_is( 200, $who.': GET /types' );
    req( $t, get_ok  => '/types/firma', $h )->status_is( 200, $who.': GET /types/firma' );
    req( $t, get_ok  => '/data/firma', $h )->status_is( 200, $who.': GET /data/firma' );
    req( $t, get_ok  => '/data/firma/0001', $h )->status_is( 200, $who.': GET a record' );
    req( $t, post_ok => '/data/firma/query', $h, json => { filter => { name => 'ACME' } } )
      ->status_is( 200, $who.': POST query' )->json_is( '/total' => 1 );
    req( $t, post_ok => '/data/notiz/search', $h, json => { text => 'obst' } )
      ->status_is( 200, $who.': POST search' )->json_is( '/records/0/id' => '0001' );
    req( $t, get_ok  => '/openapi.json', $h )->status_is( 200, $who.': GET /openapi.json' );
    req( $t, get_ok  => '/docs', $h )->status_is( 200, $who.': GET /docs' );

    my @writes = (
      [ put_ok    => '/types/ort',       json => { fields => { name => { type => 'string' } } } ],
      [ delete_ok => '/types/notiz' ],
      [ post_ok   => '/data/firma',      json => { data => { name => 'X' } } ],
      [ put_ok    => '/data/firma/acme', json => { data => { name => 'X' } } ],
      [ patch_ok  => '/data/firma/0001', json => { data => { name => 'X' } } ],
      [ delete_ok => '/data/firma/0001' ],
    );
    for my $w (@writes) {
      my ( $method, $url, @body ) = @$w;
      req( $t, $method => $url, $h, @body );
      error_is( $t, 403, 'access_denied', $who.': '.uc( $method =~ s/_ok\z//r ).' '.$url );
    }
    # Writes on things that do not exist are still refused for access, not 404.
    req( $t, delete_ok => '/data/nope/0099', $h );
    error_is( $t, 403, 'access_denied', $who.': DELETE in an unknown type' );

    my $data = $s->{data};
    ok( !$data->call_tool( type_get => { name => 'ort' } )->{ok}, $who.': ort not created' );
    ok( $data->call_tool( type_get => { name => 'notiz' } )->{ok}, $who.': notiz not deleted' );
    is( $data->call_tool( record_query => { type => 'firma' } )->{result}{total}, 1, $who.': no record written' );
    is( $data->call_tool( record_get => { type => 'firma', id => '0001' } )->{result}{record}{data}{name},
      'ACME', $who.': record unchanged' );
  }
};

subtest 'without keys and users: no authentication' => sub {
  my $t = rest_app()->{t};
  $t->get_ok('/types')->status_is(200);
  ok( !$t->tx->res->headers->header('WWW-Authenticate'), 'no challenge' );
  my $t2 = rest_app( auth => { keys => [], users => [] } )->{t};
  $t2->put_ok( '/types/ort' => json => { fields => { name => { type => 'string' } } } )->status_is(200, 'empty lists: open');
};

#### Secrets in the log ########################################################

subtest 'access log on stderr: names, never secrets' => sub {
  my $s = setup( openapi => 1 );
  my $t = $s->{t};
  my ( $log ) = capture_stderr( sub {
    $t->get_ok( '/types' => $AS{bearer_write} );
    $t->get_ok( '/data/firma/0001' => $AS{header_read} );
    $t->post_ok( '/data/firma' => $AS{basic_read} => json => { data => { name => 'X' } } );
    $t->get_ok( '/types' => { Authorization => 'Bearer '.$SECRET{key_write}.'x' } );
    $t->get_ok( '/types' => { Authorization => basic_header( frank => $SECRET{pw_write}.'x' ) } );
    $t->get_ok( '/types' => { Authorization => basic_header( nobody => $SECRET{pw_read} ) } );
    $t->get_ok( '/openapi.json' => $AS{basic_write} );
    1;
  } );
  my @found = grep { index( $log, $SECRET{$_} ) >= 0 } sort keys %SECRET;
  is_deeply( \@found, [], 'no secret on stderr' ) or diag($log);
  my @lines = split /\n/, $log;
  # Plan, Aufgabe 4: method, path, status and the name of the key or user.
  ok( ( grep { /\bGET\b/ && m{/types\b} && /\b200\b/ && /\badmin\b/ } @lines ), 'a line for GET /types 200 admin' )
    or diag($log);
  ok( ( grep { /\bPOST\b/ && m{/data/firma\b} && /\b403\b/ && /\blisa\b/ } @lines ), 'a line for POST /data/firma 403 lisa' )
    or diag($log);
  ok( ( grep { /\bGET\b/ && m{/types\b} && /\b401\b/ } @lines ), 'a line for a 401' )
    or diag($log);
};

done_testing;
