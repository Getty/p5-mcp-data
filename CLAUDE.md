# MCP::Data

A Perl MCP server through which an AI defines, uses and queries simple data types, a
simplified database with a pluggable backend behind it. Becomes the CPAN distribution
`MCP-Data` (Dist::Zilla, `[@Author::GETTY]`).

## The agent team

Start Claude in this folder. The session you talk to hands the work to the right agent.

- `mcp-data-worker`: server code, data types, the backend interface and dependencies.
- `mcp-data-test-writer`: new tests, tests that show a bug, backend contract tests.
- `mcp-data-reviewer`: checks each finished card and runs the tests; changes nothing.
- `mcp-data-doc-writer`: POD and README.
- `mcp-data-researcher`: the MCP spec, other MCP servers and SDKs; writes findings to `docs/research/`.
- `mcp-data-release-manager`: commits reviewed work, keeps `Changes`, runs the release audit.

`OWNERS` is the authoritative write-path map. Work is tracked with karr (`karr board`); rules
in `.claude/rules/mcp-data-rules.md`. Nothing is pushed, released or posted without your word;
the repository has no remote.
