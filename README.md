# FramIQ

**Fotos aussortieren, Look anpassen, exportieren. Lokal auf dem Mac, ohne Cloud und ohne Abo.**
[English below](#english)

![Galerie: alle Fotos mit Auswahl](docs/galerie.png)

> Früher Stand (0.1). Für echte Aufträge noch nicht gedacht. Originale werden nie verändert.

## Was schon geht

- **Import:** Ordner hinzufügen oder von der Karte kopieren, auf Wunsch mit Sicherungskopie. Jede Kopie wird per Prüfsumme bestätigt. RAW und JPEG zählen als ein Foto.
- **Gruppen:** Serien, ähnliche Bilder, Duplikate, Szenen, Belichtungsreihen, Panoramen und Momente wie „Zeremonie“, „Feier“ oder „Rennen“.
- **Bewertung:** Schärfe, Belichtung, Ästhetik, Gesichter und offene Augen. Jeder Vorschlag hat eine Begründung.
- **Auto-Auswahl:** die besten jeder Serie oder eine feste Anzahl, verteilt über alle Szenen und auf Wunsch mit einer Mindestzahl pro Person. Zehn Shooting-Arten, geschlossene Augen, Unschärfe und Duplikate einzeln abschaltbar. Erst Vorschau, dann anwenden. Eigene Entscheidungen bleiben, Belichtungsreihen und Panoramen werden nie abgelehnt.
- **Highlights und Warnungen:** zeigt die stärksten Fotos ohne Wiederholungen und markiert Fotos mit geschlossenen Augen, Unschärfe oder schlechter Belichtung, wenn es kein besseres gibt.
- **Nahansicht:** springt auf das wichtigste Gesicht oder, wenn keines da ist, auf das Motiv.
- **Galerie:** alle Fotos im Raster, nach Tag oder die besten zuerst, mit Mehrfachauswahl und Farbmarken. Ein Klick kann öffnen, behalten, ablehnen, Sterne oder eine Farbmarke setzen.
- **Personen:** gruppiert Gesichter, du vergibst die Namen. Zeigt, von wem noch kein Foto behalten wurde, und filtert nach mehreren Personen: alle zusammen oder mindestens eine. Pro Projekt einschaltbar und komplett löschbar.
- **Suche:** nach Bildinhalt („Zelt“, „Rennwagen“), Bildtext, Text im Bild, Dateiname oder Person.
- **Bildtexte:** Vorschläge aus erkannten Inhalten, Namen und Ort. Du kannst sie ändern und mit den Fotos exportieren.
- **Automatisch korrigieren:** Belichtung und Weißabgleich, einzeln oder für alle behaltenen Fotos.
- **Objektivkorrektur:** entfernt Verzeichnung, Farbsäume und dunkle Ecken bei RAWs, mit den Daten der Kamera oder den Messwerten von Lensfun.
- **Szene angleichen:** überträgt den Look eines Fotos auf seine Szene und gleicht dabei Belichtung und Weißabgleich an.
- **Gegenstände entfernen:** Etwas auf dem Foto ausmalen, schon verschwindet es. Die Stelle wird mit passenden Teilen desselben Fotos gefüllt. Für große Flächen und viele Kanten lässt sich einmalig das Modell LaMa laden (217 MB), das nur auf dem Mac rechnet.
- **Himmel:** Belichtung, Kontrast, Temperatur und Sättigung nur für den Himmel, mit einem kleinen Modell (2,5 MB) für die Maske.
- **Retusche:** Haut glätten (Poren und Leberflecke bleiben), Glanz, Rötungen, Augenringe und Falten mildern, Licht auf der Haut ausgleichen, Augen, Augenweiß und Zähne aufhellen, Hals an das Gesicht angleichen, Kinnlinie betonen, fliegende Haare, Brillenreflexe und Falten in der Kleidung mildern, Flecken und Fusseln verdecken. Zwei Vorgaben für alle Gesichter, die Stärke lässt sich pro Person einstellen.
- **Motiv und Hintergrund:** getrennt aufhellen, Hintergrund unscharf machen, entsättigen oder durch eine Farbe oder ein Bild ersetzen, mit weichem Schatten.
- **Look:** Belichtung, Weißabgleich (auch per Pipette), Kontrast, Lichter, Tiefen, Weiß, Schwarz, Tonkurve, Dynamik, einzelne Farben, eigene Farben für Tiefen, Mitten und Lichter, Vignette, Körnung, `.cube`-LUTs, Farben von einem anderen Bild und der Look der Kamera.
- **Details und Bildausschnitt:** Schärfen, Entrauschen, Zuschneiden, Drehen und Spiegeln. Warnflächen zeigen, wo Lichter und Tiefen keine Zeichnung haben.
- **Gemalte Masken:** eine Fläche ausmalen und nur dort oder überall sonst Helligkeit und Farbe ändern.
- **Auswählen und bearbeiten in einem Durchgang:** aussortieren, Licht und Farbe korrigieren, schiefe Horizonte gerade richten und auf Personen zuschneiden (Kopf und Schultern, Oberkörper, ganze Person). Vorher zeigt eine Vorschau alle Änderungen.
- **Vorgaben und virtuelle Kopien:** Einstellungen sichern und auswählen, was davon übertragen wird. Ein Foto kann in mehreren Fassungen im Projekt liegen, die Datei gibt es nur einmal.
- **Kamera verbinden:** Per USB kommen neue Fotos direkt ins Projekt, auslösen geht auch vom Mac. Auf der Karte wird nichts verändert.
- **Auf neue Fotos warten:** Sichert eine Kamera oder ein anderes Programm in einen Ordner des Projekts, erscheinen die Fotos von selbst.
- **Export:** JPEG, HEIF oder TIFF, auch als 1:1, 4:5 und 9:16. Der Aufnahmeort wird standardmäßig entfernt.
- **Handy:** im selben WLAN im Browser aussortieren, per Wischen und mit Zugangscode.
- **Kundengalerien:** Kunden wählen Fotos aus und schreiben Kommentare, per Link mit PIN oder in einem Ordner, der ohne Internet funktioniert. Der Link führt auf deinen eigenen Webserver oder auf diesen Mac. Mit Alben, Personenfilter (nur Namen, auf Wunsch), Titelbild, Logo, eigener Farbe, Wasserzeichen, Deutsch oder Englisch, Downloads mit eigener PIN und Höchstzahl, Gastzugang nur zum Ansehen und einer Übersicht über Besuche und Downloads.
- **Eigener Webserver:** FramIQ legt eine einzelne Datei `framiq.php` auf deinen Server (PHP 8.1 oder neuer, keine Datenbank) und veröffentlicht dort Galerien. Der Mac darf danach aus sein. Hoch gehen nur verkleinerte Fotos ohne Ort und Kameradaten, volle Größe nur bei erlaubtem Download. Auf Wunsch liegt auch die Projektdatei dort, verschlüsselt, zum Weiterarbeiten auf einem anderen Mac.
- **Eigener Geschmack:** Die App lernt lokal aus deiner Auswahl und deinen fertigen Bearbeitungen. Das Gelernte wird nur benutzt, wenn es in Tests besser abschneidet als der Standard.
- **Projektdatei `.iq`:** JSON mit Projektdetails, Fotoliste, Auswahl und Bearbeitungen. Damit lässt sich ein Projekt woanders wiederherstellen. Verschobene Fotos findet die App wieder. Personen und Gesichtsdaten stehen nicht darin.
- **Updates:** Nach jeder geprüften Änderung auf `main` bietet die App die neue Version an und installiert sie auf Wunsch.
- **Widerrufen** für jede Aktion, auch für ganze Stapel.

![Bearbeiten: Foto mit Histogramm und Reglern](docs/bearbeiten.png)

![Galerien: für Kunden auf dem eigenen Webserver](docs/galerien.png)

## Grenzen

- Die Auto-Auswahl trifft den eigenen Favoriten noch nicht zuverlässig. Vorschläge bitte prüfen.
- Lachen oder Blinzeln kann als geschlossene Augen gelten.
- Panoramen sind nur mit künstlichen Schwenks geprüft, Hochzeitsmomente nur mit künstlichen Beispielen. FramIQ hält Panoramen zusammen, setzt sie aber nicht zusammen.
- Dieselbe Person kann in mehreren Gruppen landen, zum Beispiel mit Sonnenbrille oder im Profil. Zusammenführen geht per Ziehen.
- Der Webserver ist mit FTPS und PHP 8.3 auf einem echten Server getestet. SFTP ist mit dem SFTP-Server von macOS getestet, noch nicht mit einem Webhoster.
- Für Links zu diesem Mac braucht er eine öffentliche HTTPS-Adresse, zum Beispiel über Tailscale Funnel, und er muss wach bleiben. Getestet ist das mit einem Tunnel von Cloudflare, Tailscale selbst noch nicht. Eine Galerie auf dem Webserver oder als Ordner braucht das nicht.
- Die Kameraverbindung ist nur mit einer nachgestellten Kamera getestet. Sie nutzt die Kameraunterstützung von macOS und kann keine Belichtung einstellen. Manche Kameras lassen sich nicht vom Mac auslösen.
- Nach einem Update fragt macOS einmal, ob FramIQ die Zugangsdaten des Webservers im Schlüsselbund lesen darf, weil die App kein Apple-Zertifikat hat.
- Bildtexte zählen auf macOS 26 nur Erkanntes auf. Ab macOS 27 beschreibt Apples lokales Sprachmodell das Foto; das ist noch ungeprüft.
- Der eigene Stil ist nur mit künstlichen Beispielen getestet, noch nicht mit echten Bearbeitungen.
- Gegenstände verschwinden ohne Modell am besten vor Himmel, Wiese, Asphalt oder Wänden. Mit Modell gelingt mehr, ganz spurlos ist es bei großen Flächen nicht immer.
- Brillenreflexe lassen sich nur mildern: Ein Schleier geht zurück, ein ganz überstrahltes Auge nicht. Getestet ist das mit künstlichen Reflexen. Dichte fliegende Haare und unruhiger Hintergrund bleiben, wie sie sind.
- Retusche braucht ausreichend große, erkennbare Gesichter. Vorgeschlagene Flecken bitte prüfen, auch ein Haaransatz kann als Fleck gelten.
- Die Suche kennt rund 1.300 Begriffe. Fachbegriffe und ganze Sätze versteht sie nicht.
- RAWs öffnet Apples Decoder: RAW 9 ab macOS 27, sonst eine ältere Version. Kennt Apple die Kamera nicht, übernimmt LibRaw; die Farben können dann leicht abweichen. Zuletzt bleibt das Kamera-JPEG.
- Mit echten RAWs getestet sind Canon EOS R8 (CR3), Sony A7 III (ARW) und ein DNG der Fujifilm X100VI, alle auf macOS 26. RAF-Dateien von Fujifilm und RAW 9 auf einem echten Mac mit macOS 27 sind noch ungeprüft.
- Die Objektivdatenbank ist von 2023. Fehlt ein Objektiv, korrigiert FramIQ nichts, statt zu raten.

## Geplant

| Phase | Inhalt | Stand |
|---|---|---|
| 1 | Auswahl | nutzbar, Trefferquote noch zu verbessern |
| 2 | Look, Objektivkorrektur und Export | nutzbar |
| 3 | Auto-Korrektur, Szenen angleichen | nutzbar |
| 4 | Personen, Bildtexte, Suche | nutzbar |
| 5 | Webserver für Handy und Kundenauswahl | nutzbar |
| 6 | Eigenen Geschmack und Stil lernen | nutzbar, mit echten Bearbeitungen noch zu prüfen |
| 7 | Retusche | nutzbar |
| 8 | Momente, Panoramen, Highlights, Nahansicht | nutzbar, Panoramen und Hochzeiten mit echten Fotos noch zu prüfen |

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
| 6–9 | Farbmarke Rot, Gelb, Grün oder Blau |
| Z | Lupe auf das wichtigste Gesicht oder Motiv |
| C | 1, 2, 4, 9 oder 16 Fotos vergleichen |
| Enter | Vorschläge der Serie bestätigen, weiter |
| ⌘Z | widerrufen |

---

## English

FramIQ is a native Mac app for culling, grading and exporting photos. Everything runs locally, without a cloud or a
subscription. The app only goes online to check GitHub for updates (can be turned off) and to download models once when you ask for them: faces
(people), the sky, and LaMa for removing objects. The built-in web server is off until you turn it on. Originals are never changed. The interface is in German.

**Status: early (0.1).** Culling (series, brackets, panoramas, moments, sharpness, faces, auto-cull with preview or to a fixed number, a minimum per person, color labels, highlights, warnings), color grading with `.cube`
LUTs, lens correction, automatic exposure and white balance, scene matching, horizon levelling and portrait crops, subject and painted masks, presets, virtual copies, sharpening and noise reduction, object removal, sky adjustments, tethered shooting over USB, face retouching, people, captions, search by
content, a web view for culling on a phone, client galleries (on your own web server with one PHP file, from the Mac, or as an offline folder), learning your own taste and
style, portable project files (`.iq`) and export work. Auto-cull does not yet reliably pick your own favorite. RAW files
are developed by Apple's decoder, or by LibRaw if macOS does not know the camera. Tested with real files from a Canon EOS R8,
a Sony A7 III and a Fujifilm X100VI (DNG).

**Install:** [FramIQ.zip](https://github.com/niklaskoskowski/FramIQ/releases/latest/download/FramIQ.zip) needs Apple silicon
and macOS 26 or later. The app is not notarized, so macOS asks you to allow it under Privacy & Security.
**Build:** open `FramIQ.xcodeproj` in Xcode 27 and run.

### Structure

| Module | Purpose |
|---|---|
| `App` | SwiftUI interface, Metal photo canvas |
| `Engine` | connects the modules below |
| `ProjectStore` | SQLite project, undo, lock, backups |
| `ImportKit` | files, camera data, previews, verified copies, watched folders |
| `CameraKit` | photos straight from a connected camera |
| `ModelKit` | downloads models on request: LaMa and the sky |
| `AnalysisKit` | Apple Vision, sharpness, exposure, contents, subject masks |
| `PeopleKit` | finds the same person again (SFace on Metal) |
| `CullingKit` | grouping, scoring, auto-cull (pure logic) |
| `DevelopKit` | RAW, color, LUTs, crops, auto-correction, scene matching |
| `LensKit` | lens correction (camera data, Lensfun) |
| `RAWFallback` | opens RAW files with LibRaw |
| `RetouchKit` | skin, eyes, teeth, wrinkles, hair, glare, clothes, spots, object removal (PatchMatch) |
| `StyleKit` | learns taste and style, tested before use |
| `CaptionKit` | captions from recognized facts |
| `WebServer` | phone view and client galleries (Hummingbird) |
| `SiteKit` | client galleries on a web server with `framiq.php` |
| `ExportKit` | formats, metadata, watermark |
| `UpdateKit` | finds, checks and installs new builds |
| `PerformanceKit` | throttling by heat, memory and battery |
| `Libraries` | LibRaw and Lensfun, replaceable (LGPL) |
| `framiqctl` | command line: `demo`, `cull`, `evaluate`, `benchmark` |

## Lizenz / License

[MIT](LICENSE). Verwendete Projekte / third-party work: [THIRD_PARTY.md](THIRD_PARTY.md).
