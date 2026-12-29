# FramIQ

**Fotos aussortieren, Look anpassen, exportieren. Lokal auf dem Mac, ohne Cloud und ohne Abo.**
[English below](#english)

![Galerie: alle Fotos mit Auswahl](docs/galerie.png)

> Früher Stand (0.1). Für echte Aufträge noch nicht gedacht. Originale werden nie verändert.

## Was schon geht

- **Import:** Ordner hinzufügen oder von der Karte kopieren, auf Wunsch mit Sicherungskopie. Jede Kopie wird per Prüfsumme bestätigt. RAW und JPEG zählen als ein Foto.
- **Gruppen:** Serien, ähnliche Bilder, Duplikate, Szenen und Belichtungsreihen.
- **Bewertung:** Schärfe, Belichtung, Ästhetik, Gesichter und offene Augen. Jeder Vorschlag hat eine Begründung.
- **Auto-Auswahl:** erst Vorschau, dann anwenden. Eigene Entscheidungen bleiben, Belichtungsreihen werden nie abgelehnt.
- **Galerie:** alle Fotos im Raster, nach Tag oder die besten zuerst, mit Mehrfachauswahl.
- **Personen:** gruppiert Gesichter, du vergibst die Namen. Zeigt, von wem noch kein Foto behalten wurde. Pro Projekt einschaltbar und komplett löschbar.
- **Suche:** nach Bildinhalt („Zelt“, „Rennwagen“), Text im Bild, Dateiname oder Person.
- **Automatisch korrigieren:** Belichtung und Weißabgleich, einzeln oder für alle behaltenen Fotos.
- **Motiv und Hintergrund:** getrennt aufhellen, Hintergrund unscharf machen oder entsättigen.
- **Look:** Belichtung, Weißabgleich, Kontrast, Lichter, Tiefen, Tonkurve, einzelne Farben, Vignette, Körnung, Zuschnitt, `.cube`-LUTs und der Look der Kamera.
- **Export:** JPEG, HEIF oder TIFF, auch als 1:1, 4:5 und 9:16. Der Aufnahmeort wird standardmäßig entfernt.
- **Projektdatei `.iq`:** JSON mit Projektdetails, Fotoliste, Auswahl und Bearbeitungen. Damit lässt sich ein Projekt woanders wiederherstellen. Verschobene Fotos findet die App wieder. Personen und Gesichtsdaten stehen nicht darin.
- **Updates:** Nach jeder geprüften Änderung auf `main` bietet die App die neue Version an und installiert sie auf Wunsch.
- **Widerrufen** für jede Aktion, auch für ganze Stapel.

![Bearbeiten: ein RAW mit Histogramm und Reglern](docs/bearbeiten.png)

## Grenzen

- Die Auto-Auswahl trifft den eigenen Favoriten noch nicht zuverlässig. Vorschläge bitte prüfen.
- Lachen oder Blinzeln kann als geschlossene Augen gelten.
- Dieselbe Person kann in mehreren Gruppen landen, zum Beispiel mit Sonnenbrille oder im Profil. Zusammenführen geht per Ziehen.
- Die Suche kennt rund 1.300 Begriffe. Fachbegriffe und ganze Sätze versteht sie nicht.
- RAWs öffnet Apples Decoder: RAW 9 ab macOS 27, sonst eine ältere Version. Kennt Apple die Kamera nicht, wird das Kamera-JPEG benutzt. Mit echten RAWs ist die App noch nicht getestet, nur mit künstlichen DNGs. RAW 9 ist auf einem echten Mac mit macOS 27 noch ungeprüft.

## Geplant

| Phase | Inhalt | Stand |
|---|---|---|
| 1 | Auswahl | nutzbar, Trefferquote noch zu verbessern |
| 2 | Look und Export | nutzbar; es fehlen LibRaw und Objektivkorrektur |
| 3 | Auto-Korrektur, Szenen angleichen | Auto-Korrektur und Motivmaske nutzbar, Szenen angleichen offen |
| 4 | Personen, Bildtexte, Suche | Personen und Suche nutzbar, Bildtexte offen |
| 5 | Webserver für Handy und Kundenauswahl | offen |
| 6 | Eigenen Geschmack und Stil lernen | offen |
| 7 | Retusche | offen |

## Installieren

Du brauchst einen Mac mit Apple-Chip und macOS 26 oder neuer.

1. [FramIQ.zip](https://github.com/niklaskoskowski/FramIQ/releases/latest/download/FramIQ.zip) laden, entpacken und die App in den Ordner „Programme“ bewegen.
2. Beim ersten Start blockiert macOS die App, weil sie nicht von Apple geprüft (notarisiert) ist. Du kannst sie unter Systemeinstellungen, „Datenschutz & Sicherheit“ erlauben oder sie selbst bauen.

Zum Selberbauen brauchst du Xcode 27:

```bash
git clone https://github.com/niklaskoskowski/FramIQ.git
```

Dann `FramIQ.xcodeproj` in Xcode öffnen und starten.

## Tasten

| Taste | Aktion |
|---|---|
| ← → | voriges oder nächstes Foto |
| ↑ ↓ | behalten oder ablehnen |
| 1–5 | Sterne |
| Z | Lupe auf das wichtigste Gesicht |
| C | 1, 2 oder 4 Fotos vergleichen |
| Enter | Vorschläge der Serie bestätigen, weiter |
| ⌘Z | widerrufen |

---

## English

FramIQ is a native Mac app for culling, grading and exporting photos. Everything runs locally, without a cloud or a
subscription. The app only goes online to check GitHub for updates (can be turned off) and to download the face model once,
if you turn on people. Originals are never changed. The interface is in German.

**Status: early (0.1).** Culling (series, brackets, sharpness, faces, auto-cull with preview), color grading with `.cube`
LUTs, automatic exposure and white balance, subject masks, people, search by content, portable project files (`.iq`) and
export work. Auto-cull does not yet reliably pick your own favorite, and RAW development has only been tested
with synthetic DNG files. Captions, scene matching, the web gallery, style learning and retouching are planned.

**Install:** [FramIQ.zip](https://github.com/niklaskoskowski/FramIQ/releases/latest/download/FramIQ.zip) needs Apple silicon
and macOS 26 or later. The app is not notarized, so macOS asks you to allow it under Privacy & Security.
**Build:** open `FramIQ.xcodeproj` in Xcode 27 and run.

### Structure

| Module | Purpose |
|---|---|
| `App` | SwiftUI interface, Metal photo canvas |
| `Engine` | connects the modules below |
| `ProjectStore` | SQLite project, undo, lock, backups |
| `ImportKit` | files, camera data, previews, verified copies |
| `AnalysisKit` | Apple Vision, sharpness, exposure, contents, subject masks |
| `PeopleKit` | finds the same person again (SFace on Metal) |
| `CullingKit` | grouping, scoring, auto-cull (pure logic) |
| `DevelopKit` | RAW, color, LUTs, crops |
| `ExportKit` | formats, metadata, watermark |
| `UpdateKit` | finds, checks and installs new builds |
| `PerformanceKit` | throttling by heat, memory and battery |
| `framiqctl` | command line: `demo`, `cull`, `evaluate`, `benchmark` |

## Lizenz / License

[MIT](LICENSE). Verwendete Projekte / third-party work: [THIRD_PARTY.md](THIRD_PARTY.md).
