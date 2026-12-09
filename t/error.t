use strict;
use warnings;
use Test::More;
use Scalar::Util qw( blessed );

use MCP::Data::Error;

my $err;
eval {
  MCP::Data::Error->throw(
    code    => 'unknown_type',
    message => 'no such type "x"',
  );
  1;
} or $err = $@;

ok( blessed($err) && $err->isa('MCP::Data::Error'), 'throw dies with an MCP::Data::Error object' );
is( $err->code, 'unknown_type', 'code' );
is( $err->message, 'no such type "x"', 'message' );
is( "$err", 'unknown_type: no such type "x"', 'stringifies to "code: message"' );

my $details = [ { field => 'name', reason => 'is required' } ];
my $with_details;
eval {
  MCP::Data::Error->throw(
    code    => 'invalid_data',
    message => 'name: is required',
    details => $details,
  );
  1;
} or $with_details = $@;

is( $with_details->code, 'invalid_data', 'code with details' );
is_deeply( $with_details->details, $details, 'details carried through' );

done_testing;
