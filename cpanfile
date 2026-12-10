requires 'perl', '5.020';

requires 'Digest::SHA';
requires 'JSON::MaybeXS';
requires 'MCP', '0.15';
requires 'Mojolicious', '9.49';
requires 'Moo';
requires 'namespace::clean';
requires 'Path::Tiny';
requires 'Test::More';
requires 'YAML::PP';

recommends 'Langertha', '0.505';

on test => sub {
  requires 'IPC::Run';
};
