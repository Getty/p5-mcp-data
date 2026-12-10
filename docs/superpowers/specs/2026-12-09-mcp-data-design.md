# MCP::Data: Entwurf

Stand 2026-12-09. Grundlage für den Bauplan und die Karten. Protokoll-Fakten stammen aus
`docs/research/mcp-spec.md` (Spec-Revision `2026-07-28`, `MCP` 0.15), nicht aus dem Gedächtnis.

Kennzeichnung: **[Owner]** hat der Projektinhaber gesagt. **[Vorschlag]** ist eine Festlegung
der Hauptsession, der der Inhaber nicht widersprochen hat. Alles ohne Kennzeichen ist
ebenfalls Vorschlag der Hauptsession.

## Absicht

MCP::Data ist ein MCP-Server in Perl, über den eine KI einfache Datentypen definiert,
Datensätze dazu ablegt und wieder abfragt: eine vereinfachte Datenbank. Was die Daten hält,
ist austauschbar: eine Backend-Schnittstelle hinter dem Server. **[Owner]**

Der erste Speicher sind Verzeichnisse mit YAML-Dateien, damit ein Mensch die Daten direkt
lesen kann, und damit es keine Datenbank-Abhängigkeit gibt. Eine Datenbank käme später als
DBIO-Treiber hinter derselben Schnittstelle. **[Owner]**

Ist ein Embedding angegeben (über Langertha), werden die Datensätze eingebettet, und eine
Ähnlichkeitssuche vergleicht Vektoren direkt auf den Dateien; die Vektoren liegen in einem
YAML-Index. **[Owner]**

## Ziele

1. Eine KI kann über MCP Typen anlegen, Datensätze anlegen, lesen, ändern, löschen und
   nach Feldwerten abfragen.
2. Die Daten liegen als lesbare YAML-Dateien, eine Datei pro Datensatz.
3. Fehler kommen so bei der KI an, dass sie sich korrigieren kann: mit Feldname und Grund.
4. Ein zweites Backend lässt sich schreiben, ohne den Server anzufassen; ein Vertragstest
   sagt, ob es stimmt.
5. Mit konfiguriertem Embedding gibt es eine Ähnlichkeitssuche über Datensätze.

## Nicht im ersten Bau

- HTTP-Transport (nur stdio). MCP selbst bleibt bei stdio; eine REST-API als eigener Prozess
  kam mit dem Entwurf vom 2026-12-10 (k41).
- Rechte, Mandanten, Authentifizierung. Für die REST-API aufgehoben: API-Schlüssel und
  Benutzer mit `read`/`write` (Entwurf 2026-12-10).
- ~~Mehrere gleichzeitig schreibende Prozesse auf demselben Verzeichnis.~~ Aufgehoben: die
  Schreibsperre `<dir>/.lock` (k40) erlaubt mehrere schreibende Prozesse auf einer Maschine.
- Umbau vorhandener Datensätze bei einer Typänderung (siehe „Typ ändern").
- Der DBIO-Treiber selbst.
- Prüfung, ob ein gelöschter Datensatz noch von anderen referenziert wird.
- Abfragen über mehrere Typen (Joins), ODER-Verknüpfungen, Volltextsuche.
- Veröffentlichung auf CPAN (nur auf Wort des Inhabers).

## Was es zum Fehlschlag machen würde

- Eine Anfrage erreicht das Backend ungeprüft (Typname, Id oder Feld aus der Anfrage wird
  zu einem Pfad außerhalb des Datenverzeichnisses).
- Die KI bekommt bei falscher Eingabe nur „Invalid arguments" oder „Internal error".
- Die YAML-Dateien sind für Menschen nicht mehr lesbar (Hilfsfelder, Vektoren im Datensatz).

## Randbedingungen

- CPAN-Distribution `MCP-Data`, Dist::Zilla mit `[@Author::GETTY]`. **[Owner]**
- Aufbau auf `MCP` 0.15 (`MCP::Server`, Mojolicious), Spec-Revision `2026-07-28`
  (Befund §2.1, §7).
- `MCP::Server` prüft das `input_schema` eines Werkzeugs, bevor dessen Code läuft, und
  antwortet bei Verstoß mit `-32602 "Invalid arguments"` ohne Detail; ein Werkzeug, das
  stirbt, wird zu `-32603 "Internal error"` (Befund §2.1, Lücken 1 und 2). Die Spec
  verlangt Eingabefehler als Werkzeug-Ergebnis mit `isError: true` (Befund §1.4).
- Anfragen sind nicht vertrauenswürdig und werden geprüft, bevor sie ein Backend erreichen
  (Projektregeln, Hazards).

## Wege, die zur Wahl standen

| Weg | Beschreibung | Abwägung |
|---|---|---|
| A: feste, kleine Werkzeugliste | Der Typ ist ein Parameter jedes Werkzeugs | stabile Liste; MCP::Data prüft Felder selbst gegen die Typdefinition |
| B: Werkzeuge pro Typ | `kontakt_create` usw. entstehen beim Definieren | Felder im Schema sichtbar; Liste ändert sich laufend und wächst, `MCP` 0.15 hat keine Paginierung für `tools/list` |
| C: ein Werkzeug mit Abfragesprache | `data(query: "…")` | eigene Sprache bauen und absichern |

Gewählt: **A**. **[Vorschlag]**; der Inhaber hat danach auf A weitergebaut, ohne es
ausdrücklich zu bestätigen. Gründe: Selbst prüfen müssen wir wegen der Lücke in `MCP` 0.15
ohnehin; der gepflegte `memory`-Server arbeitet ebenfalls mit 9 kleinen festen Werkzeugen
(Befund §3.1).

## Aufbau

```
KI-Client ──stdio──> bin/mcp-data
                        │
                     MCP::Data              baut den MCP::Server, registriert die Werkzeuge,
                        │                   fängt jeden Fehler und macht daraus isError-Ergebnisse
                        ├── MCP::Data::Type     Typdefinition, prüft Definitionen und Datensätze
                        ├── MCP::Data::Filter   prüft Filter gegen den Typ, wendet sie auf Datensätze an
                        ├── MCP::Data::Embedder (optional) Text -> Vektor über Langertha
                        ├── MCP::Data::Search   (optional) Text je Datensatz, Abgleich des Index, Suche
                        │
                     MCP::Data::Role::Backend            die Schnittstelle
                     MCP::Data::Role::Backend::Vectors   wahlweise: Vektoren halten und vergleichen
                        │
                     MCP::Data::Backend::YAML   Verzeichnisse und YAML-Dateien, YAML-Index
```

Regel der Schichten: `MCP::Data` prüft alles (Namen, Ids, Daten gegen den Typ, Filter gegen
den Typ) und ruft das Backend nur mit geprüften Werten. Das Backend prüft Namen und Ids
trotzdem noch einmal, bevor es einen Pfad baut, weil es auch ohne den Server benutzt werden
kann.

Objektsystem: Moo, Rolle über `Moo::Role`. YAML über `YAML::PP`. (Beides Vorschlag; lokal
installiert: Moo 2.005005, YAML::PP 0.41.0.)

## Typen

Eine Typdefinition hat einen Namen, eine optionale Beschreibung, Felder und optional die
Liste der Felder, die eingebettet werden.

```yaml
# data/kontakt/_type.yaml
name: kontakt
description: Menschen, mit denen wir zu tun haben
fields:
  name:
    type: string
    required: true
  geburtstag:
    type: date
  firma:
    type: ref
    ref_type: firma
  tags:
    type: list
    items: string
embed: [name, tags]
```

Feldtypen:

| Typ | Wert | Bemerkung |
|---|---|---|
| `string` | Text | |
| `integer` | ganze Zahl | |
| `number` | Zahl | |
| `boolean` | wahr/falsch | in YAML `true`/`false` |
| `date` | `YYYY-MM-DD` | als Text gespeichert, als Datum geprüft |
| `list` | Liste | `items` nennt den Elementtyp: `string`, `integer`, `number`, `boolean`, `date` |
| `ref` | Id eines Datensatzes | `ref_type` nennt den Zieltyp; beim Schreiben wird geprüft, dass Typ und Datensatz existieren |

Pro Feld: `type` (Pflicht), `required` (Standard: nein), `description` (optional), dazu
`items` bzw. `ref_type` bei `list` bzw. `ref`.

Namen: Typ- und Feldnamen passen auf `^[a-z][a-z0-9_]{0,63}$`; der Feldname `id` ist
reserviert (er bezeichnet in Filtern die Id des Datensatzes). Ids passen auf
`^[a-z0-9][a-z0-9_-]{0,63}$`. Damit kann kein Name ein Pfadtrenner, `..` oder eine der
reservierten Dateien `_type.yaml` und `_index.yaml` sein.

Ein Datensatz darf nur Felder enthalten, die der Typ kennt; unbekannte Felder sind ein
Fehler, kein stilles Weglassen.

### Wie streng geprüft wird

Geprüft wird nach dem Wert, nicht nach der JSON- oder YAML-Darstellung, und vor dem
Speichern wird auf den Feldtyp normalisiert. Dieselbe Regel gilt für Anfragen und für
Dateien, die ein Mensch bearbeitet hat.

| Typ | gültig | gespeichert als |
|---|---|---|
| `string` | jeder einfache Wert (auch Zahl oder Wahrheitswert), keine Liste, kein Objekt | Text |
| `integer` | passt auf `^-?[0-9]+$` (also auch `"5"`, nicht der Text `"5.0"`; eine JSON-Zahl `5.0` kommt dekodiert als 5 an und gilt, k21) | Zahl |
| `number` | sieht aus wie eine Dezimalzahl, kein `NaN`/`Inf` | Zahl |
| `boolean` | JSON/YAML-Wahrheitswert, `0`, `1`, `"true"`, `"false"` | Wahrheitswert |
| `date` | `YYYY-MM-DD` und ein echtes Kalenderdatum (`2023-02-30` ist ungültig) | Text |
| `list` | Liste, jedes Element nach `items` | Liste |
| `ref` | gültige Id | Text |

Folge für Handarbeit: YAML liest `plz: 01234` als Zahl 1234; wer führende Nullen will,
schreibt Anführungszeichen. Das gehört in die Dokumentation.

### Verweise

- `ref_type` muss beim Definieren noch nicht existieren, damit zwei Typen aufeinander
  verweisen können.
- Beim Schreiben eines Datensatzes müssen Zieltyp und Zieldatensatz existieren: bei
  `record_create` für alle `ref`-Felder, bei `record_update` nur für die `ref`-Felder, die die
  Änderung nennt (sonst ließe sich ein Datensatz nach dem Löschen seines Ziels gar nicht mehr
  ändern). Festlegung der Hauptsession vom 2026-12-09.
- Beim Lesen, Abfragen und beim Nachprüfen vorhandener Datensätze durch `type_define` wird
  nur die Form geprüft (gültige Id), nicht ob das Ziel noch da ist.
- `type_delete` lehnt ab, solange ein anderer Typ mit `ref_type` auf diesen Typ zeigt.

### Typ ändern

`type_define` auf einen vorhandenen Typ ersetzt die Definition, wenn alle vorhandenen
Datensätze auch gegen die neue Definition gültig sind. Sonst wird abgelehnt, mit den Ids
(höchstens 20) und Gründen der Datensätze, die nicht mehr passen würden. Es gibt keinen
automatischen Umbau. `type_delete` geht nur bei einem Typ ohne Datensätze.

## Datensätze

Eine Datei pro Datensatz, der Dateiname ist die Id, der Inhalt sind nur die Felder:

```yaml
# data/kontakt/0001.yaml
name: Ada Lovelace
geburtstag: 1815-12-10
firma: analytical
tags: [mathematik, london]
```

Id: Der Client darf eine Id mitgeben (z. B. `analytical`); ohne Angabe vergibt das Backend
die nächste freie Nummer, vierstellig mit führenden Nullen (höchste vorhandene Nummer + 1,
über 9999 hinaus ohne Auffüllung). Eine vorhandene Id ist ein Fehler.

Nach außen sieht ein Datensatz so aus: `{ "type": "kontakt", "id": "0001", "data": { … } }`.

`record_update` ändert teilweise: genannte Felder werden ersetzt, ein Feld mit Wert `null`
wird entfernt (bei Pflichtfeldern ein Fehler), nicht genannte Felder bleiben. Geprüft wird
das Ergebnis als Ganzes.

Von Hand bearbeitete Dateien: Lässt sich eine Datei nicht lesen oder passt sie nicht zum
Typ, meldet `record_get` das als Fehler mit Grund; `record_query` und `record_search`
überspringen sie und nennen sie in `warnings` (Id und Grund).

Schreiben geschieht über eine temporäre Datei und Umbenennen, damit ein Abbruch keine halbe
Datei hinterlässt.

## Abfrage

Keine Abfragesprache, sondern ein Filter-Objekt. Alle Bedingungen müssen zutreffen (UND).

```json
{ "type": "kontakt",
  "filter": { "firma": "analytical", "geburtstag": { "lt": "1900-01-01" }, "tags": { "contains": "london" } },
  "sort": [ { "field": "name", "dir": "asc" } ],
  "limit": 50, "offset": 0 }
```

- `{feld: wert}` ist Gleichheit.
- `{feld: {op: wert}}` mit `eq`, `ne`, `gt`, `gte`, `lt`, `lte`, `in` (Wert ist eine Liste),
  `contains` (bei `string`: Teiltext, ohne Groß/Klein-Unterschied; bei `list`: Element
  enthalten), `exists` (wahr/falsch).
- Mehrere Operatoren an einem Feld gelten gemeinsam.
- Vergleiche richten sich nach dem Feldtyp (Zahlen numerisch, `date` und `string` als Text).
  `gt/gte/lt/lte` gibt es nicht für `boolean`, `list`, `ref`.
- Das Pseudofeld `id` ist filter- und sortierbar (als Text; `contains` und `exists` gibt es
  dafür nicht).
- Auf `list`-Feldern gibt es nur `contains` und `exists`.
- Fehlt das Feld im Datensatz, trifft keine Bedingung zu, außer `exists: false`. Auch `ne`
  trifft dann nicht zu (wie `NULL` in SQL, damit ein Datenbank-Backend dasselbe liefert).
- Beim Sortieren stehen Datensätze ohne das Feld immer am Ende, egal in welcher Richtung;
  bei Gleichstand entscheidet die Id aufsteigend.
- Ein Filter auf ein unbekanntes Feld oder mit einem Operator, der zum Feldtyp nicht passt,
  ist ein Fehler.
- `limit`: Standard 50, höchstens 500. Das Ergebnis nennt `total` (Treffer vor
  `limit`/`offset`). Ohne `sort` wird nach Id sortiert.

`MCP::Data::Filter` prüft den Filter gegen den Typ und kann ihn auf einen Datensatz
anwenden. Das YAML-Backend liest die Dateien des Typs und benutzt das; ein späterer
DBIO-Treiber übersetzt denselben geprüften Filter in seine eigene Abfrage.

## Werkzeuge

| Werkzeug | Parameter | Ergebnis | Hinweise |
|---|---|---|---|
| `type_define` | `name`, `fields`, `description?`, `embed?` | die Typdefinition | idempotent |
| `type_list` | – | Namen, Beschreibungen, Anzahl Datensätze | nur lesend |
| `type_get` | `name` | die Typdefinition | nur lesend |
| `type_delete` | `name` | Bestätigung | zerstörend |
| `record_create` | `type`, `data`, `id?` | der Datensatz | |
| `record_get` | `type`, `id` | der Datensatz | nur lesend |
| `record_update` | `type`, `id`, `data` | der Datensatz | idempotent |
| `record_delete` | `type`, `id` | Bestätigung | zerstörend |
| `record_query` | `type`, `filter?`, `sort?`, `limit?`, `offset?` | `records`, `total`, `warnings` | nur lesend |
| `record_search` | `type`, `text`, `limit?`, `filter?` | `records` mit `score`, `warnings` | nur lesend; nur vorhanden, wenn ein Embedding konfiguriert ist |

Alle Werkzeuge setzen die vier Annotationen ausdrücklich (`readOnlyHint`, `destructiveHint`,
`idempotentHint`, `openWorldHint: false`), weil die Standardwerte der Spec ungünstig sind
(Befund §1.4). Ausnahme: `record_search` ruft einen Embedding-Dienst, also
`openWorldHint: true`.

Ergebnisse gehen als strukturierter Inhalt plus JSON-Text zurück (`structured_result`,
Befund §2.1).

### Fehler

Jeder fachliche Fehler ist ein Werkzeug-Ergebnis mit `isError: true` und einem Text, der
sagt, was falsch war und wo: unbekannter Typ, unbekannte Id, Id schon vergeben, Feld fehlt,
Feld unbekannt, falscher Feldtyp (mit Feldname, erwartetem Typ, erhaltenem Wert),
ungültiger Name, ungültiger Filter, Verweis zeigt ins Leere.

Daraus folgt für den Bau:

- Das `input_schema` nach außen beschreibt die Parameter (Namen, Beschreibungen, grobe
  Form), erzwingt aber nichts, was `MCP::Server` mit einem nackten `-32602` beantworten
  würde. Die eigentliche Prüfung macht MCP::Data im Werkzeug-Code. Wie locker das Schema
  dafür sein muss, legt der Bau fest; der Test dafür ist: falscher Parametertyp und
  fehlender Pflichtparameter ergeben ein `isError`-Ergebnis mit Parametername.
- Jeder Werkzeug-Code läuft in einem Fang-Block. Unerwartete Fehler (Platte voll, Fehler im
  eigenen Code) werden ebenfalls zu `isError`-Ergebnissen, mit kurzer Meldung an die KI und
  vollem Text auf stderr; Pfade außerhalb des Datenverzeichnisses stehen nicht in der
  Meldung an die KI.

## Backend-Schnittstelle

`MCP::Data::Role::Backend` verlangt:

| Methode | Aufgabe |
|---|---|
| `type_names` | Namen aller Typen |
| `load_type($name)` | Typdefinition oder nichts |
| `save_type($type)` | anlegen oder ersetzen |
| `delete_type($name)` | Typ entfernen (Aufrufer hat geprüft, dass er leer ist) |
| `count_records($type_name)` | Anzahl |
| `create_record($type_name, $id_or_undef, $data)` | legt an, gibt die Id zurück; stirbt bei vorhandener Id |
| `get_record($type_name, $id)` | Daten oder nichts |
| `update_record($type_name, $id, $data)` | ersetzt den ganzen Datensatz |
| `delete_record($type_name, $id)` | entfernt |
| `find_records($type, $filter_or_undef)` | geprüfter Filter mit `sort`, `limit`, `offset`; ohne Filter alle Datensätze des Typs nach Id; gibt Datensätze, `total`, `warnings` |

Wahlweise, für Backends mit Ähnlichkeitssuche, die Rolle
`MCP::Data::Role::Backend::Vectors`. Das Backend hält und vergleicht nur Vektoren; den Text
bilden, einbetten und den Abgleich steuern macht `MCP::Data::Search` darüber. So braucht
ein Backend kein Langertha, und ein Datenbank-Backend kann den Vergleich der Datenbank
überlassen.

| Methode | Aufgabe |
|---|---|
| `vector_state($type_name)` | `{ model, dimensions, hashes => { id => hash } }`, leer wenn kein Index |
| `reset_vectors($type_name, $model, $dimensions)` | Index leeren und Modell festhalten |
| `put_vector($type_name, $id, $hash, $vector)` | Eintrag setzen |
| `delete_vector($type_name, $id)` | Eintrag entfernen (kein Fehler, wenn er fehlt) |
| `nearest_vectors($type_name, $vector, $limit, $ids_or_undef)` | die `limit` ähnlichsten als `[{ id, score }]`, absteigend; `$ids` schränkt ein |

`MCP::Data` bietet `record_search` an, wenn das Backend diese Rolle hat und ein Embedder
gesetzt ist.

Fehler meldet ein Backend über Ausnahmen; fachliche Ausnahmen (Id vorhanden, Datei
unlesbar) sind als solche erkennbar (eigene Ausnahmeklasse), damit `MCP::Data` sie von
unerwarteten unterscheiden kann.

Der Vertragstest ist ein ausgeliefertes Modul, `MCP::Data::Test::Backend` unter `lib/`, das
eine Fabrik für ein leeres Backend bekommt und die ganze Schnittstelle prüft (die
Vektor-Rolle nur, wenn das Backend sie hat). Ausgeliefert, damit auch ein Backend aus einer
anderen Distribution, etwa der DBIO-Treiber, ihn benutzen kann. Das YAML-Backend läuft
dagegen in einem temporären Verzeichnis. Ein zweites Backend nur für Tests (im Speicher) wird nicht gebaut.

## YAML-Backend

```
data/
  kontakt/
    _type.yaml
    _index.yaml      # nur mit Embedding
    0001.yaml
    0002.yaml
  firma/
    _type.yaml
    analytical.yaml
```

Ein Verzeichnis pro Typ. `find_records` liest alle Datensatz-Dateien des Typs, wendet den
Filter an, sortiert, schneidet zu. Es gibt keinen Zwischenspeicher; die Dateien sind die
Wahrheit, und von Hand geänderte Dateien wirken sofort.

## Embedding und Ähnlichkeitssuche

Wahlweise. Ohne Embedding-Angabe lädt MCP::Data Langertha nicht, und `record_search` gibt es
nicht. Langertha ist deshalb keine harte Abhängigkeit (im `cpanfile` als empfohlen).

- `MCP::Data::Embedder` kapselt eine Langertha-Engine, die `Langertha::Role::Embedding`
  beherrscht: `embed($text)` gibt einen Vektor (Liste von Zahlen), `model` den Modellnamen.
  (Lokal geprüft: Langertha 0.505 hat `simple_embedding($text)` in
  `Langertha::Role::Embedding` und `Langertha::Embedder`.) Tests benutzen einen falschen
  Embedder mit festen Vektoren; ein Live-Test liegt in `xt/` und überspringt sich ohne
  Umgebungsvariable.
- Was eingebettet wird: Die Typdefinition nennt in `embed` die Felder. Der Text ist je Feld
  eine Zeile `feld: wert` in der Reihenfolge von `embed`. Ein Typ ohne `embed` hat keinen
  Index und ist nicht durchsuchbar (`record_search` meldet das als Fehler).
- Index: `data/<typ>/_index.yaml`, getrennt von den Datensätzen, damit die lesbar bleiben.

  ```yaml
  model: text-embedding-3-small
  dimensions: 1536
  records:
    "0001":
      hash: 9f2c…        # SHA-256 des eingebetteten Textes
      vector: [0.0123, -0.0456, …]
  ```

- Zuständig ist `MCP::Data::Search` (Schicht des Servers), nicht das Backend: Es bildet den
  Text, ruft den Embedder und benutzt die Vektor-Methoden des Backends.
- Pflege: Nach `record_create` und `record_update` wird eingebettet und der Index
  geschrieben; `record_delete` entfernt den Eintrag. Scheitert das Einbetten (Dienst nicht
  erreichbar), bleibt der Datensatz gespeichert, der Indexeintrag veraltet, und das
  Ergebnis trägt eine Warnung.
- Abgleich vor jeder Suche: Für jeden Datensatz des Typs wird der Hash des aktuellen Textes
  mit dem im Index verglichen. Fehlende und veraltete Einträge werden nachgezogen,
  verwaiste entfernt. So wirken von Hand geänderte Dateien, eine geänderte `embed`-Liste und
  frühere Fehlschläge ohne eigenes Werkzeug. Weicht `model` im Index vom konfigurierten
  Modell ab oder hat ein neuer Vektor eine andere Länge als `dimensions`, wird der ganze
  Index neu gebaut. Kennt die Engine keinen Modellnamen, steht im Index ein leerer Text,
  und nur die Länge entscheidet.
- Suche: Der Suchtext wird eingebettet, dann Kosinus-Ähnlichkeit gegen jeden Vektor des
  Typs, im YAML-Backend in reinem Perl. Ein optionaler `filter` schränkt vorher ein. Ergebnis: die `limit`
  ähnlichsten Datensätze (Standard 10, höchstens 100) mit `score`.

## Start

```
mcp-data --dir ./data
mcp-data --dir ./data --embedding-engine OpenAI --embedding-model text-embedding-3-small
mcp-data --dir ./data --embedding-engine Ollama --embedding-url http://localhost:11434 --embedding-model nomic-embed-text
```

`--dir` ist Pflicht; das Verzeichnis wird angelegt, wenn es fehlt. `--embedding-engine NAME`
lädt `Langertha::Engine::NAME`; das Modell wird der Engine als `embedding_model` übergeben
(als `model` hätte es in Langertha 0.505 keine Wirkung, weil die Engine dann ihr eigenes
Standard-Embedding-Modell nimmt). Zugangsschlüssel kommen aus der Umgebung, nie von der
Kommandozeile. stdout gehört dem Protokoll; alles andere geht nach stderr.

## Tests

- Je Modul Tests in `t/`; der Vertragstest für Backends wie oben.
- Werkzeuge werden ohne Prozess getestet, soweit `MCP` das hergibt, und einmal durchgehend:
  ein Test startet `bin/mcp-data`, spricht JSON-RPC über stdio (mit `_meta`, Befund §1.3)
  und geht Typ anlegen, Datensatz anlegen, abfragen, Fehlerfall durch.
- Eigene Tests für die Fehlschlag-Fälle oben: Pfadausbruch über Typname, Id, Feldname;
  Fehlertexte mit Feldname.
- Prüfung: `prove -lr t`, dazu `dzil test`.

## Dem Bau überlassen

- Genaue Form des lockeren `input_schema`, solange der Fehlertest oben besteht.
- Ausnahmeklassen und interne Aufteilung in Hilfsmodule.
- Ob Vektoren im Index einzeilig geschrieben werden (wenn `YAML::PP` das anbietet).
- Wie eine Langertha-Engine aus Name, Modell und URL gebaut wird (im installierten
  Langertha nachlesen).
- Mindest-Perl und Stil nach den Getty-Skills.

## Offene Punkte (kein Hindernis für den Bau)

- Welche Protokoll-Revision die tatsächlichen Clients senden (Befund Q1). `MCP` 0.15
  bedient den alten Handshake über stdio als Übergang mit.
- `mojo-mcp` hat nach 0.15 weitere Commits (Befund Q2); ungelesen.
