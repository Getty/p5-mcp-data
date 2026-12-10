---
name: mcp-data-core
description: Use when working in MCP::Data (this repository), before changing code, tests, POD, README, dist.ini or cpanfile, or when checking how an AI client sees the server.
---

# MCP::Data: what the code does not tell you

- Purpose: a Perl MCP server through which an AI defines simple data types, stores records
  and queries them; a small database for an AI client. The backend is pluggable; the one
  that ships keeps one directory per type and one YAML file per record so a human can read
  and edit the data. (Source: the project owner.)
- Design: `docs/superpowers/specs/2026-12-09-mcp-data-design.md`. What its section
  "Nicht im ersten Bau" excludes (several writers on one directory, joins/OR, ref check on
  delete, HTTP, auth) is not a bug; a change there needs the owner. Config and REST API:
  `docs/superpowers/specs/2026-12-10-config-and-rest-api-design.md`.
- Protocol facts come from `docs/research/mcp-spec.md`, never from memory.

## Rules the code depends on

- **The client is an AI that must correct itself.** Every domain failure is a tool result
  with `isError` and text `code: head` plus one `- field: reason` line per detail, each
  detail once. Never a JSON-RPC error: that is why `inputSchema` carries only
  descriptions, no `type` and no `required` list (MCP::Server would answer a bare -32602);
  required parameters say `Required.` in their description instead.
- **Requests are untrusted.** Names and ids are checked against their pattern before any
  backend call; a record id may arrive as a whole JSON number and is used as its text.
- **No file path reaches the client** — not in errors, not in warnings. Engine errors
  pass through `MCP::Data::Embedder->error_text`, which removes file locations (a path
  inside the message text itself is still a known gap, k35); anything unexpected becomes
  the fixed `internal error` text and goes to stderr.
- Partial failures (an unreadable type or record, an index that failed to sync) are
  `warnings` entries `{id, reason}` in the result, never a failed tool.

## Checks

- `prove -lr t` (tests load their helpers from `t/lib` themselves) and
  `timeout 600 dzil test`. A new file is invisible to `dzil` until `git add`.
- When several agents work at once, run `dzil` in a `git clone` in your scratch folder,
  never in the repo dir.
- Mutant checks: run `perl -I<mutant>/lib -Ilib -It/lib t/x.t`. `prove -l -I<mutant>`
  loads the project's `lib` first and passes falsely.
- Live check as a real client sees it: write an `mcpServers` JSON with
  `perl -I<repo>/lib <repo>/bin/mcp-data --dir <scratch>/data`, then
  `claude -p "<task>" --mcp-config <file> --strict-mcp-config --allowedTools mcp__data`
  with stdin from `/dev/null`. Its report of what confused it is the input for new cards.

## Release path

Only `mcp-data-release-manager` commits; workers leave a staged tree and a report. The
repository has no remote and nothing goes to CPAN: the owner moves it to another machine
later. No push, tag or `dzil release` without the owner's word.
