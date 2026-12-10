# REST API next to MCP: Mojolicious, OpenAPI, Swagger UI, auth, locking

Researched 2026-12-10 by mcp-data-researcher. Basis for the planned optional REST API (a
long-running HTTP server over the same data dir, with API key / password auth, an OpenAPI
document generated from the type definitions, optional Swagger UI). Sections 1-6 are
findings; section 7 is the researcher's recommendation (my choice, not the maintainer's
requirement). Note: the design (`docs/superpowers/specs/2026-12-09-mcp-data-design.md`,
"Nicht im ersten Bau") lists HTTP, authentication and several writing processes on one
directory as out of scope; this feature changes all three, which needs the owner.

## Evidence labels

- `documented (URL)`: read on the named page.
- `checked in source (dist/repo, version or commit, file:line)`: read in source. Installed
  Perl modules were read in place under `~/perl5/lib/perl5/` (written below as `P5/`); the
  installed versions are Mojolicious 9.49, MCP 0.15, Path::Tiny 0.150, YAML::PP 0.41.0,
  perl 5.40.1 (`perl -MX -e 'print $X::VERSION'`, executed).
- `executed (command, output)`: run here; the code was my own throwaway script in the
  session scratch folder, outside the repo. Downloads went to a separate scratch folder
  and were read as data, never run.
- `assumed`: not verified.

Repository state read: `cb4db94`.

---

## 1. Mojolicious 9.49

### 1.1 Shipping the app in a CPAN module and starting it

| Fact | Evidence |
|---|---|
| `Mojolicious->new(%attrs)` sets the attributes first, then calls `startup`, then `warmup`: attributes passed to `new` (e.g. a data dir, keys) are visible inside `startup`. | checked in source (Mojolicious 9.49, `P5/Mojolicious.pm:152-176`) |
| `Mojolicious::Lite`'s `import` pushes `Mojolicious` onto the *caller's* `@ISA`, sets `MOJO_EXE`/`MOJO_HOME` from the caller's file, builds the app at `use` time and monkey-patches `get`/`post`/... into the caller. It is built for a single script, not for a module that is loaded and instantiated with options. | checked in source (`P5/Mojolicious/Lite.pm:9-34`) |
| The growth path the docs give for a real app is a `Mojolicious` subclass with `startup`, started by `Mojolicious::Commands->start_app('MyApp')`. | checked in source (`P5/Mojolicious/Guides/Growing.pod:592,706`) |
| `$app->start(@args)` runs the command line interface (`$self->commands->run(@_ ? @_ : @ARGV)`); the POD example to always start a daemon is `$app->start('daemon', '-l', 'http://*:8080')`. The POD notes `-h`, `--home`, `-m` are parsed from `@ARGV` at compile time. | checked in source (`P5/Mojolicious.pm:181-185`, POD `:714-726`) |
| `Mojolicious::Commands->run` tries environment detection (CGI/PSGI) unless `MOJO_NO_DETECT` is set. | checked in source (`P5/Mojolicious/Commands.pm:27-34`) |
| Without the command layer: `Mojo::Server::Daemon->new(app => $app, listen => ['http://*:8080'])` then `->run` (or `->start` plus running the loop). | checked in source (`P5/Mojolicious/Guides/Cookbook.pod:590-606`; `P5/Mojo/Server/Daemon.pm:31-40`) |
| `listen` defaults to `$ENV{MOJO_LISTEN}` or `http://*:3000` (all interfaces). POD examples include `http://127.0.0.1:3000`, `http://[::1]:3000`, `?reuse=1`, `?fd=3`, `https://...`. | checked in source (`P5/Mojo/Server/Daemon.pm:19`, POD `:350-379`) |
| Request body limit: `max_request_size` attribute on the app; `$msg->json` notes a 16 MiB default limit for requests. | checked in source (`P5/Mojolicious.pm:37,94,414`; `P5/Mojo/Message.pm` POD `:559-568`) |

### 1.2 JSON in, JSON out with a status

| Fact | Evidence |
|---|---|
| `$c->req->json` decodes the body with Mojo::JSON; `undef` means a bare `null` **or** a decoding failure (so a 400 check must test `ref $body eq 'HASH'`, not definedness). Optional JSON Pointer argument. | checked in source (`P5/Mojo/Message.pm` POD `:559-568`) |
| Status via the `status` stash value: `$c->render(json => {...}, status => 201)`. | checked in source (`P5/Mojolicious/Guides/Rendering.pod:255,257-261`) |
| A subclass app with `under` + bearer check, `render(json => ..., status => 201/400/401)`, invalid JSON giving 400 via the `ref` test, and Basic credentials read through `$c->req->url->to_abs->userinfo` all behave as described: 12/12 Test::Mojo assertions pass. | executed (`perl scratch/rest-scripts/mojotest.pl` → `ok 1..12`, `1..12`) |

### 1.3 `under` for auth

| Fact | Evidence |
|---|---|
| `under` creates a nested route with its own intermediate destination; its action must return true or the dispatch chain stops — the docs present it as "a very powerful tool for authentication" with an example that renders 401 and returns `undef`. | checked in source (`P5/Mojolicious/Guides/Routing.pod:503-529`; `P5/Mojolicious/Routes/Route.pm` POD `:608-627`) |
| Mojo parses `Authorization: Basic ...` into `$req->url->base->userinfo` (`user:pass`, base64-decoded, regex `/Basic (.+)$/`, i.e. case-sensitive `Basic`). | checked in source (`P5/Mojo/Message/Request.pm:134,150`) |
| `$c->res->headers->www_authenticate(...)` sets the header (used in the executed test above, `header_is('WWW-Authenticate' => 'Bearer realm="mcp-data"')` passed). | executed (same script, `ok 3`) |

### 1.4 Graceful shutdown

| Fact | Evidence |
|---|---|
| `Mojo::Server::Daemon->run` installs `local $SIG{INT} = local $SIG{TERM} = sub { $loop->stop }`; POD: INT/TERM "Shut down server immediately". | checked in source (`P5/Mojo/Server/Daemon.pm:31-40`, POD `:291-298`) |
| `Mojo::IOLoop->stop_gracefully`: "Stop accepting new connections and wait for already accepted connections to be closed, before stopping the event loop." | checked in source (`P5/Mojo/IOLoop.pm:139`, POD `:492-496`) |
| Graceful QUIT exists only for the pre-forking servers (Prefork/Hypnotoad: "QUIT — Shut down server gracefully"). | checked in source (`P5/Mojo/Server/Prefork.pm` POD `:240-244`) |
| With `->run`, a request in flight when SIGTERM arrives is cut off; with `$daemon->start; local $SIG{TERM} = sub { Mojo::IOLoop->stop_gracefully }; Mojo::IOLoop->start` it completes. | executed (`perl scratch/rest-scripts/graceful.pl run` → `run: in-flight request -> error: Premature connection close`; `... graceful` → `graceful: in-flight request -> 200 done`) |

### 1.5 Test::Mojo

| Fact | Evidence |
|---|---|
| `Test::Mojo` is part of the Mojolicious distribution (listed in the installed Mojolicious `.packlist`). No extra prereq. | checked in source (`P5/x86_64-linux-gnu-thread-multi/auto/Mojolicious/.packlist:146`) |
| `Test::Mojo->new(MyApp->new(...))` accepts an app object (so a test can pass a scratch data dir and keys); also a class name, a script path, and a config-override hash. | checked in source (`P5/Test/Mojo.pm` POD `:1071-1084`) |

## 2. OpenAPI 3.0.3 vs 3.1.0

### 2.1 Swagger UI support

| Fact | Evidence |
|---|---|
| Swagger UI compatibility table (README at tag `v5.36.0`, commit `d157bfe091710f3a21d4c3be55985293d84b6e57`): 4.0.0 → 2.0, 3.0.0-3.0.3; **5.0.0 (2023-06-12) → adds 3.1.0**; 5.19.0 → adds 3.0.4, 3.1.1, 3.1.2; 5.32.0 → adds 3.2.0. Swagger UI 3.18.3-3.x: 2.0, 3.0.0-3.0.3 only. | documented (https://github.com/swagger-api/swagger-ui/blob/v5.36.0/README.md, "Compatibility") |
| Current `swagger-ui-dist` on npm: `5.36.0`, published 2026-11-23, licence `Apache-2.0`, `gitHead` `d157bfe…`. | executed (`curl https://registry.npmjs.org/swagger-ui-dist/latest`, `.../swagger-ui-dist` `time`) |
| "Renders fully": the table states compatibility, not feature completeness; I did not check every 3.1 keyword in the UI. Both 3.0.3 and 3.1.0 are listed as compatible for all 5.x. | assumed (for "fully") |

### 2.2 Schema differences that matter for MCP::Data field types

MCP::Data field types: `string integer number boolean date list ref`, list items of the
first five (checked in source, repo `cb4db94`, `lib/MCP/Data/Type.pm:17-18,71-77`).

| Point | 3.0.3 | 3.1.0 | Evidence |
|---|---|---|---|
| Schema basis | "extended subset of JSON Schema Wright Draft 00" | "superset of JSON Schema Draft 2020-12"; `$schema`/`jsonSchemaDialect` select the dialect | documented (https://spec.openapis.org/oas/v3.0.3.html §4.4, §4.7.24; https://spec.openapis.org/oas/v3.1.0.html §4.4, §4.8.24, §4.8.24.2.3) |
| null | "`null` is not supported as a type"; use `nullable: true`, which adds null "only if `type` is explicitly defined within the same Schema Object" | no `nullable` keyword in 3.1.0; null is a JSON Schema type, so `type: [string, "null"]` | documented (3.0.3 §4.4 and `nullable` row of §4.7.24.2; 3.1.0: grep for "nullable" finds nothing, executed `grep -n -i nullable 310.txt` → no hits) |
| type arrays | "`type` — Value MUST be a string. Multiple types via an array are not supported." | allowed (JSON Schema 2020-12) | documented (3.0.3 §4.7.24.1) |
| `format: date` | listed in the OAS format table: `string`/`date` = RFC 3339 `full-date` | OAS table lists only int32, int64, float, double, password; `date` comes from JSON Schema 2020-12 Validation §7.3.1 (`full-date`) | documented (3.0.3 §4.4; 3.1.0 §4.4; https://json-schema.org/draft/2020-12/json-schema-validation.html §7.3.1) |
| `format` as validation | open string, may hold any value | 2020-12: `format` is an annotation; assertion behaviour "MUST be disabled by default" | documented (3.0.3 §4.4; JSON Schema Validation 2020-12 §7.2.1) |
| `exclusiveMinimum/Maximum` | taken from Draft 00 (boolean form) | 2020-12 numeric form | documented (3.0.3 §4.7.24.1 list; 3.1.0 basis row) — not otherwise relevant for our types |
| `example` | Schema Object `example` | `example` deprecated in favour of JSON Schema `examples` | documented (3.1.0 §4.8.24.2, `example` row) |
| Required top-level | `paths` REQUIRED | at least one of `paths`, `components`, `webhooks` | documented (3.0.3 §4.7.1.1; 3.1.0 §3.1) |

### 2.3 Security schemes (same in both versions for our three)

| Need | Security Scheme Object | Evidence |
|---|---|---|
| Bearer token | `{type: http, scheme: bearer, bearerFormat: <hint>}` — `scheme` is the RFC 7235 Authorization scheme name; `bearerFormat` is documentation only | documented (3.0.3 §4.7.27.1, sample §4.7.27.2.3; 3.1.0 §4.8.27) |
| API key in a header | `{type: apiKey, in: header, name: X-API-Key}` (`in` is `query`, `header` or `cookie`) | documented (3.0.3 §4.7.27.1, sample §4.7.27.2.2) |
| HTTP Basic | `{type: http, scheme: basic}` | documented (3.0.3 §4.7.27.2.1) |
| 3.1.0 adds `type: mutualTLS`; otherwise the same fields. | documented (3.1.0 §4.8.27) |

## 3. Swagger UI

### 3.1 From a CDN, pinned, with SRI

| Fact | Evidence |
|---|---|
| Official minimal page (unpkg): `swagger-ui.css` link, `swagger-ui-bundle.js` script with `crossorigin`, then `SwaggerUIBundle({url: ..., dom_id: '#swagger-ui'})`. `swagger-ui-standalone-preset.js` is only needed for the TopBar layout. The docs' example pins 5.11.0 in the URL. | documented (https://github.com/swagger-api/swagger-ui/blob/v5.36.0/docs/usage/installation.md, "unpkg") |
| The two files for 5.36.0 are byte-identical on jsDelivr, unpkg and in the npm tarball (tarball itself matches the registry `integrity` sha512). Both CDNs answer with `Access-Control-Allow-Origin: *`, which SRI on a cross-origin `crossorigin` resource needs. | executed (curl of `https://cdn.jsdelivr.net/npm/swagger-ui-dist@5.36.0/<f>` and `https://unpkg.com/swagger-ui-dist@5.36.0/<f>`, `openssl dgst -sha384 -binary \| openssl base64 -A`; jsDelivr data API `https://data.jsdelivr.com/v1/packages/npm/swagger-ui-dist@5.36.0` sha256 values match) |
| SRI values for 5.36.0: `swagger-ui.css` → `sha384-z/AtSaOHGn5MJ5auAHXUypohywlIWLBZo1jeGmhdpVIbCnFhxAH92cwdV41oyINc`; `swagger-ui-bundle.js` → `sha384-fUpRgC19yPykTqzdrUbdAg8NTiu16NEKf9U12J+IJWCg8/1mEI8f2+PEIz60Wyd+` (sizes 205828 and 1806268 bytes). | executed (same commands) |
| The npm package declares a dependency `@scarf/scarf` (install-time analytics); it plays no role when the files are loaded from a CDN. | executed (`package.json` of the 5.36.0 tarball, `dependencies`) — effect of scarf: assumed |

### 3.2 Bundling instead

| Fact | Evidence |
|---|---|
| Licence Apache-2.0; the package ships `LICENSE` and a `NOTICE` ("swagger-ui / Copyright 2020-2021 SmartBear Software Inc.") plus `swagger-ui-bundle.js.LICENSE.txt` for the third-party code inside the bundle. Apache-2.0 §4 requires passing on a copy of the licence and the NOTICE contents with redistributions. | executed (listing of the 5.36.0 npm tarball); documented (https://www.apache.org/licenses/LICENSE-2.0, §4) |
| Size if bundled: css 205828 + bundle 1806268 bytes (about 2 MB, plus maps if shipped). | executed (`stat` on the tarball files) |

### 3.3 CPAN modules that ship Swagger UI

| Dist | Latest | Bundled Swagger UI | Deps | Evidence |
|---|---|---|---|---|
| Mojolicious-Plugin-SwaggerUI | v0.0.4, 2020-05-07 (MARGHI); 4 releases 2019-10 to 2020-05, none since | 3.24.0 (OAS ≤ 3.0.3 per the compatibility table) | Module::Build (configure), File::ShareDir 1.00, Mojolicious 8.25 | executed (metacpan API `release/Mojolicious-Plugin-SwaggerUI`; tarball unpacked in scratch, version string `"3.24.0"` in `share/resources/public/swagger-ui/swagger-ui-bundle.js`) |
| Alien-SwaggerUI | 0.002, 2019-11-23 (PREACTION) | 3.24.2 (`zn="3.24.2"` in `share/swagger-ui.js`) | — | executed (same method) |
| Other `*Swagger*` dists (Dancer/Dancer2 plugins, Swagger-Schema, Swagger2-Markdown) | 2016-2021 | not Mojolicious / not assets | — | executed (metacpan `release/_search?q=status:latest AND distribution:*Swagger*`) |

Neither Mojolicious-Plugin-SwaggerUI nor Alien-SwaggerUI is installed here (executed:
`perl -MMojolicious::Plugin::SwaggerUI` → "Can't locate"). Neither can render OAS 3.1.

## 4. Auth

| Fact | Evidence |
|---|---|
| Bearer: `credentials = "Bearer" 1*SP b64token`, `b64token = 1*( ALPHA / DIGIT / "-" / "." / "_" / "~" / "+" / "/" ) *"="`. Resource servers MUST support the Authorization header method. | documented (https://www.rfc-editor.org/rfc/rfc6750 §2.1) |
| Bearer challenge: no credentials → `401` + `WWW-Authenticate: Bearer realm="example"` **without** error code; bad token → `401` + `error="invalid_token"`; malformed request → `400` `invalid_request`; too few rights → `403` `insufficient_scope`. | documented (RFC 6750 §3, §3.1) |
| Basic: credentials are base64 of `user-id ":" password`; a user-id containing a colon is invalid, text after the first colon is the password; no control characters. Challenge: `WWW-Authenticate: Basic realm="..."` (realm REQUIRED, `charset` optional, only `UTF-8` allowed). Scheme and parameter names match case-insensitively. | documented (https://www.rfc-editor.org/rfc/rfc7617 §2, §2.1) |
| A 401 response MUST carry a `WWW-Authenticate` header with at least one challenge; several challenges may be sent. The auth-scheme is a case-insensitive token. | documented (https://www.rfc-editor.org/rfc/rfc9110 §15.5.2, §11.1, §11.6.1) |
| Mojo's own Basic parsing matches the literal `Basic ` only (case-sensitive), which is narrower than RFC 7617. | checked in source (`P5/Mojo/Message/Request.pm:150`) |
| Constant-time compare, no new dependency: `Mojo::Util::secure_compare($given, $secret)` — XOR over all characters of the first argument; on a length mismatch it compares the first argument with itself, so the run time follows the length of the **first** argument; POD: the secret should be the second argument to avoid leaking its length. | checked in source (`P5/Mojo/Util.pm:379-385`, POD `:936-941`) |
| To also hide the length of the given value, both sides can be hashed first (`Digest::SHA::sha256`, a core module, installed 6.04 here) and the digests compared with `secure_compare`. | executed (`perl -MDigest::SHA -e 'print $Digest::SHA::VERSION'` → 6.04, path under `/usr/lib/.../perl/5.40/`) — the hashing step is my construction, not from a doc |
| `CryptX` (`Crypt::Misc` 0.091) is installed but is not a declared prereq of MCP-Data. | executed (version check); checked in source (repo `cb4db94`, `cpanfile`) |

## 5. Two processes writing the same YAML dir

### 5.1 `flock` semantics

| Fact | Evidence |
|---|---|
| Perl `flock` calls flock(2) or an emulation; waits indefinitely unless `LOCK_NB`; locks are **advisory** (programs that don't call flock can still write); whole file only; Perl flushes the handle before lock/unlock. | documented (https://perldoc.perl.org/5.40.1/functions/flock) |
| On systems with real flock(2), locks are inherited across `fork`; with the fcntl emulation they are lost. Some flock versions cannot lock over the network. | documented (same page) |
| Linux flock(2): the lock belongs to the open file description; released by `LOCK_UN` or when all duplicate descriptors are closed (so: on close and on process exit). Since Linux 2.6.12 NFS emulates flock with whole-file fcntl locks (exclusive lock needs a handle open for writing); `local_lock` mount option can make them local only. Since 5.5, on CIFS/SMB the locks become mandatory-like. | documented (Linux man-pages 6.9.1, flock(2), read via `man 2 flock` here; https://man7.org/linux/man-pages/man2/flock.2.html) |
| perl here is built with `d_flock=define` (real flock). | executed (`perl -MConfig -e 'print $Config{d_flock}'` → `define`) |
| macOS flock(2) semantics: not checked; flock originates in 4.2BSD. | assumed |
| A second process cannot take `LOCK_EX|LOCK_NB` on a lock file while the first holds `LOCK_EX`; after a holder process exits without unlocking, the lock is free. | executed (`perl scratch/rest-scripts/locktest.pl <dir>` → `child got lock while parent holds it: no`, `lock free after holder exited: yes`; tmpfs) |

### 5.2 Path::Tiny 0.150 locking and `spew`

| Fact | Evidence |
|---|---|
| All `open*` / `open*_raw` / `open*_utf8` take `{locked => 1}`: write/append/read-write handles get `LOCK_EX`, read handles `LOCK_SH`; with `>`/`+>` truncation is delayed until the lock is held. So `openw_raw({locked => 1})` exists. | checked in source (`P5/Path/Tiny.pm` POD `:1092-1099,1612-1615`; code `:1113-1176,1630-1660`) |
| If flock fails with "operation not supported / function not implemented" (e.g. some network filesystems), Path::Tiny **warns once and continues unlocked** unless the `flock` warnings category is made fatal; `PERL_PATH_TINY_NO_FLOCK` disables locking entirely. | checked in source (`P5/Path/Tiny.pm:125-145,1126`) |
| `spew` writes to a temp file `<file><pid><rand>` in the same directory, opened `{exclusive => 1, locked => 1}` (lock on the **temp** file), closes it, then `move` (rename) over the target. It never locks the target. `slurp`/`lines` take `LOCK_SH` on the target's current inode. | checked in source (`P5/Path/Tiny.pm:2160-2185,511-515,2091-2096,1394-1399`) |
| Consequence: a reader's `LOCK_SH` or another handle's `LOCK_EX` on a record does not block `spew` of that path; the rename gives the path a new inode and the old handle keeps reading the old content. Per-file locks therefore do not serialise writers that use `spew`. | executed (`locktest.pl` → `spew while reader holds LOCK_SH: completed (not blocked)`, `inode changed by spew: yes; old handle still reads: a: 1`, `spew while another handle holds LOCK_EX on target: completed (not blocked)`) |
| The YAML backend writes every file with `spew_utf8` and takes no locks ("one process should write to a directory at a time"). `create_record` without an id computes `_next_id` as highest numeric id + 1 from a directory listing, then writes; with a given id it checks `-e` then writes; ref checks read other records before the write; `_index.yaml` is read-modify-written. | checked in source (repo `cb4db94`, `lib/MCP/Data/Backend/YAML.pm:195-198,272-296,378-401,578-580`) |

### 5.3 Is one dir-wide exclusive lock around each write + id allocation sound?

Findings that bear on it (no new evidence beyond 5.1/5.2):

- Two processes each doing list → max+1 → spew can both pick the same id and the second
  rename silently replaces the first record; `-e` then write has the same window. The race
  spans read and write, so a lock must span the whole operation (validation, ref checks,
  id choice, record write, index update), not only the file write. (Derived from 5.2 rows.)
- A separate lock file (never renamed, never spewed) held with `LOCK_EX` for that whole span
  serialises every process that also takes it; it is released automatically if a process
  dies (5.1, executed). Because rename keeps each file whole, readers that do not lock still
  see either the old or the new file, never a torn one (Path::Tiny `spew` POD `:2137-2140`).
- It is only as good as its weakest participant: advisory, so a human editing YAML by hand
  or an older MCP::Data version is not excluded; on NFS it depends on the server's lock
  support, and Path::Tiny would silently fall back to no lock where flock is unsupported
  (5.1, 5.2). If both processes read a type definition cached in memory, the lock does not
  refresh that cache. (assumed: whether MCP::Data caches type definitions across calls was
  not checked for this finding.)

## 6. MCP 0.15 `to_stdio`

| Fact | Evidence |
|---|---|
| `to_stdio` sets a `MCP::Server::Transport::Stdio` and calls `handle_requests` directly; it returns only when STDIN reaches EOF. | checked in source (MCP 0.15, `P5/MCP/Server.pm:81-84`) |
| `handle_requests` is a `while` loop over `_read_line`, which does a blocking `sysread STDIN` until a newline or EOF; requests are handled strictly in order. A promise result is awaited with `->wait`, which runs the Mojo::IOLoop only until that promise settles. No IOLoop runs between requests. | checked in source (`P5/MCP/Server/Transport/Stdio.pm:12-37,58-69`, POD `:99-101`) |
| So a Mojo::Server::Daemon in the same process would accept connections only during those `->wait` windows: MCP over stdio and an HTTP server cannot share one process without restructuring. | derived from the two rows above; not executed |
| MCP 0.15 also offers `to_action` (MCP over HTTP as a Mojolicious action), the in-process route if MCP and REST were to share one Mojolicious app. | checked in source (`P5/MCP/Server.pm:76-79`, POD `:570-574`) |

---

## 7. Recommendation (researcher's, not the owner's)

1. A `Mojolicious` subclass (e.g. `MCP::Data::REST`) built with `->new(data_dir => ..., ...)`
   and started from `bin/` via `Mojo::Server::Daemon->new(app => $app, listen => [...])`,
   with `start` + own `SIGTERM/SIGINT => stop_gracefully`; default listen `http://127.0.0.1:<port>`,
   not Mojo's `*:3000`. No `::Lite`, no command layer (avoids `@ARGV`/env detection).
2. OpenAPI **3.1.0**: our types map onto plain JSON Schema 2020-12 (`type: [x, "null"]`,
   `format: date`, `items`), and every Swagger UI 5.x renders it. Choose 3.0.3 only if a
   consumer with an OAS-3.0-only toolchain is expected.
3. Swagger UI from jsDelivr pinned to `swagger-ui-dist@5.36.0` with the SRI hashes above and
   `crossorigin="anonymous"`; no CPAN asset module (both are 2019/2020, Swagger UI 3.24, no 3.1).
4. Auth in one `under`: accept `Authorization: Bearer <key>`, optionally `X-API-Key`, optionally
   Basic; compare with `Mojo::Util::secure_compare` on SHA-256 digests; on failure 401 with one
   `WWW-Authenticate` challenge per enabled scheme, no `error=` when credentials were absent.
5. Locking: one `flock` `LOCK_EX` on `<data_dir>/.lock` around every backend write operation
   end to end, in the backend (so the stdio server takes it too); make the `flock` warnings
   category fatal so an unsupported filesystem fails loud instead of running unlocked;
   document NFS and hand-editing as unsupported for concurrent use. This contradicts the
   design's "Nicht im ersten Bau" list and needs the owner's decision.
6. Two processes (stdio MCP and HTTP), not one, given `to_stdio` blocks.

## Not checked

- Swagger UI behaviour on specific OAS 3.1 keywords (only the compatibility table).
- macOS flock(2) and NFS behaviour in practice (only docs; experiment ran on Linux tmpfs).
- Whether MCP::Data caches type definitions in memory between calls (relevant for 5.3).
- Hypnotoad/prefork deployment (not needed for a single-process server).
