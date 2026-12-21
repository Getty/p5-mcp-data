# MCP::Data

A small database for an AI client. MCP::Data is an MCP server, written in Perl, through
which an AI defines simple data types, stores records of them and queries them.

- **Readable files.** The shipped backend keeps one directory per type and one YAML file
  per record. You can read, grep, edit and version the data with ordinary tools.
- **No database server.** A directory is all it needs.
- **Errors the AI can correct.** Every request is checked before it reaches the data. A
  wrong value comes back as a tool result that names the field and the reason, all
  problems at once, so the AI can fix its call and try again.
- **Pluggable.** The server talks to its store through a small backend interface; a
  contract test tells you whether your own backend keeps to it.
- **Optional similarity search** through an embedding engine of
  [Langertha](https://metacpan.org/pod/Langertha).
- **Also over HTTP.** `mcp-data-api` serves the same data as a REST API with an OpenAPI
  document, for programs that do not speak MCP.

MCP::Data is not on CPAN yet. Install it from a checkout, as described below.

**Contents:** [Quick start](#quick-start) · [Command line](#command-line) ·
[Configuration](#configuration) · [REST API](#rest-api) · [Tools](#tools) · [Types and fields](#types-and-fields) ·
[Records and references](#records-and-references) · [Queries](#queries) ·
[Errors](#errors) · [The data directory](#the-data-directory) ·
[Similarity search](#similarity-search) · [Using it from Perl](#using-it-from-perl) ·
[Writing a backend](#writing-a-backend) · [Limits](#limits) ·
[Reference documentation](#reference-documentation) · [Development](#development) ·
[License](#license)

## Quick start

You need Perl 5.20 or newer and [cpanm](https://metacpan.org/pod/App::cpanminus). In a
checkout of this repository:

```sh
cpanm --installdeps .
perl -Ilib bin/mcp-data --help
```

The server is the program `bin/mcp-data`. An MCP client starts it as a subprocess and
talks to it over stdin and stdout; you do not run it by hand.

**Claude Code.** Register it with `claude mcp add`; everything after `--` is the command
that starts the server. The second form works once `mcp-data` is installed on your `PATH`:

```sh
claude mcp add data -- perl -I/path/to/p5-mcp-data/lib /path/to/p5-mcp-data/bin/mcp-data --dir "$PWD/data"
claude mcp add data -- mcp-data --dir "$PWD/data"
```

**Other clients**, such as Claude Desktop, take a JSON entry of this form in their
configuration file; where that file lives depends on the client:

```json
{
  "mcpServers": {
    "data": {
      "command": "perl",
      "args": [ "-I/path/to/p5-mcp-data/lib", "/path/to/p5-mcp-data/bin/mcp-data",
                "--dir", "/home/me/mcp-data" ]
    }
  }
}
```

Give `--dir` as an absolute path: the directory a client starts the server in is not
always known. The directory is created if it does not exist. A client started from a
desktop does not always see the `PATH` and `PERL5LIB` of your shell; if it cannot start the
server, name `perl` with its full path.

Then ask the AI to keep something for you: "Keep a list of the books I read, with
author, year and tags." It defines the types, stores the records and queries them with the
tools below.

To build an installable distribution instead, run `dzil build` with
[Dist::Zilla](https://metacpan.org/pod/Dist::Zilla) and install the tarball with
`cpanm MCP-Data-0.001.tar.gz`; that puts `mcp-data` on your `PATH`.

## Command line

The options of `mcp-data`, the stdio server; `mcp-data-api` is described under [REST API](#rest-api).

| Option | Meaning |
|---|---|
| `--config FILE` | A YAML configuration file, see [Configuration](#configuration). Options on the command line win over it. |
| `--dir DIR` | Required, unless the configuration file names `dir`. The data directory, created with its parents if missing. |
| `--embedding-engine NAME` | A Langertha engine such as `OpenAI` or `Ollama`; switches on `record_search`. |
| `--embedding-model MODEL` | The embedding model; without it the engine's default. Needs `--embedding-engine`. |
| `--embedding-url URL` | The engine's endpoint, for example a local Ollama. Needs `--embedding-engine`. |
| `--help`, `--version` | Print to stdout and exit; no server starts. |

stdout carries only protocol messages; everything else, including the full text of
unexpected errors, goes to stderr. The program ends when stdin closes. Exit status: 0 on
a normal end and after `--help` or `--version`, 1 when the data directory cannot be used
(also when its records do not fit a type of the configuration file), 2 for a wrong command
line, an embedding engine that cannot be set up included
(`mcp-data: --embedding-engine: invalid_argument: no Langertha engine "Nope" installed`),
and for a configuration file that cannot be read or does not pass its check.

## Configuration

Instead of options, or beside them, the server can take a YAML file:

```sh
mcp-data --config /home/me/mcp-data.yaml
claude mcp add data -- mcp-data --config /home/me/mcp-data.yaml
```

A file is the way to give the AI types it cannot change. A complete example:

```yaml
# mcp-data.yaml: every key is optional

# The data directory. A relative path is taken from the folder of this file,
# not from the folder the client starts the server in.
dir: data

# open (the default): the AI may define and delete types of its own.
# locked: the AI works with the types below and cannot add or delete any.
schema: locked

# Types the server creates at start and protects: the AI can store, change and
# delete their records, but cannot change or delete the types. A definition is
# what type_define takes; the key is the type name.
types:
  author:
    description: People who write books
    fields:
      name: { type: string, required: true }
      born: { type: date }
  book:
    description: Books I have read
    embed: [ title ]                             # used by record_search
    fields:
      title:  { type: string, required: true }
      year:   { type: integer }
      author: { type: ref, ref_type: author }    # the id of an author record
      tags:   { type: list, items: string }

# The same as --embedding-engine, --embedding-model and --embedding-url.
# Leave the section out and there is no record_search.
embedding:
  engine: Ollama
  url: http://localhost:11434
  model: nomic-embed-text
```

Give the file itself with an absolute path in a client configuration, as with `--dir`.

**Options win.** An option on the command line overrides the same setting in the file,
each on its own: `--dir` replaces `dir`, and `--embedding-model` changes the model of the
engine the file names.

**`schema: locked`.** The AI is not offered `type_define` and `type_delete` at all; its
`tools/list` holds `type_list`, `type_get` and the record tools (and `record_search` with
an embedding engine). It can read every type and work with the records, but the set of
types is what the file and the data directory hold. With `schema: open`, the default, the
AI defines types as without a file.

**Protected types.** At every start, each type under `types` is created in the data
directory if it is missing, brought to the definition in the file if it differs, and left
alone if it is equal. Afterwards the AI cannot change or delete it, whatever `schema`
says: `type_define` and `type_delete` on it give

```
type_protected: type "book" is protected, it cannot be redefined
```

and `type_list` and `type_get` show it with `"protected": true`. Its records are as free
as any other. A type you take out of the file stays in the data directory as an ordinary
type, which the AI may change again.

**Records that do not fit.** Changing a type in the file follows the rules of
`type_define`: the stored records must fit the new definition, nothing is converted. All
types are checked before anything is written. If a record does not fit, the server does
not start; it exits with status 1, writes one line per problem to stderr and changes
nothing in the data directory, not even the types that would fit:

```
mcp-data: cannot use dir /home/me/data of --config /home/me/mcp-data.yaml: type_incompatible: 1 existing record(s) of type "author" do not fit the new definition; 1 existing record(s) of type "book" do not fit the new definition
- author/lem: country: is required
- book/0001: year: expected date, got "1961"
```

Fix the records by hand or the definition in the file, then start again. Should writing
fail half-way (a full disk), the types already written are put back as they were.

**A wrong file.** The file is checked strictly, so that a typo shows at start: unknown
keys, wrong values and wrong type definitions stop the server with status 2, every
problem on its own line, named by its path in the file:

```
mcp-data: --config /home/me/mcp-data.yaml: invalid_config
- schema: must be open or locked
- types.book.fields.title: unknown type "text", expected one of boolean, date, integer, list, number, ref, string
- api.keys[0].key_env: environment variable MCP_DATA_KEY_REPORTING is not set
```

**Secrets.** The file has one more section, `api`, with the keys and users of the
[REST API](#rest-api); `mcp-data` itself does not use it but checks it too. A key or
password can be written into the file, or named by an environment variable with `key_env`
or `password_env`, so the file holds no secret:

```yaml
api:
  keys:
    - name: reporting
      key_env: MCP_DATA_KEY_REPORTING   # the key is in this variable
      access: read
```

A variable that is not set, or empty, stops the server as a wrong file does. No error
message ever shows a key or a password. Every key is described in
[MCP::Data::Config](lib/MCP/Data/Config.pm).

## REST API

`mcp-data-api` serves the same data as a REST API over HTTP, for programs that do not
speak MCP. It reads the same [configuration file](#configuration) as `mcp-data`, uses the
same data directory and runs the same checks: a route calls the tool of the same name, so a
wrong value comes back with the same error code and the same lines. Both programs may run
at the same time on one directory; the backend locks every write.

```sh
mcp-data-api --config /home/me/mcp-data.yaml
mcp-data-api --config /home/me/mcp-data.yaml --listen http://127.0.0.1:8080
```

The section `api` of the file configures it; every key is optional:

```yaml
api:
  listen: http://127.0.0.1:3000      # default
  keys:
    - { name: reporting, key_env: MCP_DATA_KEY_REPORTING, access: read }
  users:
    - { name: frank, password_env: MCP_DATA_PW_FRANK, access: write }
  openapi: true                      # default: serve /openapi.json
  swagger_ui: false                  # default; true needs openapi and serves /docs
```

The server speaks plain HTTP; put a reverse proxy with TLS in front of it to reach it from
the network. It ends on `SIGTERM` or `SIGINT` after the requests in flight, with status 0.
The default address is `http://127.0.0.1:3000`; `--listen` wins over `api.listen` of the
file, and neither may carry a query (`?fd=3`). Exit status: 0 after a signal, `--help` or
`--version`; 1 when the data directory cannot be used or the address cannot be bound; 2 for
a wrong command line or file and for a listen address that is not allowed.

### Routes

| Request | Tool | Success |
|---|---|---|
| `GET /types` | `type_list` | 200 |
| `GET /types/{name}` | `type_get` | 200 |
| `PUT /types/{name}` | `type_define` | 200 |
| `DELETE /types/{name}` | `type_delete` | 200 |
| `GET /data/{type}` | `record_query` | 200 |
| `POST /data/{type}/query` | `record_query` | 200 |
| `POST /data/{type}` | `record_create` | 201 |
| `GET /data/{type}/{id}` | `record_get` | 200 |
| `PATCH /data/{type}/{id}` | `record_update` | 200 |
| `PUT /data/{type}/{id}` | `record_create` | 201 |
| `DELETE /data/{type}/{id}` | `record_delete` | 200 |
| `POST /data/{type}/search` | `record_search` | 200 (only with an embedding engine) |
| `GET /openapi.json` | the OpenAPI document | 200 (`api.openapi`, on by default) |
| `GET /docs` | Swagger UI | 200 (`api.swagger_ui`, off by default) |

A body is a JSON object with the arguments of the tool that the path does not carry, and it
needs `Content-Type: application/json`; with any other type, such as the `curl -d` default,
the answer is `400 invalid_argument`. `GET /data/{type}` takes `filter` and `sort` as JSON
text and `limit` and `offset` as numbers in the query string. The ids `query` and `search`
are valid record ids: `GET`, `PATCH`, `PUT` and `DELETE` on `/data/{type}/query` reach the
record, only `POST` runs a query.

The examples assume that a type `author` with a field `name` exists; without it the
answer is `404 unknown_type`.

```sh
curl -X POST localhost:3000/data/author -H 'Authorization: Bearer KEY' \
  -H 'Content-Type: application/json' -d '{"data":{"name":"Lem"},"id":"lem"}'
# 201 {"record":{"data":{"name":"Lem"},"id":"lem","type":"author"}}

curl -G localhost:3000/data/author -H 'X-API-Key: KEY' \
  --data-urlencode 'filter={"name":{"contains":"Lem"}}' --data-urlencode limit=10
# 200 {"records":[...],"total":1,"warnings":[]}
```

### Answers and errors

A success carries the result of the tool as it is. A failure carries the error of the tool:

```json
{"error":{"code":"type_protected","message":"type \"author\" is protected, it cannot be redefined","details":[]}}
```

| Status | Codes |
|---|---|
| 400 | `invalid_*`, `dangling_ref`, `not_searchable` |
| 401 | `unauthorized`: no valid credentials |
| 403 | `access_denied`, `schema_locked`, `type_protected` |
| 404 | `unknown_type`, `unknown_record`, `not_found` (no such route) |
| 409 | `record_exists`, `type_not_empty`, `type_referenced`, `type_incompatible` |
| 413 | `request_too_large`: the request is over 16 MiB |
| 502 | `embedding_failed` |
| 500 | `unreadable_type`, `unreadable_record`, `internal` and any other code |

`internal` carries a fixed text; its details go to stderr only, like every other path.

### Authentication

Without `api.keys` and `api.users` nothing is asked and every request may write, so the
server then starts only on a loopback address and answers only requests whose `Host` is
`localhost`, an address of `127.0.0.0/8` or `[::1]` (a web page cannot reach it by DNS
rebinding). With keys or users, every request, `/openapi.json` and `/docs` included, needs
one of:

- `Authorization: Bearer KEY` or `X-API-Key: KEY` for a key of `api.keys`
- HTTP Basic for a user and password of `api.users`

Each entry has an `access`: `read` allows `GET` and the `POST` routes `query` and `search`,
`write` allows everything. A missing or wrong secret is `401` with a `WWW-Authenticate`
header for each kind configured; a read key that writes is `403 access_denied`. The server
logs one line per request to stderr (method, path, status and the name of the key or user)
and never a secret. A key sees all data: there are no tenants.

A page on another site can send a `POST` with a form or `text/plain` body without asking.
That is why a body is read only as `application/json`, and why `POST ?_method=DELETE` is
refused.

## Tools

The tools are fixed. What the AI creates are types, not new tools.

| Tool | Does |
|---|---|
| `type_define` | Creates a type, or replaces its definition if every stored record still fits. Not offered with `schema: locked`. |
| `type_list` | Names, descriptions and record counts of all types. |
| `type_get` | The definition of one type. |
| `type_delete` | Deletes a type that has no records and that no other type refers to. Not offered with `schema: locked`. |
| `record_create` | Stores a record, under a given id or the next free number. |
| `record_get` | Reads one record. |
| `record_update` | Changes some fields of a record; `null` removes a field. |
| `record_delete` | Deletes a record. |
| `record_query` | Finds records by filter, sorted and paged. |
| `record_search` | Similarity search. Only offered when the server runs with `--embedding-engine`. |

Rules that hold for every tool:

- Arguments are an object. An argument set to `null` counts as not given. Unknown, missing
  and malformed arguments are refused together, one line each.
- Each tool's `inputSchema` gives every parameter a description and nothing else, so that
  wrong input comes back as a result the AI can read instead of a bare protocol error. The
  description of a required parameter starts with `Required.`
- A successful call returns a JSON object, both as `structuredContent` and as text.

## Types and fields

The AI defines a type with `type_define`:

```json
{ "name": "book",
  "fields": {
    "title":  { "type": "string", "required": true },
    "year":   { "type": "integer" },
    "author": { "type": "ref", "ref_type": "author" },
    "tags":   { "type": "list", "items": "string" } } }
```

Type and field names match `^[a-z][a-z0-9_]{0,63}$`. The field name `id` is reserved for
the record id.

| Field type | Value | Stored as |
|---|---|---|
| `string` | any single value; a number or boolean becomes text | text |
| `integer` | a whole number; `"1974"` is accepted as 1974 | number |
| `number` | a decimal number such as `5`, `-1.5`, `1e3`; no NaN or Inf | number |
| `boolean` | `true`, `false`, `1`, `0`, `"true"`, `"false"` | boolean |
| `date` | `YYYY-MM-DD`, a real calendar date (`2023-02-30` is refused) | text |
| `list` | a list; `items` names the element type: `string`, `integer`, `number`, `boolean` or `date` | list |
| `ref` | the id of a record of the type named in `ref_type` | text |

A field definition has `type` and, optionally, `required` (default false) and
`description`. `items` is required for `list` and allowed only there; `ref_type` likewise
for `ref`. A `ref_type` need not exist yet, so two types can refer to each other. Any other
key is an error. Besides `name` and `fields`, a type takes an optional `description` and
`embed`, the fields used for [similarity search](#similarity-search). A wrong definition
is refused with every problem at once:

```
invalid_type: 4 problems
- id: field name "id" is reserved for the record id
- label: unknown type "text", expected one of boolean, date, integer, list, number, ref, string
- tags: list needs items, one of boolean, date, integer, number, string
- where: ref needs ref_type, a type name matching ^[a-z][a-z0-9_]{0,63}$
```

Changing a type is `type_define` with the same name. It is refused with
`type_incompatible` when a stored record would not fit the new definition; nothing is
converted.

## Records and references

`record_create` with `{ "type": "book", "data": { "title": "Solaris", "year": 1961,
"author": "lem", "tags": ["scifi"] } }` returns the record as stored:

```json
{ "record": { "type": "book", "id": "0001",
              "data": { "author": "lem", "tags": ["scifi"], "title": "Solaris", "year": 1961 } } }
```

**Ids.** Record ids match `^[a-z0-9][a-z0-9_-]{0,63}$` and are unique per type, so
`author` and `book` can both have a record `0001`. Without an `id`, `record_create` takes
the highest all-digit id of the type plus one, padded to four digits: `0001`, `0002`, ...
An id of your own counts too: after a book with the id `1984`, the next free number is
`1985`. An id may also be sent as a whole JSON number; `1984` is the id `"1984"`, and `1`
is `"1"`, not `"0001"`.

**Updates.** `record_update` replaces the fields it names, removes the fields set to
`null` and keeps the rest. A list is replaced as a whole. The merged record is checked
again as a whole.

**References.** A `ref` field holds an id. When a record is written, the target must
exist: `record_create` checks every ref field, `record_update` only the ones it names.
Nothing else checks them:

- `record_delete` does not look for records that point to the deleted one. Their refs stay
  and point to nothing; `record_get` returns them as they are.
- `type_delete` refuses a type that still has records, or that another type names as its
  `ref_type`. Here a type `location` has a field `shelf` of `ref_type` `shelf`:

```
type_referenced: type "location" refers to type "shelf"
- location.shelf: ref_type is "shelf"
```

## Queries

`record_query` takes a filter object, not a query language. All conditions must hold.
`{ "type": "book", "filter": { "year": { "gt": 1950 } }, "sort": [ { "field": "year",
"dir": "desc" } ] }` returns:

```json
{ "records": [ { "type": "book", "id": "0002", "data": { "title": "The Dispossessed", "year": 1974, ... } },
               { "type": "book", "id": "0001", "data": { "title": "Solaris", "year": 1961, ... } } ],
  "total": 2,
  "warnings": [] }
```

More filters, each run against the data above:

| Filter | Finds |
|---|---|
| `{ "author": "lem" }` | books whose `author` is `lem` (a plain value means `eq`) |
| `{ "tags": { "contains": "scifi" }, "author": "lem" }` | a list element, and the author |
| `{ "title": { "contains": "eighty" } }` | part of a text, ignoring case |
| `{ "author": { "exists": false } }` | books without an author |
| `{ "year": { "in": [1949, 1961] } }` | one of several values |
| `{ "year": { "gte": 1900, "lt": 2000 } }` | several operators on one field |
| `{ "id": { "gt": "0500" } }` | the pseudo field `id`, compared as text |

| Field type | Operators |
|---|---|
| `string` | `eq ne gt gte lt lte in contains exists` |
| `date`, `integer`, `number` | `eq ne gt gte lt lte in exists` |
| `boolean`, `ref` | `eq ne in exists` |
| `list` | `contains exists` |
| `id` | `eq ne gt gte lt lte in` |

- Values are checked by the field type, so `"1961"` on an `integer` field compares as a
  number. Numbers compare as numbers; text, dates, refs and ids as text.
- A record without the field matches no condition on it except `exists: false`; `ne`
  does not match it either.
- `sort` is a list of `{ "field", "dir" }`, `dir` `asc` (default) or `desc`. Without it,
  records come sorted by id. Records without the sort field come last.
- `limit` is 1 to 500, default 50; `offset` defaults to 0. `total` counts the matches
  before `limit` and `offset`.
- `warnings` lists record files that were skipped, see
  [The data directory](#the-data-directory).

There is no OR, no query across types and no full-text index.

## Errors

A tool that fails returns a result with `isError: true` and one text block: the code and
the message, then one line per problem. When the message would only repeat those lines,
it says how many there are. Real answers:

```
invalid_data: 2 problems
- title: is required
- year: expected integer, got "nineteen hundred"
```

```
invalid_filter: 3 problems
- tags: operator gt is not allowed on list, allowed: contains, exists
- year: unknown operator "between", expected one of contains, eq, exists, gt, gte, in, lt, lte, ne
- limit: must be a whole number from 1 to 500, got "0"
```

| Code | Meaning |
|---|---|
| `invalid_argument` | an argument is unknown, missing or of the wrong form |
| `invalid_name` | a type name or record id does not match its pattern |
| `unknown_type`, `unknown_record` | no such type or record |
| `invalid_type` | `type_define`: the definition is wrong |
| `type_incompatible` | `type_define`: stored records do not fit the new definition |
| `type_not_empty`, `type_referenced` | `type_delete`: the type has records, or another type refers to it |
| `type_protected` | `type_define`, `type_delete`: the type comes from the [configuration file](#configuration) |
| `invalid_data` | the record does not fit its type |
| `dangling_ref` | a ref names a type or record that does not exist |
| `record_exists` | `record_create`: the id is taken |
| `unreadable_type`, `unreadable_record` | a stored file cannot be read or does not fit |
| `invalid_filter` | `filter`, `sort`, `limit` or `offset` is wrong |
| `not_searchable`, `embedding_failed` | `record_search`: no `embed` fields, or the text could not be embedded |
| `internal` | anything else, such as a full disk; details go to stderr only |

## The data directory

After the AI defined `author` and `book` and stored a few records:

```
data/
  .lock
  author/
    _type.yaml
    0001.yaml
    lem.yaml
  book/
    _type.yaml
    0001.yaml
    0002.yaml
    1984.yaml
```

`data/author/_type.yaml` holds the definition of the type:

```yaml
description: People who write books
fields:
  born:
    type: date
  name:
    required: true
    type: string
name: author
```

`data/book/0002.yaml` holds only the fields of the record, without id or type:

```yaml
author: '0001'
tags:
- scifi
- anarchy
title: The Dispossessed
year: 1974
```

Text that YAML would read as something else is quoted when written (`'0001'`). There is
no cache: every call reads the files, so a change by hand counts from the next call.
When you edit by hand:

- Quote text that looks like a number: `zip: 01234` reads as the number 1234.
- Write booleans as `true` and `false`; `yes` is text.
- Name record files after the id rule. `Draft.yaml` is no record.

A file that cannot be read or no longer fits its type is an error for `record_get`;
`record_query` skips it and says so:

```json
"warnings": [ { "id": "0003", "reason": "year: expected integer, got \"soon\"" },
              { "id": "Draft", "reason": "file name is not a valid record id" } ]
```

Every file is written to a temporary file and renamed, so an aborted write leaves the old
file whole. Several servers may write to one directory at the same time: each writing tool,
and `record_search` (it updates the vector index), runs whole under an exclusive `flock`
on the file `.lock` in the data directory, which the first of them creates. The reading
tools take no lock. This has two consequences:

- On a data directory the server may only read, `record_search` fails with `internal`
  like the writing tools, because `.lock` cannot be opened for writing, unless a writable
  `.lock` is already there. Then `record_search` works only while the vector index needs no
  write; when it does, the search runs on the index there is and `warnings` names the type
  with `index not updated`. `type_list`, `type_get`, `record_get` and `record_query` still
  work.
- A data directory removed while a server runs comes back, empty but for `.lock`, at the
  next writing tool or `record_search`. Until then `type_list` fails with `internal`.

The lock is advisory and only holds between MCP::Data processes. A data directory on a
network file system (NFS, SMB), and editing files by hand while a server writes, are not
supported.

## Similarity search

Start the server with an embedding engine and the AI gets a tenth tool, `record_search`:

```sh
mcp-data --dir ./data --embedding-engine OpenAI --embedding-model text-embedding-3-small
mcp-data --dir ./data --embedding-engine Ollama --embedding-url http://localhost:11434 --embedding-model nomic-embed-text
```

`./data` is fine when you run it by hand from a known directory; in a client
configuration give an absolute path, as above. Some engines need `--embedding-url`: in
Langertha 0.505 `Ollama` without it stops the program with status 2 (`Attribute (url) is
required`).

This needs [Langertha](https://metacpan.org/pod/Langertha) (`cpanm Langertha`), which
is only a recommended dependency. API keys come from the environment, never from the
command line; each engine reads its own variable, in Langertha 0.505 for example
`LANGERTHA_OPENAI_API_KEY`. For Claude Code:

```sh
claude mcp add data -e LANGERTHA_OPENAI_API_KEY=sk-... -- mcp-data --dir "$PWD/data" --embedding-engine OpenAI
```

In a JSON configuration the key goes into `"env": { "LANGERTHA_OPENAI_API_KEY": "sk-..." }`
beside `command` and `args`. The key is not checked at start; a wrong one shows up on the
first embedding.

Only types that name `embed` fields can be searched:

```json
{ "name": "story", "embed": [ "title", "plot" ],
  "fields": { "title": { "type": "string", "required": true }, "plot": { "type": "string" },
              "tags":  { "type": "list", "items": "string" } } }
```

The text of a record is one `field: value` line per embed field; a record with none of
them is not indexed. `record_search` takes `type`, `text`, `limit` (1 to 100, default 10)
and a `filter` as in `record_query`, and returns the most similar records first, by cosine
similarity. With `{ "type": "story", "text": "robot", "filter": { "tags": { "contains":
"scifi" } } }` (the scores are illustrative; they come back as full floating-point
numbers, not rounded):

```json
{ "records": [ { "type": "story", "id": "0002", "score": 0.7142857142857143,
                 "data": { "title": "The Cyberiad", "plot": "Two robot constructors build a machine", "tags": ["scifi"] } },
               { "type": "story", "id": "0001", "score": 0.02324786396431489, "data": { ... } } ],
  "warnings": [] }
```

The vectors live in `_index.yaml` in the type's directory: the model, the vector length
and, per record, the SHA-256 of its text and its vector. The index is derived data;
deleting it loses nothing. Before every search the index is brought in line with the
records, so files edited by hand and a changed `embed` list are caught up, and a new model
rebuilds it.

A record is stored even when its embedding fails. The result then carries a warning, and
the next search tries again:

```json
"warnings": [ { "id": "0001", "reason": "embedding failed: Langertha::Engine::Ollama request failed: 500 Can't connect to 127.0.0.1:9 ..." } ]
```

## Using it from Perl

`bin/mcp-data` is a few lines around the class `MCP::Data`. To serve it from your own
program, or to call tools without the protocol:

```perl
use MCP::Data;
use MCP::Data::Backend::YAML;

my $data = MCP::Data->new(
  backend => MCP::Data::Backend::YAML->new( dir => '/home/me/mcp-data' ),
);

my $res = $data->call_tool( record_get => { type => 'author', id => '0001' } );
# { ok => 1, result => { record => { type => 'author', id => '0001', data => {...} } } }
# { ok => 0, error  => { code => 'unknown_record', message => '...', details => [] } }

my $server = $data->server;            # an MCP::Server with every tool registered
$server->log->handle( \*STDERR );
$server->to_stdio;
```

`embedder` is optional: `MCP::Data::Embedder->from_options( engine => 'OpenAI', model =>
'...' )`, or any object with `embed($text)`, returning a list of numbers, and `model`.

## Writing a backend

A backend is a [Moo](https://metacpan.org/pod/Moo) class that does
`MCP::Data::Role::Backend`: ten methods, `type_names`, `load_type`, `save_type`,
`delete_type`, `count_records`, `create_record`, `get_record`, `update_record`,
`delete_record` and `find_records`. A backend that can store and compare vectors also does
`MCP::Data::Role::Backend::Vectors` (`vector_state`, `reset_vectors`, `put_vector`,
`delete_vector`, `nearest_vectors`); the server embeds, the backend only stores. Domain
errors are `MCP::Data::Error` objects; their messages reach the AI, so they name no file
paths.

`MCP::Data::Test::Backend` is the contract test, installed with the distribution. Give it
a factory that builds a fresh, empty backend each time:

```perl
use Test::More;
use MCP::Data::Test::Backend qw( backend_ok );

backend_ok( sub { My::Backend->new( ... ) }, 'My::Backend' );

done_testing;
```

It checks types, records, characters that mean something in YAML or JSON, name checks,
`find_records`, and the vector methods when the backend does that role.
`t/backend-yaml-contract.t` runs it for the YAML backend.

## Limits

On purpose, in this version:

- **One machine.** Several processes may write to a data directory; a lock file keeps them
  apart (see [The data directory](#the-data-directory)). Not on NFS or SMB, and not while
  someone edits the files by hand.
- **No MCP over HTTP.** `mcp-data` speaks stdio. The [REST API](#rest-api) is a separate
  program with keys and users, plain HTTP, and no tenants: every key sees all data.
- **No joins, no OR.** A query covers one type; all conditions must hold.
- **No ref check on delete.** Deleting a record leaves refs to it pointing to nothing.
- **No indexes.** The YAML backend reads every record file of a type for each query and
  compares vectors in plain Perl. It is meant for the amount of data a person keeps by
  hand; a large data set wants a database backend.

## Reference documentation

The full reference is the POD in the modules (`perldoc` after installing):

- [mcp-data](bin/mcp-data): options, environment, client configuration
- [mcp-data-api](bin/mcp-data-api): the REST server, its options and exit status
- [MCP::Data::REST](lib/MCP/Data/REST.pm): routes, bodies, status codes, authentication
- [MCP::Data::OpenAPI](lib/MCP/Data/OpenAPI.pm): the OpenAPI document and its limits
- [MCP::Data::Config](lib/MCP/Data/Config.pm): every key of the configuration file
- [MCP::Data](lib/MCP/Data.pm): every tool with its arguments and results, references, errors
- [MCP::Data::Type](lib/MCP/Data/Type.pm): field types and how strictly values are checked
- [MCP::Data::Filter](lib/MCP/Data/Filter.pm): operators, sort, `limit` and `offset`
- [MCP::Data::Backend::YAML](lib/MCP/Data/Backend/YAML.pm): directory layout, editing by hand
- [MCP::Data::Search](lib/MCP/Data/Search.pm), [MCP::Data::Embedder](lib/MCP/Data/Embedder.pm): similarity search
- [MCP::Data::Role::Backend](lib/MCP/Data/Role/Backend.pm),
  [MCP::Data::Role::Backend::Vectors](lib/MCP/Data/Role/Backend/Vectors.pm),
  [MCP::Data::Test::Backend](lib/MCP/Data/Test/Backend.pm): writing and testing a backend
- [MCP::Data::Error](lib/MCP/Data/Error.pm): error codes

The source files use the POD shortcuts of `[@Author::GETTY]` (`=attr`, `=method`); the
built distribution has plain POD.

## Development

```sh
prove -lr t
dzil test
```

The server is built on [MCP](https://metacpan.org/pod/MCP) 0.15 (`MCP::Server`).

## License

This is free software; you can redistribute it and/or modify it under the same terms as
the Perl 5 programming language system itself.
