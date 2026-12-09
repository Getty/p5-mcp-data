# MCP spec, Perl building blocks, prior art, CPAN modules (card k1)

Researched 2026-12-09 by mcp-data-researcher. Basis for k3 (design) and the build plan.
Findings and recommendations are kept apart: sections 1-5 are findings, section 6 is
the researcher's recommendation (a choice of mine, not the maintainer's requirement).

## Evidence labels

- `documented (URL)`: read on the named page.
- `checked in source (repo, commit, file:line)`: read in source at a fixed commit.
- `executed (command, output)`: run here; the code was my own throwaway script, kept outside the repo.
- `assumed`: not verified; stated as such.

The card asked for "verified in source / documented / inferred"; `checked in source` is
"verified in source", `assumed` is "inferred".

Spec pages below are on `https://modelcontextprotocol.io/specification/2026-07-28/...`
(short form: spec/...). Spec tag `2026-07-28` = commit `5f5440bb26a62e2cf3440b92da5a667efa03b267`
(modelcontextprotocol/modelcontextprotocol, committed 2026-07-28T16:44:35Z, via the GitHub
tags and commits API). The tagged `schema/2026-07-28/schema.ts` was downloaded at that
commit into a scratch folder and read as data.

---

## 1. MCP specification

### 1.1 Current revision and what is still negotiated

| Fact | Evidence |
|---|---|
| Current revision is `2026-07-28`; 2025-11-25 and earlier are "Final" in the sense of past revisions. | documented (https://modelcontextprotocol.io/docs/2026-07-28/learn/versioning.md: "The **current** protocol version is 2026-07-28") |
| Tags in the spec repo, newest first: `2026-07-28`, `2026-07-28-RC`, `2025-11-25`, `2025-11-25-RC`, `2025-06-18`, `2025-03-26`. No newer final revision exists as of today; a `draft` tree exists beside it. | executed (`curl https://api.github.com/repos/modelcontextprotocol/modelcontextprotocol/tags`); documented (https://modelcontextprotocol.io/llms.txt lists `/specification/draft/`) |
| Revisions are `YYYY-MM-DD` of the last backwards-incompatible change. | documented (docs/2026-07-28/learn/versioning.md) |
| 2026-07-28 splits implementations into "Modern" (per-request metadata, 2026-07-28+) and "Legacy" (`initialize` handshake, 2025-11-25 and earlier); a "dual-era" server may serve both. | documented (spec/basic/versioning.md, "Terminology") |
| Official SDKs adopt revisions "on their own schedules". Python SDK v2.3.0 (2026-10-02) release notes speak of "2026-07-28 clients" and of `Client(mode="auto")` settling on `2025-11-25`, i.e. current SDK clients deal with both eras. TypeScript SDK v2.5.0 (2026-12-08) ships a `@modelcontextprotocol/server-legacy` package (name only, contents not read). | documented (https://modelcontextprotocol.io/docs/2026-07-28/sdk.md; https://api.github.com/repos/modelcontextprotocol/python-sdk/releases, https://api.github.com/repos/modelcontextprotocol/typescript-sdk/releases) |
| Which revision a specific shipping client (Claude Desktop, Claude Code, Cursor, ...) sends today. | NOT checked. `assumed`: a mix; legacy `initialize` clients are still common because SDKs lag. See open question Q1. |

### 1.2 What changed over the last three revisions that matters to a tools-only server

2025-06-18 vs 2025-03-26 (documented, https://modelcontextprotocol.io/specification/2025-06-18/changelog.md):
JSON-RPC batching removed; structured tool output (`outputSchema`, `structuredContent`) added;
`MCP-Protocol-Version` header required on HTTP after init; resource links in tool results;
`title` field added beside `name`; servers classed as OAuth resource servers.

2025-11-25 vs 2025-06-18 (documented, https://modelcontextprotocol.io/specification/2025-11-25/changelog.md):
icons on tools/resources; guidance on tool names (SEP-986); input validation errors "should be
returned as Tool Execution Errors rather than Protocol Errors to enable model self-correction"
(SEP-1303); JSON Schema 2020-12 is the default dialect (SEP-1613); Origin mismatch must give HTTP
403; experimental tasks; SSE polling/resumption.

2026-07-28 vs 2025-11-25 (documented, spec/changelog.md), the breaking ones:
1. Stateless: `initialize` / `notifications/initialized` removed; every request carries
   `_meta["io.modelcontextprotocol/protocolVersion"]` and `_meta["io.modelcontextprotocol/clientCapabilities"]` (SEP-2575).
2. `Mcp-Session-Id` and protocol-level sessions removed; `tools/list` must not vary per connection (SEP-2567).
3. New mandatory `server/discover` (SEP-2575).
4. `ping`, `logging/setLevel`, `notifications/roots/list_changed` removed; Roots, Sampling, Logging deprecated.
5. HTTP GET stream and `resources/subscribe` replaced by `subscriptions/listen` (a POST whose response is a long-lived SSE stream). SSE resumability (`Last-Event-ID`) removed.
6. Every result carries a required `resultType` (`"complete"` or `"input_required"`) (SEP-2322, "multi round-trip requests", replaces server-initiated requests).
7. Tasks moved out of core into an extension `io.modelcontextprotocol/tasks`.
8. `ttlMs` and `cacheScope` required on `server/discover`, `tools/list`, `prompts/list`, `resources/list`, `resources/read`, `resources/templates/list` results.
9. Required HTTP headers `Mcp-Method` and `Mcp-Name` on POST; optional `x-mcp-header` mirroring of tool parameters into `Mcp-Param-*` headers (SEP-2243).
10. Error codes: `-32020` HeaderMismatch, `-32021` MissingRequiredClientCapability, `-32022` UnsupportedProtocolVersion; resource-not-found moved from `-32002` to `-32602`.
11. `inputSchema`/`outputSchema` may use any JSON Schema 2020-12 keyword; `structuredContent` may be any JSON value (SEP-2106).
12. Servers SHOULD return `tools/list` in deterministic order.

### 1.3 Minimum a tools-only server must implement (2026-07-28)

All below documented; page given per item.

- Base protocol, versioning and message patterns: "All implementations MUST support the base protocol, versioning, and the message patterns" (spec/basic/index.md).
- JSON-RPC 2.0; request ids are string or integer, never null; results MUST contain `resultType` (spec/basic/index.md).
- Per-request `_meta`: `protocolVersion` and `clientCapabilities` required; a request missing either is rejected with `-32602` (HTTP 400). `clientInfo` is optional on the client; the server SHOULD put `io.modelcontextprotocol/serverInfo` into every result's `_meta` (spec/basic/index.md, "_meta").
- Unsupported version: error `-32022` with `data: {supported: [...], requested: "..."}` (spec/basic/versioning.md); HTTP status 400.
- `server/discover` MUST be implemented. Result: `resultType`, `supportedVersions`, `capabilities` (e.g. `{"tools":{}}`), `_meta` serverInfo, optional `instructions`, `ttlMs`, `cacheScope` (spec/server/discover.md).
- Servers that support tools MUST declare the `tools` capability (`listChanged` optional) and answer `tools/list` (spec/server/tools.md).
- `tools/call` returns `{resultType:"complete", content:[...], structuredContent?, isError?}` (spec/server/tools.md; CallToolResult in schema.ts at the pinned commit).
- Transports: stdio and/or Streamable HTTP. Nothing says both are required; the base page only requires base protocol, versioning, patterns. `assumed`: a useful server offers stdio at least, since local clients launch it as a subprocess.

Not required for a tools-only server (documented as optional or deprecated): resources, prompts, completion, `subscriptions/listen` (only if `listChanged` is declared), tasks extension, roots/sampling/logging (deprecated), authorization (SHOULD for HTTP, SHOULD NOT for stdio; spec/basic/index.md "Auth").

### 1.4 `tools/list` and `tools/call` shapes

Documented, spec/server/tools.md and `Tool` / `ToolAnnotations` / `CallToolResult` in schema.ts at commit 5f5440b.

`tools/list` result: `{resultType:"complete", tools:[Tool...], nextCursor?, ttlMs, cacheScope}`.

`Tool` fields: `name`, `title?`, `description?`, `icons?`, `inputSchema` (required, `type:"object"` at the root, 2020-12 by default; `{"type":"object","additionalProperties":false}` is the recommended empty-parameter schema), `outputSchema?` (any JSON Schema 2020-12), `annotations?`, `_meta?`. Display-name precedence: `title`, then `annotations.title`, then `name`.

Tool names (all SHOULD): 1-128 characters, case-sensitive, only `A-Z a-z 0-9 _ - .`, unique per server.

`ToolAnnotations` (checked in source: modelcontextprotocol/modelcontextprotocol @ 5f5440b, schema/2026-07-28/schema.ts:1912-1954):

| Field | Meaning | Default |
|---|---|---|
| `title` | display title | none |
| `readOnlyHint` | tool does not modify its environment | false |
| `destructiveHint` | may do destructive updates (only meaningful when `readOnlyHint` is false) | true |
| `idempotentHint` | same args repeated have no additional effect (only meaningful when not read-only) | false |
| `openWorldHint` | interacts with an open world of external entities | true |

The spec says clients MUST treat annotations as untrusted unless the server is trusted (spec/server/tools.md). So they are UI hints, never a security boundary.

`tools/call` params: `name`, `arguments`, plus `_meta`; on retry after an interim result also `inputResponses` and `requestState`.

Result: `content` (required array of `text`, `image`, `audio`, `resource_link`, `resource` blocks), `structuredContent?` (any JSON value, must conform to `outputSchema` if one is declared: "Servers MUST provide structured results that conform"; for backward compatibility the server SHOULD also put the serialized JSON into a text block), `isError?` (absent means false).

Errors (documented, spec/server/tools.md "Error Handling"):
- Protocol errors, JSON-RPC `error`: unknown tool, malformed request, server errors. Unknown tool is `-32602`.
- Tool execution errors, a normal result with `isError: true`: API failures, **input validation errors**, business logic errors. Clients SHOULD show these to the model for self-correction. The schema doc for `CallToolResult.isError` repeats that tool-originated errors belong in the result "not as an MCP protocol-level error", otherwise the LLM cannot see and correct them.
- Servers MUST validate all tool inputs, rate-limit, sanitize outputs (spec/server/tools.md, "Security Considerations").

Pagination (documented, spec/server/utilities/pagination.md): opaque `cursor`, `nextCursor` absent on the last page, page size chosen by the server, invalid cursor SHOULD give `-32602`; clients MUST treat an empty-string cursor as a valid cursor. `tools/list` supports it; it is optional for a server to ever return a `nextCursor`.

Stateful tools (non-normative, spec/server/tools.md "Stateful Tools"): with no sessions, cross-call state is held behind explicit handles that the model passes as ordinary arguments; a call with an expired handle should return a tool execution error. This matters for MCP::Data: a "type" name or record id is such a handle, nothing may depend on connection identity.

JSON Schema rules (documented, spec/basic/index.md "JSON Schema Usage"): default dialect 2020-12, implementations MUST support 2020-12 and handle other `$schema` values by returning an error for unsupported dialects; MUST NOT auto-dereference `$ref` to a network URI; SHOULD bound composition keywords and depth. This applies to MCP::Data if user-defined type schemas are handed back through `inputSchema`/`outputSchema`.

### 1.5 Resources in brief

Documented, spec/server/resources.md. Declared with `capabilities.resources` (`listChanged`, `subscribe` optional). Methods: `resources/list` (paginated, cacheable), `resources/read` (params `uri`, result `contents[]` with `text` or `blob`), `resources/templates/list` (RFC 6570 URI templates). Not found: MUST be `-32602`, MUST NOT be an empty `contents` array; clients SHOULD still accept legacy `-32002`. Resource sets MUST NOT vary per connection. Resources are application-driven (the host decides), tools are model-driven; for an AI client that mostly calls tools, resources are a secondary view (for example one resource per type definition). `assumed`: many clients surface tools far more reliably than resources.

### 1.6 Transports

stdio (documented, spec/basic/transports/stdio.md): client launches the server as a subprocess; one JSON-RPC message per line, no embedded newlines; server MUST NOT write anything but MCP messages to stdout; stderr is free for logs; server SHOULD exit when stdin closes; server MUST NOT send JSON-RPC requests (only responses and request-related notifications). Cancellation arrives as `notifications/cancelled`.

Streamable HTTP (documented, spec/basic/transports/streamable-http.md):
- One endpoint that accepts POST; every JSON-RPC message is its own POST; client sends `Accept: application/json, text/event-stream`.
- Server answers a request with either `application/json` or an SSE stream scoped to that request; notification POSTs get `202`.
- Required request headers: `MCP-Protocol-Version` (must match `_meta`), `Mcp-Method`, `Mcp-Name` (for `tools/call`, `resources/read`, `prompts/get`); mismatch gives `400` and `-32020`.
- Unknown method: `404` with `-32601`. Unsupported version: `400` with `-32022`.
- Servers MUST validate `Origin` (invalid gives `403`) and SHOULD bind localhost only when running locally.
- GET and DELETE: a modern-only server SHOULD answer `405`; `Mcp-Session-Id` and `Last-Event-ID` are ignored.
- Closing the SSE stream is the cancellation signal.
- HTTP+SSE (2024-11-05) transport is Deprecated.

### 1.7 Legacy (2025-11-25) handshake, for compatibility

Documented, https://modelcontextprotocol.io/specification/2025-11-25/basic/lifecycle.md: client sends `initialize` `{protocolVersion, capabilities, clientInfo}`; server answers `{protocolVersion, capabilities, serverInfo, instructions?}` echoing the client's version if supported, otherwise its own latest; client then sends `notifications/initialized`. Over HTTP the version then travels in `MCP-Protocol-Version`. A dual-era server picks the era by how the client opens (spec/basic/versioning.md): a request with modern `_meta` is served statelessly, an `initialize` selects legacy semantics for the stdio process or the HTTP session.

---

## 2. Perl building blocks on CPAN

### 2.1 The `MCP` distribution (Mojolicious-based, by SRI)

| Fact | Evidence |
|---|---|
| Installed: `MCP` 0.15 in the user's local::lib (`perldoc -l` itself is unavailable, the `perl-doc` package is missing; located via `perl -MMCP::Server -e 'print $INC{"MCP/Server.pm"}'`). | executed (`perl -MMCP -e 'print $MCP::VERSION'` prints `0.15`) |
| Latest on CPAN: `MCP-0.15`, released 2026-07-30, author SRI, status latest, MIT. So installed equals latest. | executed (`curl https://fastapi.metacpan.org/v1/release/MCP`) |
| The installed files `Server.pm`, `Tool.pm`, `Server/Transport/HTTP.pm`, `Server/Transport/Stdio.pm`, `Server/Legacy.pm`, `Constants.pm` are byte-identical to repo `mojolicious/mojo-mcp` tag `v0.15` = commit `82241ef4c249e89fef7ef20aecfdca57b20de7e9`. Citations below use that commit. | executed (`cmp` of each file against the raw file at that commit: all "same") |
| Upstream default branch has moved on after 0.15 (a commit dated 2026-12-05 exists). Unreleased changes were not examined. | executed (commits API); not checked beyond that |
| Implements spec `2026-07-28` by default: `PROTOCOL_VERSION => $ENV{MOJO_MCP_VERSION} \|\| '2026-07-28'`, `SUPPORTED_VERSIONS = [PROTOCOL_VERSION]`. | checked in source (mojo-mcp @ 82241ef, lib/MCP/Constants.pm:19, :23) |
| 0.15 Changes: "Updated to MCP protocol revision 2026-07-28 ... breaking change for every user of this module"; removed sessions and `Mcp-Session-Id`; added `server/discover`, `subscriptions/listen`, multi-round tool requests (`input_required`, state sealed with HMAC-SHA256), `x-mcp-header` validation, `origins`, cache hints, `resultType`, JSON Schema 2020-12; 0.13 switched from JSON::Validator to JSON::Schema::Tiny. | checked in source (mojo-mcp @ 82241ef, Changes) |
| Runtime deps (direct): `Mojolicious >= 9.41`, `JSON::Schema::Tiny >= 0.034`, `CryptX >= 0.087`, `IPC::Run >= 20231003.0`, perl >= 5.020. | executed (installed `MYMETA.json` of MCP-0.15; metacpan release API agrees) |
| Local environment: perl 5.40.1, Mojolicious 9.49 (CPAN has 9.55), JSON::Schema::Tiny 0.034 (CPAN has 0.038), all MCP deps installed. | executed (module version probe) |

**Tool-definition API** (checked in source, mojo-mcp @ 82241ef):
`$server->tool(name => ..., description => ..., input_schema => {...}, output_schema => {...}, annotations => {...}, code => sub ($tool, $args) {...})` (lib/MCP/Server.pm `sub tool`; attributes in lib/MCP/Tool.pm:16-23). Helpers on the tool: `text_result($text, $is_error)`, `structured_result($data)` (validates against `output_schema`, sets `structuredContent` plus a JSON text block), `image_result`, `audio_result`, `resource_link_result`. `code` may return a `Mojo::Promise`. `$server->resource(...)` and `$server->prompt(...)` exist. `MCP::Server` emits a `tools` event with the tool list and the request context before listing and calling (Server.pm:334-336 `_tools`; same for prompts and resources), so a server can rewrite the list per request; useful for dynamic per-type tools, but the spec requires the list not to vary per connection.

**Transports** (checked in source): stdio via `$server->to_stdio` (Transport/Stdio.pm, synchronous line loop, "strictly in order"); Streamable HTTP via `$server->to_action(...)` which returns a Mojolicious action (`Transport/HTTP.pm`), with optional `auth` callback, `origins`, `streaming` (default 0), `heartbeat`. HTTP answers GET/DELETE with 405 (HTTP.pm, `handle_request`).

**Async model**: Mojolicious/`Mojo::IOLoop` and `Mojo::Promise`; tool code may return a promise (`Server.pm _respond`). stdio is a blocking in-order loop; a tool call blocks the loop and `notifications/cancelled` can only cancel a subscription (Transport/Stdio.pm POD, `_cancel`). HTTP runs inside Mojolicious (prefork servers fine; per-request progress/log notifications stream on the response).

**Gaps against the current spec, and behaviours a design must know** (each executed with a throwaway server on installed 0.15 over stdio, unless a source line is given):

1. Input that fails the tool's `input_schema` returns JSON-RPC error `-32602` with the bare message `Invalid arguments` and no detail. Output: `{"error":{"code":-32602,"message":"Invalid arguments"},"id":3,...}` for `n:"x"` against `n:integer`. Spec (2025-11-25 onward) says input validation errors are tool execution errors (`isError:true`) so the model can self-correct. Source: Server.pm:178 (`_jsonrpc_error(INVALID_PARAMS, 'Invalid arguments', ...)`). Consequence: a model gets no hint which field was wrong.
2. A tool that `die`s is answered `-32603` "Internal error"; the message goes only to the log (stderr): `kaboom` appeared on stderr, the client saw `{"code":-32603,"message":"Internal error"}`. Source: Server.pm:284 `_internal_error`. Consequence: the tool code must catch its own errors and return `text_result($msg, 1)` to make `isError:true` results.
3. No pagination for `tools/list`: `cursor:"zzz"` was ignored and the full list returned; there is no `nextCursor` anywhere in the module (`grep cursor` over lib/ finds nothing). Fine for a small fixed tool surface; matters only if tools were generated per user type.
4. `tools/list` entries carry `name`, `description`, `inputSchema`, `outputSchema?`, `annotations?` only; no `title` and no `icons` (Server.pm:184-199). Annotations are passed through untouched, `{}` is omitted.
5. Default HTTP `Origin` check is off: `_check_origin` returns true when `origins` is unset (HTTP.pm:93-97). The spec says servers MUST validate `Origin`. A server on HTTP has to set `origins`. `auth` is also off unless provided.
6. Legacy fallback is process-sticky on stdio: `$legacy ||= legacy_request(undef, $request)` (Transport/Stdio.pm:27). A request without `_meta` (the executed probe: id 6) is served as legacy `2025-11-25`, where the spec says a modern request lacking the fields is `-32602`; and once legacy is set, later modern requests are no longer validated (id 9 with `protocolVersion:"1900-01-01"` returned a normal result after id 6, but returned `-32022` with `supported:["2026-07-28"]` when sent alone). Also executed: `initialize` with `protocolVersion:"2025-06-18"` was answered with `protocolVersion:"2025-11-25"`, `capabilities:{"tools":{}}`, no `listChanged`. The POD calls `MCP::Server::Legacy` "a temporary convenience [that] will be removed again in a future release" (Server/Legacy.pm POD).
7. Modern checks do work in isolation (executed): unsupported version gives `-32022` with `data.supported`/`data.requested`; missing `clientCapabilities` gives `-32602`; unknown method gives `-32601`.
8. `server/discover` result includes `supportedVersions`, `capabilities` with `tools:{listChanged:true}` only when a streaming transport is set (else `{}`), `instructions` if set, `resultType`, `ttlMs:0`, `cacheScope:"public"`, and serverInfo (executed).
9. stdio handles one request at a time; a slow tool blocks everything behind it (Transport/Stdio.pm `handle_requests` loop). Relevant if a backend query is slow.
10. Scopes: per-tool `scopes` give per-request filtering of `tools/list` and `-32602`/403 errors for others (Server.pm:232 `_check_scope`, :184-199); not examined further.

### 2.2 Alternatives on CPAN (all verified to exist; only version strings in source examined)

| Distribution | Version, date | Spec revision | Model | Verdict |
|---|---|---|---|---|
| `Net::Async::MCP::Server` (GETTY) | 0.003, 2026-10-19 | 2026-07-28 default; opt-in `legacy_compat` for 2025-11-25 stdio clients (its Changes) | IO::Async, Future::AsyncAwait, JSON::MaybeXS, Plack/HTTP::Server::PSGI (cpanfile); stdio and Streamable HTTP | Written by the project maintainer; async on IO::Async. Newer, less used; changelog shows fixes for the same gaps listed above (input errors as 400/-32602 detail, x-mcp-header enforcement). |
| `AnyEvent::MCP` (MLEHMANN) | 0.93, 2026-12-06 | server code handles `initialize` and `server/discover` (both eras) | AnyEvent | Large dist that bundles many ready-made servers; AnyEvent based. |
| `Catalyst::Plugin::MCP` (PENFOLD) | 0.003, 2026-07-16 | 2025-06-18 only (grep of source and Changes) | Catalyst | Predates the stateless revision; unsuitable as a base. |
| `Acme::MCP` (SANKO) | v1.0.1, 2026-01-30 | 2024-11-05 only | n/a | Toy ("Cheap MCP server"), obsolete revision. |
| `MCP::Server::KnowledgeStore` (WATERKIP) | 0.001, 2026-08-28 | not examined | plugin-based | An application, not a framework. |
| `Net::Async::MCP` (GETTY) | 0.007 | not examined | client only | Client; installed locally 0.004. |

Evidence: executed (MetaCPAN release search `curl -X POST https://fastapi.metacpan.org/v1/release/_search`; tarballs from cpan.metacpan.org unpacked into a scratch folder and grepped for dates and method names, never run). The spec-revision column for `Net::Async::MCP::Server` and `AnyEvent::MCP` comes from changelog text and grep hits, not from running them.

Local installed MCP-related distributions: `MCP` 0.15, `MCP-K8s` 0.002 (a server built on it, by GETTY), `Net-Async-MCP` 0.004 (client). Others above are not installed. `MCP::Run` 0.107 (GETTY) depends on `MCP >= 0.15`, which shows an existing downstream user of this base (executed, MetaCPAN dependency list).

---

## 3. Prior art: how data/database MCP servers cut their tool surface

Sources: modelcontextprotocol/servers @ `e849e7cd19678b358ec1cd0465a74e122b6443c1` (src/memory/index.ts); modelcontextprotocol/servers-archived @ `9be4674d1ddf8c469e6461a27a337eeb65f76c2e` (src/postgres/index.ts, src/sqlite/src/mcp_server_sqlite/server.py). Files downloaded at those commits into a scratch folder, read as data, not run. The archived repo's README says it is "archived and no longer maintained" (checked in source). The Supabase page is a vendor docs page (documented).

### 3.1 Reference `memory` server (knowledge graph), still maintained

Nine tools (checked in source, src/memory/index.ts `registerTool` calls, lines 1919-2274): `create_entities`, `create_relations`, `add_observations`, `delete_entities`, `delete_observations`, `delete_relations`, `read_graph`, `search_nodes`, `open_nodes`.
- Write tools take arrays (`relations: [...]`), so one call can store many items.
- Every tool has `title`, `inputSchema`, `outputSchema`, and all four annotation hints set (e.g. `delete_relations`: `readOnlyHint:false, destructiveHint:true, idempotentHint:true, openWorldHint:false`).
- Results carry both `content` text (JSON) and `structuredContent`.
- Descriptions tell the model when to choose which tool: `read_graph` says "The result grows with the graph, so use this only when you need everything; prefer search_nodes ... and open_nodes"; `open_nodes` says "Names that do not exist are skipped".
- Query model is deliberately small: keyword search (case-insensitive over name, type, observations), exact-name open, whole-graph read with optional `entityTypes` filter and `observationLimit`. No filter language.
- Size limits come from environment variables (`MEMORY_MAX_ENTITIES`, `MEMORY_MAX_RELATIONS`, `MEMORY_MAX_FILE_BYTES`, ...; index.ts:243-273), invalid values stop startup.
- Found no `isError` use in the file (grep): failures are not reported through result errors there.

### 3.2 Archived `sqlite` server

Six tools (checked in source, server.py:246-298): `read_query`, `write_query`, `create_table`, `list_tables`, `describe_table`, `append_insight`. Free-form SQL; guards are string-prefix checks (`startswith("SELECT")`, server.py:346-358), which are not a security boundary. Errors are returned as plain text (`"Database error: ..."`, `"Error: ..."`) without `isError` (server.py:366-369), so the client cannot tell failure from data. Results are `list[dict]` text with no row limit seen.

### 3.3 Archived `postgres` server

One tool `query` ("Run a read-only SQL query"), input `{sql: string}`, run inside `BEGIN TRANSACTION READ ONLY` then `ROLLBACK` (pg.ts:98-125). Read-only enforced by the database, not by parsing. It sets `isError:false` on success and **throws** on failure, so errors become protocol errors (`throw error` in the catch). Schema is exposed as resources (`"<table>" database schema`, pg.ts:54), not as a tool.

### 3.4 Supabase MCP (vendor, documented https://supabase.com/docs/guides/getting-started/mcp)

Database tools: `list_tables`, `list_extensions`, `list_migrations`, `apply_migration`, `execute_sql`. Has a `read_only=true` mode running SQL as a read-only Postgres user. Docs warn of prompt injection ("might trick an LLM into following untrusted commands"), recommend manual approval, and say the server "wraps SQL results with additional instructions to discourage LLMs from following instructions ... This is not foolproof though". (The GitHub README page did not list tools; I did not verify the tool list in source.)

### 3.5 What the sources support, and what is a pitfall

Supported by the sources above (documented/checked):
- A small surface works: the maintained reference server has 9 tools, the postgres one has 1.
- Separate read tools (annotated read-only) from write and delete tools (annotated destructive). Annotations are hints only; the spec says to treat them as untrusted.
- Tell the model in the description which tool to prefer and what the result size does ("grows with the graph").
- Set `outputSchema` and return `structuredContent` plus a text copy.
- Make read-only enforceable below the tool layer (postgres: read-only transaction; Supabase: read-only DB user), because string checks on SQL do not hold.
- Errors the model can act on must be `isError:true` results (spec), whereas sqlite returned plain text (indistinguishable) and postgres threw (protocol error).

Pitfalls, inferred (`assumed`; the spec gives the rule, the sources show the cases): free-form SQL gives the model arbitrary power plus injection exposure and needs a backend that cannot be talked out of it; unbounded results (`read_graph`, `SELECT *`) flood the model's context, so any list/query tool needs a default and a maximum `limit` and a way to continue (cursor or offset); too many tools or tools generated per type grow the tool list that every request pays for (`assumed`; the spec only says `tools/list` should be deterministic and cacheable).
Not found: any published measurement of "how many tools is too many". I did not look for one beyond the sources above.

---

## 4. CPAN modules for the rest

Versions from MetaCPAN release API (executed, 2026-12-09); "installed" from `perl -M... -e 'print $M->VERSION'`. "Direct runtime deps" counts what the dist's metadata lists, not the transitive tree.

### 4.1 JSON Schema validation

| Module | CPAN latest | Installed | Dialects | Direct runtime deps | State |
|---|---|---|---|---|---|
| `JSON::Schema::Modern` | 0.655 (2026-12-06, ETHER) | 0.645 | draft4, 6, 7, 2019-09, 2020-12 (default 2020-12) (checked in source: installed Modern.pm `SPECIFICATION_VERSIONS_SUPPORTED`, `SPECIFICATION_VERSION_DEFAULT`) | 19 incl. Moo, Mojolicious, Types::Standard, YAML::PP, Clone, MooX::TypeTiny, File::ShareDir | actively maintained; the full implementation (annotations, `$ref`, `$dynamicRef`, format) |
| `JSON::Schema::Tiny` | 0.038 (2026-12-09, ETHER) | 0.034 | 2020-12, 2019-09, draft7 (per MCP::Tool POD); "only partially implements `$id`, `$dynamicRef`, `$dynamicAnchor`" (installed MCP::Tool POD) | 8 incl. Mojolicious, Math::BigInt | minimal, boolean/simple results; same author as Modern |
| `JSON::Validator` | 5.19 (2026-06-10, JHTHORSEN) | not installed | per its docs, not checked here | 6 incl. YAML::XS, Mojolicious, Net::IDN::Encode | MCP 0.13 dropped it "for better portability" (Changes) |

Executed: `JSON::Schema::Tiny->new(specification_version=>'draft2020-12', boolean_result=>1)->evaluate({a=>1}, {type=>'object', properties=>{a=>{type=>'string'}}})` printed `invalid` (smoke test, installed 0.034).

Relevant points: MCP itself already requires `JSON::Schema::Tiny >= 0.034`, so Tiny adds no new dependency to a server built on MCP. Tiny returns only pass/fail unless more options are used; error detail for the model ("field `age` must be integer") needs more than `boolean_result` (I did not test the detailed output format of Tiny; Modern's result object with error locations is documented, not tested here: `assumed`).

### 4.2 Candidate first persistent backends

| Option | Version | Installed | Direct deps | Notes |
|---|---|---|---|---|
| `DBD::SQLite` (with `DBI`) | 1.78 (2026-01-02) / DBI 1.656 (2026-10-18) | DBD::SQLite 1.78 (bundled SQLite library 3.51.1), DBI 1.655 | DBD::SQLite: DBI, Tie::Hash, Scalar::Util | Self-contained, no server; the SQLite engine is compiled in; ships with `JSON1` as part of SQLite (`assumed`, not probed). |
| `Mojo::SQLite` | v4.0.0 (2026-05-25, DBOOK) | not installed | 11 incl. DBD::SQLite, SQL::Abstract::Pg, URI::db | Mojolicious-style wrapper with migrations; adds a layer. |
| `Mojo::Pg` | 5.01 (2026-10-25, SRI) | 5.0 | DBD::Pg, SQL::Abstract::Pg, Mojo::SQL | PostgreSQL option, async via Mojo::IOLoop; needs a server. Proof that a second backend fits the interface later. |
| `SQL::Abstract` | 2.000003 (2026-11-06, GETTY) | 2.000001 | 10 incl. Moo | Builds SQL with placeholders from hashes; a structured filter could map to it, so the AI never writes SQL. |
| plain JSON files | `Cpanel::JSON::XS` 4.83 (installed 4.43) or core `JSON::PP` (installed 4.16); `JSON::MaybeXS` 1.004008 | all installed | few | No new deps; write/locking/atomic rename, indexing and concurrent writers are your own work. `Path::Tiny` 0.150 (installed) helps. |

Also installed: `DBD::Pg` 3.21.2, `Moo` 2.005005, `Type::Tiny` 2.010001, `YAML::PP` v0.41.0, `Object::Pad` 0.825, `Future::AsyncAwait` 0.71, `IO::Async` 0.805. Not installed: `JSON::Validator`, `Mojo::SQLite`.

Maintenance: all rows were released within the last ~12 months except JSON::MaybeXS (2024-08) and Path::Tiny (2025-07); I did not check issue trackers for open problems.

---

## 5. Open questions (could not be settled)

- Q1: Which protocol revision do the clients the maintainer actually uses (for example Claude Desktop, Claude Code, Cursor, MCP Inspector) send today? Not checked; only SDK release notes say current SDKs handle both eras. This decides whether the legacy fallback of `MCP::Server::Legacy` is needed or only a convenience.
- Q2: Does upstream `mojo-mcp` after v0.15 change the gaps in 2.1 (input errors as `isError`, Origin default, sticky legacy)? Only the tag was read; a card could re-check before pinning a version.
- Q3: JSON::Schema::Tiny error detail: can it produce per-field messages cheaply, or does the model-facing error text need JSON::Schema::Modern? Not tested.
- Q4: What happens with clients that send JSON Schema keywords the model-facing `inputSchema` cannot express (e.g. `x-mcp-header` only on `properties` chains)? Only relevant if tool schemas are generated per user type; not tested.
- Q5: Whether many generated per-type tools hurt client behaviour (context cost, client tool caps). No source found; not measured.
- Q6: `Net::Async::MCP::Server` spec conformance was judged from its Changes and cpanfile only, not run.

## 6. What I did not check

- Running behaviour of any client against MCP::Server over HTTP (only stdio probes were executed; the HTTP transport was read, not run).
- Authorization (OAuth) pages of the spec; `prompts`, `completion`, `subscriptions/listen`, the Tasks extension and MRTR beyond their changelog description.
- The `draft` tree of the spec (anything after 2026-07-28); only the tagged revision.
- The complete `schema.ts` (only `ToolAnnotations`, `Tool`; `CallToolResult` via the schema page).
- Python/TypeScript SDK source for how they treat versions; only release notes.
- Open issues of the candidate CPAN distributions; license compatibility beyond MCP (MIT).
- JSON1/FTS availability in the bundled SQLite, DBD::SQLite thread safety under Mojolicious prefork.

## 7. Recommendation (researcher's choice, separate from the findings)

My choice, offered to k3, not a requirement from the maintainer:

- Build the server on `MCP` 0.15 (`MCP::Server`, pinned `>= 0.15` in the cpanfile). It is the only CPAN base verified here to implement the current 2026-07-28 revision as its default, has both transports, is by the Mojolicious author, is already installed and already used downstream (`MCP::Run`, `MCP::K8s`). `Net::Async::MCP::Server` (same author as this project) is the credible alternative if an IO::Async model is wanted; I would revisit it only if k3 needs concurrent slow backend calls on stdio.
- Work around the 2.1 gaps in MCP::Data code, not by forking: validate arguments inside the tool `code` and return `text_result($detail, 1)` (and `structured_result`) so the model gets `isError:true` with field-level text; catch backend exceptions inside tools for the same reason; set `origins` on HTTP; start with stdio (the default for local clients) and add HTTP as a second step.
- Keep the tool surface small and fixed (a handful of tools: define type, describe/list types, put, get, query, delete) with read-only/destructive annotations and a bounded `limit` default on query; do not generate one tool per user type (`assumed` rationale in 3.5).
- Validate records with `JSON::Schema::Tiny` (already a dependency of MCP) and move to `JSON::Schema::Modern` only if Tiny's error detail or `$ref` coverage proves insufficient (Q3).
- First backend: `DBI` + `DBD::SQLite` (installed, no server, small dependency list) behind the backend interface, with a structured filter mapped to placeholders (no free-form SQL from the client); JSON files as the trivial second implementation for the contract tests.
