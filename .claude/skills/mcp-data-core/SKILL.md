---
name: mcp-data-core
description: Use when working in MCP::Data (this repository), before changing code, tests, POD, dist.ini or cpanfile: purpose, planned layout, commands and the release path of the distribution.
---

# MCP::Data: what the code does not tell you

- Purpose: MCP::Data is a Perl MCP server through which an AI uses simple data types:
  define them, store records, query them; a simplified database. What holds the data is
  pluggable: a backend interface behind the server, so any store can sit behind it.
  (Source: the project owner, 2026-12-09.)
- State: new project, no code and no tests yet; no `dist.ini` yet. It becomes a CPAN
  distribution `MCP-Data` built with Dist::Zilla `[@Author::GETTY]`; creating `dist.ini`
  is the first card (skill `getty-perl-distribution` if installed, else
  `perl-release-dist-ini`).
- Planned layout (CPAN default): `lib/MCP/Data.pm` and below, tests in `t/`, deps in
  `cpanfile`, `Changes` with a `{{$NEXT}}` section.
- Check: `prove -lr t`; once `dist.ini` exists also `dzil test`. No tests yet: the first
  code card brings its tests.
- The MCP protocol itself is outside knowledge: claims about the spec or other MCP
  servers come from `mcp-data-researcher` findings in `docs/research/`, not from memory.
- Commits: only `mcp-data-release-manager` commits; workers leave a commit-ready tree.
  No push, tag or `dzil release` without the owner's word; the repository has no remote.
