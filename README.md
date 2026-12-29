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
- **Suche:** nach Bildinhalt („Zelt“, „Rennwagen“), Bildtext, Text im Bild, Dateiname oder Person.
- **Bildtexte:** Vorschläge aus erkannten Inhalten, Namen und Ort. Du kannst sie ändern und mit den Fotos exportieren.
- **Automatisch korrigieren:** Belichtung und Weißabgleich, einzeln oder für alle behaltenen Fotos.
- **Szene angleichen:** überträgt den Look eines Fotos auf seine Szene und gleicht dabei Belichtung und Weißabgleich an.
- **Retusche:** Haut glätten (Poren und Leberflecke bleiben), Augen und Zähne aufhellen, Flecken verdecken. Die Stärke lässt sich pro Person einstellen.
- **Motiv und Hintergrund:** getrennt aufhellen, Hintergrund unscharf machen oder entsättigen.
- **Look:** Belichtung, Weißabgleich, Kontrast, Lichter, Tiefen, Tonkurve, einzelne Farben, Vignette, Körnung, Zuschnitt, `.cube`-LUTs, Farben von einem anderen Bild und der Look der Kamera.
- **Export:** JPEG, HEIF oder TIFF, auch als 1:1, 4:5 und 9:16. Der Aufnahmeort wird standardmäßig entfernt.
- **Handy:** im selben WLAN im Browser aussortieren, per Wischen und mit Zugangscode.
- **Kundengalerien:** Kunden wählen Fotos aus und schreiben Kommentare, per Link mit PIN oder in einem Ordner, der ohne Internet funktioniert.
- **Eigener Geschmack:** Die App lernt lokal aus deiner Auswahl und deinen fertigen Bearbeitungen. Das Gelernte wird nur benutzt, wenn es in Tests besser abschneidet als der Standard.
- **Projektdatei `.iq`:** JSON mit Projektdetails, Fotoliste, Auswahl und Bearbeitungen. Damit lässt sich ein Projekt woanders wiederherstellen. Verschobene Fotos findet die App wieder. Personen und Gesichtsdaten stehen nicht darin.
- **Updates:** Nach jeder geprüften Änderung auf `main` bietet die App die neue Version an und installiert sie auf Wunsch.
- **Widerrufen** für jede Aktion, auch für ganze Stapel.

![Bearbeiten: Foto mit Histogramm und Reglern](docs/bearbeiten.png)

![Galerien: Auswahl am Handy und für Kunden](docs/galerien.png)

## Grenzen

- Die Auto-Auswahl trifft den eigenen Favoriten noch nicht zuverlässig. Vorschläge bitte prüfen.
- Lachen oder Blinzeln kann als geschlossene Augen gelten.
- Dieselbe Person kann in mehreren Gruppen landen, zum Beispiel mit Sonnenbrille oder im Profil. Zusammenführen geht per Ziehen.
- Für Links an Kunden braucht der Mac eine öffentliche HTTPS-Adresse, zum Beispiel über Tailscale Funnel. Das ist noch nicht mit einem echten Tunnel getestet. Die Galerie als Ordner braucht das nicht.
- Bildtexte zählen auf macOS 26 nur Erkanntes auf. Ab macOS 27 beschreibt Apples lokales Sprachmodell das Foto; das ist noch ungeprüft.
- Der eigene Stil ist nur mit künstlichen Beispielen getestet, noch nicht mit echten Bearbeitungen.
- Retusche braucht ausreichend große, erkennbare Gesichter. Vorgeschlagene Flecken bitte prüfen, auch ein Haaransatz kann als Fleck gelten.
- Die Suche kennt rund 1.300 Begriffe. Fachbegriffe und ganze Sätze versteht sie nicht.
- RAWs öffnet Apples Decoder: RAW 9 ab macOS 27, sonst eine ältere Version. Kennt Apple die Kamera nicht, wird das Kamera-JPEG benutzt. Mit echten RAWs ist die App noch nicht getestet, nur mit künstlichen DNGs. RAW 9 ist auf einem echten Mac mit macOS 27 noch ungeprüft.

## Geplant

| Phase | Inhalt | Stand |
|---|---|---|
| 1 | Auswahl | nutzbar, Trefferquote noch zu verbessern |
| 2 | Look und Export | nutzbar |
| 3 | Auto-Korrektur, Szenen angleichen | nutzbar |
| 4 | Personen, Bildtexte, Suche | nutzbar |
| 5 | Webserver für Handy und Kundenauswahl | nutzbar |
| 6 | Eigenen Geschmack und Stil lernen | nutzbar, mit echten Bearbeitungen noch zu prüfen |
| 7 | Retusche | nutzbar |

Offen sind LibRaw für RAWs, die Apple nicht öffnet, und die Objektivkorrektur mit Lensfun. Für beides fehlen noch echte RAWs zum Testen.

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
if you turn on people. The built-in web server is off until you turn it on. Originals are never changed. The interface is in German.

**Status: early (0.1).** Culling (series, brackets, sharpness, faces, auto-cull with preview), color grading with `.cube`
LUTs, automatic exposure and white balance, scene matching, subject masks, face retouching, people, captions, search by
content, a web view for culling on a phone, client galleries (link with PIN or offline folder), learning your own taste and
style, portable project files (`.iq`) and export work. Auto-cull does not yet reliably pick your own favorite, and RAW development has only been tested
with synthetic DNG files. LibRaw as a fallback decoder and lens correction with Lensfun are still missing.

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
| `DevelopKit` | RAW, color, LUTs, crops, auto-correction, scene matching |
| `RetouchKit` | skin, eyes, teeth, spots |
| `StyleKit` | learns taste and style, tested before use |
| `CaptionKit` | captions from recognized facts |
| `WebServer` | phone view and client galleries (Hummingbird) |
| `ExportKit` | formats, metadata, watermark |
| `UpdateKit` | finds, checks and installs new builds |
| `PerformanceKit` | throttling by heat, memory and battery |
| `framiqctl` | command line: `demo`, `cull`, `evaluate`, `benchmark` |

## Lizenz / License

[MIT](LICENSE). Verwendete Projekte / third-party work: [THIRD_PARTY.md](THIRD_PARTY.md).
