# MCP::Data: Konfiguration und REST-API

Stand 2026-12-10. Ergänzt `2026-12-09-mcp-data-design.md`. Kennzeichnung wie dort:
**[Owner]** hat der Inhaber gesagt, alles andere ist Festlegung der Hauptsession
(**[Vorschlag]**). Technische Fakten zu Mojolicious, OpenAPI, Auth und Locking kommen aus
`docs/research/rest-api.md`.

## Absicht

- Über eine Konfiguration genau festlegen, wer die Typen bestimmt: ob die KI Typen
  definieren darf, oder ob der Betreiber sie selbst vorgibt, auch viele. **[Owner]**
- Dieselben Daten zusätzlich über eine normale REST-API erreichbar machen, für alles, was
  auch MCP kann, geschützt per API-Key oder Passwort aus der Konfiguration. **[Owner]**
- Auf Wunsch eine OpenAPI-Beschreibung und eine Swagger-Oberfläche, beides automatisch aus
  den Typen. **[Owner]**
- Der sichere Weg: nur `localhost`, solange keine Zugangsdaten gesetzt sind. **[Owner]**
- Später sollen Treiber das Schema selbst aus einer Datenbank lesen können. Das wird jetzt
  nicht gebaut, aber nichts hier darf es verbauen. **[Owner]**

## Ziele

1. Eine Konfigurationsdatei (YAML) beschreibt Datenverzeichnis, Typ-Regeln, Embedding und
   API. Die bisherigen Kommandozeilen-Optionen bleiben und gehen vor.
2. `schema: open` (Vorgabe, Verhalten wie bisher) oder `schema: locked`: bei `locked` gibt
   es `type_define` und `type_delete` weder über MCP noch über die API.
3. Vorgegebene Typen in der Konfiguration. Sie werden beim Start angelegt oder geprüft und
   sind für die KI und die API schreibgeschützt, auch bei `schema: open`.
4. Ein eigener Befehl startet die REST-API als lang laufenden HTTP-Server auf demselben
   Datenverzeichnis. Jede Anfrage geht durch dieselben Prüfungen wie ein MCP-Werkzeug.
5. Der MCP-Server und der API-Server dürfen gleichzeitig auf dasselbe Verzeichnis
   schreiben. (Bisher ein Nicht-Ziel; das fällt hiermit weg.)
6. `GET /openapi.json` und, wenn eingeschaltet, eine Swagger-Oberfläche.

## Nicht-Ziele

- MCP über HTTP (Streamable HTTP). MCP bleibt stdio.
- Rechte pro Typ oder pro Datensatz; Benutzerverwaltung. Es gibt nur Zugangsschlüssel mit
  `read` oder `write`.
- TLS im Server. Wer die API ins Netz stellt, setzt einen Reverse-Proxy davor.
- Schema aus einer Datenbank lesen (später, als Treiber).

## Ansätze

| Ansatz | Vorteil | Nachteil |
|---|---|---|
| **A: eigener Befehl für die API, Locking im YAML-Backend** (gewählt) | API läuft dauerhaft, unabhängig davon, wann ein KI-Client seinen MCP-Prozess startet und beendet; jeder Prozess ist einfach | braucht Locking für mehrere Schreiber |
| B: ein Prozess für MCP und API | nur ein Schreiber | der MCP-Prozess gehört dem KI-Client und endet mit dessen Sitzung; die API wäre dann weg; stdio und HTTP in einer Ereignisschleife |
| C: API ruft einen laufenden MCP-Server | — | MCP-stdio hat keinen zweiten Eingang; unnötig verschachtelt |

A, weil eine API dauerhaft erreichbar sein muss, ein MCP-stdio-Prozess das aber nicht ist.
Das Locking ist im YAML-Backend klein: ein exklusives `flock` auf eine Sperrdatei im
Datenverzeichnis (`.lock`) um jede ganze Schreiboperation: Prüfung, Ref-Prüfung, ID-Vergabe,
Schreiben und Index. Eine Sperre pro Datei reicht nicht, weil `spew` per Umbenennen schreibt
(`docs/research/rest-api.md` §5). NFS und gleichzeitiges Bearbeiten von Hand sind nicht
unterstützt.

## Konfiguration

```yaml
dir: ./data                    # Pflicht, wenn nicht per --dir
schema: open                   # open | locked
types:                         # vorgegebene Typen, schreibgeschützt
  book:
    description: Ein Buch
    fields:
      title:  { type: string, required: true }
      year:   { type: integer }
      author: { type: ref, ref_type: author }
  author:
    fields:
      name: { type: string, required: true }
embedding:                     # wie --embedding-*
  engine: OpenAI
  model: text-embedding-3-small
api:
  listen: http://127.0.0.1:3000
  keys:                        # Bearer-Token oder X-API-Key
    - name: reporting
      key_env: MCP_DATA_KEY_REPORTING   # Wert aus der Umgebung
      access: read
    - name: admin
      key: "…"                 # oder direkt, dann Datei nur für den Betreiber lesbar
      access: write
  users:                       # HTTP Basic
    - name: frank
      password_env: MCP_DATA_PW_FRANK
      access: write
  openapi: true                # Vorgabe true
  swagger_ui: false            # Vorgabe false
```

- `mcp-data --config FILE` und `mcp-data-api --config FILE`; beide lesen dieselbe Datei.
- Ein Schlüssel oder Passwort steht entweder direkt in der Datei oder, besser, in einer
  Umgebungsvariablen (`*_env`). Fehlt die Variable, startet der Server nicht.
- Unbekannte Schlüssel in der Datei sind ein Startfehler (Tippfehler sollen auffallen).

### Vorgegebene Typen

- Beim Start: fehlt der Typ, wird er angelegt; gibt es ihn mit anderer Definition, wird er
  auf die Definition der Konfiguration gebracht, mit denselben Regeln wie `type_define`
  (passen vorhandene Datensätze nicht, startet der Server nicht und nennt die Gründe).
- Danach gilt der Typ als geschützt: `type_define` und `type_delete` auf ihn liefern den
  neuen Fehlercode `type_protected`. Datensätze darin bleiben frei änderbar.
- `type_list` und `type_get` zeigen geschützte Typen mit `"protected": true`.
- Der Weg für spätere Datenbank-Treiber: ein Backend kann Typen als geschützt melden (eigene
  Rolle, später). Die Server-Logik fragt nur „ist geschützt?“, egal woher.

### `schema: locked`

- `type_define` und `type_delete` werden nicht angeboten (fehlen in `tools/list`), über die
  API gibt es `403` mit Code `schema_locked`.
- Typen kommen dann nur aus der Konfiguration oder aus Dateien, die der Betreiber selbst ins
  Verzeichnis legt.

## REST-API

Ein JSON-Dokument je Antwort. Jede Route ruft intern `call_tool` mit denselben Argumenten,
die das MCP-Werkzeug bekäme. Damit gelten dieselben Prüfungen und dieselben Fehlercodes.

| Methode und Pfad | Werkzeug | Erfolg |
|---|---|---|
| `GET /types` | `type_list` | 200 |
| `GET /types/{name}` | `type_get` | 200 |
| `PUT /types/{name}` | `type_define` | 200 |
| `DELETE /types/{name}` | `type_delete` | 200 |
| `GET /data/{type}` | `record_query` (Filter als Query-Parameter `filter`, JSON) | 200 |
| `POST /data/{type}/query` | `record_query` (Filter im Body) | 200 |
| `POST /data/{type}` | `record_create` (ID optional im Body) | 201 |
| `GET /data/{type}/{id}` | `record_get` | 200 |
| `PATCH /data/{type}/{id}` | `record_update` | 200 |
| `PUT /data/{type}/{id}` | `record_create` mit dieser ID | 201 |
| `DELETE /data/{type}/{id}` | `record_delete` | 200 |
| `POST /data/{type}/search` | `record_search` (nur mit Embedder) | 200 |
| `GET /openapi.json` | — | 200 |
| `GET /docs` | Swagger-Oberfläche, wenn `swagger_ui: true` | 200 |

- Antwortkörper bei Erfolg: das `result` des Werkzeugs, unverändert. Bei Fehler:
  `{"error": {"code", "message", "details"}}`.
- Statuscodes: `400` für `invalid_*`, `dangling_ref` und `not_searchable`; `401` ohne gültige Zugangsdaten
  (mit `WWW-Authenticate`); `403` für `read`-Schlüssel bei Schreibzugriff (`access_denied`), `schema_locked`
  und `type_protected`; `404` für `unknown_type`, `unknown_record`, unbekannte Route;
  `409` für `record_exists`, `type_not_empty`, `type_referenced`, `type_incompatible`;
  `502` für `embedding_failed`; `500` für `unreadable_type` und `unreadable_record` (kaputte Datei auf dem Server, Meldung bleibt sichtbar) und für `internal` (fester Text, Einzelheiten nur ins
  Log, wie bei MCP: kein Pfad erreicht je den Client).
- Ohne `keys` und `users` startet die API nur auf einer Loopback-Adresse (`127.0.0.1`,
  `::1`, `localhost`); auf jeder anderen Adresse ist das ein Startfehler.
- `/openapi.json` und `/docs` brauchen dieselben Zugangsdaten wie die Daten.

## OpenAPI

- Wird bei jeder Anfrage aus den aktuellen Typen erzeugt (Typen können sich ändern).
  OpenAPI 3.1.0 (alle Swagger-UI-5.x zeigen es; `docs/research/rest-api.md` §2).
- Je Typ ein Schema: `string` → `string`, `integer` → `integer`, `number` → `number`,
  `boolean` → `boolean`, `date` → `string` mit `format: date`, `list` → `array` mit
  `items`, `ref` → `string` mit Beschreibung des Zieltyps. Pflichtfelder in `required`.
- Je Typ die Pfade unter `/data/{type}` ausgeschrieben, damit Swagger echte Formulare zeigt.
- `securitySchemes` nur für die konfigurierten Arten (Bearer, API-Key-Header, Basic).
- Swagger UI kommt aus jsDelivr, `swagger-ui-dist@5.36.0`, mit SRI; kein JavaScript im Paket.

## Embedding

Gibt es schon (`record_search`, Langertha). Neu ist nur, dass die Einstellungen auch in der
Konfigurationsdatei stehen können und dass die API `POST /data/{type}/search` anbietet.

## Offen für den Bau

- Modulnamen: `MCP::Data::Config`, `MCP::Data::API` (Mojolicious-App), Befehl
  `bin/mcp-data-api`.
- Logformat der API (Zugriffslog auf stderr, ohne Schlüssel).
