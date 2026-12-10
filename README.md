# MCP::Data

An MCP server in Perl through which an AI defines simple data types, stores records of
them and queries them: a small database for an AI client. The data sits behind a backend
interface. The backend that ships keeps one directory per type and one YAML file per
record, so a human can read and edit the data with any text editor, and nothing needs a
database server.

- Types with fields of type `string`, `integer`, `number`, `boolean`, `date`, `list` and
  `ref` (a reference to a record of another type).
- Records are checked against their type before they are stored. A wrong value comes
  back to the AI as an error with the field name and the reason, so the AI can correct
  itself.
- Queries are a filter object, not a query language: equality and operators such as
  `gt`, `in`, `contains`, `exists`, plus sort, `limit` and `offset`.
- Optional similarity search over records, with an embedding engine from
  [Langertha](https://metacpan.org/pod/Langertha).

The server speaks MCP over stdio and is built on the
[MCP](https://metacpan.org/pod/MCP) distribution (0.15).

## Install

MCP::Data is not on CPAN yet. From a checkout:

```sh
cpanm --installdeps .
```

and run it with `perl -Ilib bin/mcp-data`, or build and install it with Dist::Zilla:

```sh
dzil install
```

Similarity search also needs Langertha, which is only a recommended dependency:

```sh
cpanm Langertha
```

## Start

```sh
mcp-data --dir ./data
mcp-data --dir ./data --embedding-engine OpenAI --embedding-model text-embedding-3-small
mcp-data --dir ./data --embedding-engine Ollama --embedding-url http://localhost:11434 --embedding-model nomic-embed-text
```

`--dir` is required and is created if it does not exist. API keys come from the
environment, never from the command line: each Langertha engine reads its own variable,
for example `LANGERTHA_OPENAI_API_KEY`.

An MCP client starts `mcp-data` as a subprocess. Many clients take a JSON entry of this
form; where it goes depends on the client:

```json
{
  "mcpServers": {
    "data": {
      "command": "mcp-data",
      "args": ["--dir", "/home/me/mcp-data"]
    }
  }
}
```

## Tools

| Tool | Does |
|---|---|
| `type_define` | create a type, or replace its definition if all its records still fit |
| `type_list` | names, descriptions and record counts of all types; a type whose stored definition cannot be read is named in `warnings` |
| `type_get` | the definition of one type |
| `type_delete` | delete a type that has no records and that no other type refers to |
| `record_create` | store a record, with a given id or the next free number |
| `record_get` | read one record |
| `record_update` | change some fields of a record; `null` removes a field |
| `record_delete` | delete a record |
| `record_query` | find records by filter, sorted and paged |
| `record_search` | similarity search; only with `--embedding-engine` |

## Example

The AI calls `type_define` twice:

```json
{ "name": "company",
  "fields": { "name": { "type": "string", "required": true } } }
```

```json
{ "name": "contact",
  "description": "People we deal with",
  "fields": {
    "name":    { "type": "string", "required": true },
    "born":    { "type": "date" },
    "company": { "type": "ref", "ref_type": "company" },
    "tags":    { "type": "list", "items": "string" },
    "plz":     { "type": "string" } } }
```

then `record_create` twice, the first time with an id of its own:

```json
{ "type": "company", "id": "analytical", "data": { "name": "Analytical Engine" } }
```

```json
{ "type": "contact",
  "data": { "name": "Ada Lovelace", "born": "1815-12-10", "company": "analytical",
            "tags": ["math", "london"], "plz": "01234" } }
```

The second record gets the id `0001`. The data directory now holds:

```
data/
  company/
    _type.yaml
    analytical.yaml
  contact/
    _type.yaml
    0001.yaml
```

`data/contact/0001.yaml` holds only the fields:

```yaml
born: 1815-12-10
company: analytical
name: Ada Lovelace
plz: '01234'
tags:
- math
- london
```

and `data/contact/_type.yaml` the definition:

```yaml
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
  plz:
    type: string
  tags:
    items: string
    type: list
name: contact
```

`record_query` with

```json
{ "type": "contact", "filter": { "tags": { "contains": "london" } } }
```

returns the record, the number of matches and the files it had to skip:

```json
{ "records": [ { "type": "contact", "id": "0001",
                 "data": { "name": "Ada Lovelace", "born": "1815-12-10", "company": "analytical",
                           "plz": "01234", "tags": ["math", "london"] } } ],
  "total": 1,
  "warnings": [] }
```

A wrong value is refused with the field and the reason. `record_create` with
`"born": "2023-02-30"` returns an error result (`isError`) with the text

```
invalid_data: 1 problem
- born: expected date, got "2023-02-30"
```

and a `company` that names no existing record gives `dangling_ref`. The first line is the
code and the message, then one line per detail. When the message only repeats the details,
it is replaced by their count, so each detail appears once.

When you edit the files by hand, quote text that looks like a number: YAML reads
`plz: 01234` as the number 1234. The details are in the documentation of
MCP::Data::Backend::YAML.

## Documentation

The reference is the POD in the modules:

- [bin/mcp-data](bin/mcp-data): options, environment, client configuration
- [MCP::Data](lib/MCP/Data.pm): every tool with its arguments and results, references,
  the vector index, error codes
- [MCP::Data::Type](lib/MCP/Data/Type.pm): field types and how strictly values are checked
- [MCP::Data::Filter](lib/MCP/Data/Filter.pm): filter operators, sort, `limit` and `offset`
- [MCP::Data::Backend::YAML](lib/MCP/Data/Backend/YAML.pm): directory layout and editing files by hand
- [MCP::Data::Role::Backend](lib/MCP/Data/Role/Backend.pm) and
  [MCP::Data::Role::Backend::Vectors](lib/MCP/Data/Role/Backend/Vectors.pm): writing your own backend
- [MCP::Data::Test::Backend](lib/MCP/Data/Test/Backend.pm): the contract test for backends
- [MCP::Data::Search](lib/MCP/Data/Search.pm) and [MCP::Data::Embedder](lib/MCP/Data/Embedder.pm): similarity search
- [MCP::Data::Error](lib/MCP/Data/Error.pm): error codes

The source files use the shortcut commands of `[@Author::GETTY]`, which only the built
distribution turns into plain POD. Read the documentation of the installed modules, for
example `perldoc MCP::Data::Type`, or on metacpan once the distribution is released.

## Development

```sh
prove -lr t
dzil test
```

## License

This is free software; you can redistribute it and/or modify it under the same terms as
the Perl 5 programming language system itself.
