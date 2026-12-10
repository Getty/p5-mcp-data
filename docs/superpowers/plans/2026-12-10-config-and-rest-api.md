# Konfiguration und REST-API: Bauplan

> **Für Agenten:** Karten auf dem karr-Board, eine Karte je Aufgabe; der Ablauf je Karte
> steht in `.claude/rules/mcp-data-rules.md` (Test zuerst, Code, Check, Review, Commit).

**Ziel:** Eine Konfigurationsdatei legt fest, wer Typen bestimmt (KI, Betreiber, beide), und
ein eigener Befehl stellt dieselben Daten als REST-API mit OpenAPI und Swagger UI bereit.

**Architektur:** `MCP::Data::Config` liest die Datei, `MCP::Data` bekommt `schema` und
`protected_types`, das YAML-Backend eine Schreibsperre, `MCP::Data::REST` (Mojolicious-
Unterklasse) bildet Routen auf `call_tool` ab, `MCP::Data::OpenAPI` erzeugt das Dokument.

**Technik:** Perl, Moo, Mojolicious 9.49 (kommt mit MCP 0.15), YAML::PP, Test::Mojo.

**Entwurf:** `docs/superpowers/specs/2026-12-10-config-and-rest-api-design.md`.
**Fakten:** `docs/research/rest-api.md` (Mojolicious, OpenAPI 3.1.0, Swagger UI 5.36.0 mit SRI,
RFC 6750/7617, `flock`).

## Globale Vorgaben

- Kein Pfad erreicht je den Client, auch nicht über HTTP (`internal` → fester Text).
- Jede REST-Route ruft `call_tool`; keine eigene Prüflogik in der REST-Schicht außer Auth,
  Statuscode und dem Umbau von Pfad/Query/Body in Werkzeug-Argumente.
- Keine neue Abhängigkeit außer Mojolicious als direkte Angabe in `cpanfile` (ist schon da
  über MCP). Swagger UI aus jsDelivr, `swagger-ui-dist@5.36.0`, mit SRI.
- Vorgabe-Adresse `http://127.0.0.1:3000`. Ohne `keys`/`users` nur Loopback.
- Geheimnisse nie in Logs, Fehlermeldungen oder `--help`-Ausgaben.

## Review-Fokus

1. Zwei Prozesse schreiben gleichzeitig: keine doppelte ID, kein halber Datensatz, Index
   bleibt lesbar.
2. Ein `read`-Schlüssel versucht zu schreiben (jede schreibende Route, auch `search`, das den
   Index schreibt: Suche ist Lesen und darf es).
3. Falscher, leerer, abgeschnittener Bearer/Basic-Header; Groß-/Kleinschreibung des Schemas.
4. Ein vorgegebener Typ in der Konfiguration passt nicht zu vorhandenen Datensätzen: klarer
   Startfehler, nichts geändert.
5. Ungültiges JSON, kein Objekt, falscher Content-Type im Body: 400 mit `invalid_argument`.

---

### Aufgabe 1 (Karte): Konfigurationsdatei

**Dateien:** neu `lib/MCP/Data/Config.pm`, `bin/mcp-data` (Option `--config`), Tests
`t/config.t`, `t/cli-config.t`.

**Schnittstelle:**
- `MCP::Data::Config->load($file)` → Objekt mit `dir`, `schema` (`open`|`locked`),
  `types` (HashRef Name → Definition), `embedding` (HashRef `engine`, `model`, `url`),
  `api` (HashRef, siehe Entwurf; mit aufgelösten Geheimnissen). Wirft `MCP::Data::Error`
  `invalid_config` mit Details `{field => 'api.keys[1].key_env', reason => ...}`.
- `MCP::Data::Config->new(%hash)` für Tests und eingebettete Nutzung, gleiche Prüfung.
- Unbekannte Schlüssel → `invalid_config`. `*_env` ohne gesetzte Variable → `invalid_config`
  (nennt die Variable, nie einen Wert). `key` und `key_env` zugleich → Fehler.
- `bin/mcp-data`: `--config FILE`; Kommandozeilen-Optionen gehen vor; ohne `--dir` und ohne
  `dir` in der Datei → Exit 2 wie bisher.

**Tests:** jede Fehlerart oben; Vorrang der CLI; Geheimnis taucht in keiner Fehlermeldung auf.

### Aufgabe 2 (Karte): Typ-Regeln `schema` und geschützte Typen

**Dateien:** `lib/MCP/Data.pm`, `lib/MCP/Data/Error.pm` (neue Codes), `bin/mcp-data`, Tests
`t/tools-schema-locked.t`, `t/tools-protected.t`.

**Schnittstelle:**
- `MCP::Data->new( schema => 'open'|'locked', protected_types => { name => definition } )`.
- `BUILD` bringt jeden geschützten Typ auf seine Definition: fehlt → anlegen; anders →
  wie `type_define` (inkl. Prüfung vorhandener Datensätze); Fehler → `new` wirft mit den
  Gründen, nichts geändert.
- `schema => 'locked'`: `type_define`, `type_delete` fehlen in `tool_specs`/`tools/list`;
  `call_tool` darauf → `schema_locked`.
- Geschützter Typ: `type_define`/`type_delete` darauf → `type_protected`.
- `type_list`/`type_get`: `"protected": true` bei geschützten Typen (sonst Schlüssel weg).
- Methode `is_protected($name)` (der spätere Weg für Treiber mit eigenem Schema).

**Tests:** alle obigen; geschützter Typ, dessen Datensätze nicht passen → `new` scheitert,
Dateien unverändert.

### Aufgabe 3 (Karte): Schreibsperre für mehrere Prozesse

**Dateien:** `lib/MCP/Data/Role/Backend.pm` (optionale Methode), `lib/MCP/Data/Backend/YAML.pm`,
`lib/MCP/Data.pm` (Aufrufstelle), Tests `t/backend-yaml-lock.t`, `t/tools-concurrent.t`.

**Schnittstelle:**
- Optionale Backend-Methode `with_write_lock($code)`: führt `$code` unter einer exklusiven
  Sperre aus und gibt sein Ergebnis zurück. Fehlt sie, ruft `MCP::Data` `$code` direkt.
- YAML: `flock LOCK_EX` auf `<dir>/.lock` (Datei wird angelegt; `type_names` und die
  Datensatz-Suche ignorieren sie). `flock`-Warnungen fatal: ohne Sperre kein Schreiben.
  Verschachtelte Aufrufe im selben Prozess sperren nicht doppelt.
- `MCP::Data::call_tool` legt jedes schreibende Werkzeug ganz in `with_write_lock`
  (Prüfung, Ref-Prüfung, ID-Wahl, Schreiben, Index), und `record_search` wegen des
  Index-Nachziehens ebenfalls.

**Tests:** zwei Prozesse legen je 200 Datensätze ohne ID an → 400 verschiedene Dateien, alle
lesbar; Vertragstest grün.

### Aufgabe 4 (Karte): REST-Server

**Dateien:** neu `lib/MCP/Data/REST.pm`, neu `bin/mcp-data-api`, `cpanfile` (Mojolicious),
Tests `t/rest-*.t` mit Test::Mojo.

**Schnittstelle:**
- `MCP::Data::REST->new( data => $mcp_data, auth => { keys => [...], users => [...] },
  openapi => 1, swagger_ui => 0 )` — eine Mojolicious-Unterklasse; `data` ist ein fertiges
  `MCP::Data`.
- Routen, Statuscodes und Fehlerform wie im Entwurf. `GET /data/{type}`: Query-Parameter
  `filter` (JSON-Text), `sort` (JSON-Text), `limit`, `offset`.
- Auth in einem `under`: `Authorization: Bearer`, `X-API-Key`, Basic; Vergleich mit
  `Mojo::Util::secure_compare` über SHA-256; 401 mit einem `WWW-Authenticate` je Art;
  `read` darf GET und `query`/`search`, sonst 403 `access_denied`.
- `bin/mcp-data-api --config FILE [--listen URL]`: baut `MCP::Data` wie `mcp-data`, startet
  `Mojo::Server::Daemon` (nicht die Mojo-Kommandoschicht), SIGTERM/SIGINT → geordnet
  beenden. Ohne Zugangsdaten und mit Nicht-Loopback-Adresse → Exit 2.
- Zugriffslog auf stderr: Methode, Pfad, Status, Name des Schlüssels/Benutzers; nie das
  Geheimnis.

**Tests:** jede Route einmal erfolgreich und einmal mit Fehler; Statuscode-Tabelle; Auth-Fälle
aus dem Review-Fokus; Loopback-Regel; kein Pfad in einer 500-Antwort.

### Aufgabe 5 (Karte): OpenAPI und Swagger UI

**Dateien:** neu `lib/MCP/Data/OpenAPI.pm`, `lib/MCP/Data/REST.pm` (zwei Routen), Tests
`t/openapi.t`, `t/rest-openapi.t`.

**Schnittstelle:**
- `MCP::Data::OpenAPI->document( data => $mcp_data, auth => {...}, base_url => ... )` →
  HashRef, OpenAPI 3.1.0. Typ-Abbildung wie im Entwurf; `ref` → `string` mit Beschreibung
  des Zieltyps; Pfade je Typ ausgeschrieben; `record_search`-Pfade nur mit Embedder;
  `type_define`/`type_delete`-Pfade fehlen bei `schema: locked`.
- `GET /openapi.json` (wenn `openapi`), `GET /docs` (wenn `swagger_ui`): HTML mit
  jsDelivr `swagger-ui-dist@5.36.0`, SRI und `crossorigin="anonymous"`, lädt `/openapi.json`.

**Tests:** Dokument ist gültiges JSON, Version `3.1.0`, ein Schema je Typ mit richtigen
`required`; ändert sich ein Typ, ändert sich das Dokument; `/docs` nur wenn eingeschaltet.

### Aufgabe 6 (Karte): Doku

**Dateien:** `README.md` (Abschnitte Konfiguration, REST-API), POD von `Config.pm`,
`REST.pm`, `OpenAPI.pm`, `bin/mcp-data-api`; Entwurf `2026-12-09` (Nicht-Ziel „mehrere
Schreiber“ als aufgehoben markieren).

### Aufgabe 7 (Karte): Live-Probe

`mcp-data-api` echt starten, mit `curl` jede Route, Swagger UI im Browser-freien Test (HTML
lädt, `/openapi.json` passt), parallel ein MCP-Live-Lauf mit `claude -p` auf demselben
Verzeichnis. Funde werden Karten.

## Reihenfolge

1. Zuerst k35 (läuft), dann k36 (berührt `MCP::Data->new`, vor Aufgabe 2).
2. Parallel: Aufgabe 1 (Config, bin), Aufgabe 3 (YAML-Sperre) und Aufgabe 5 Teil
   `OpenAPI.pm` (eigene Datei).
3. Dann Aufgabe 2 (Data.pm), dann Aufgabe 4, dann Aufgabe 5 Routen, dann 6 und 7.
4. k37 (Kleinkram) in eine Lücke, wo die Dateien frei sind.
