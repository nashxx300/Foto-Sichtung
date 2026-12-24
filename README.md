<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="bilder/logo-dunkel.png">
    <img src="bilder/logo-hell.png" alt="Foto-Sichtung" width="460">
  </picture>
</h1>

<p align="center"><a href="README.en.md">English</a> · <b>Deutsch</b></p>

<p align="center"><a href="https://github.com/nashxx300/Foto-Sichtung/actions/workflows/tests.yml"><img src="https://github.com/nashxx300/Foto-Sichtung/actions/workflows/tests.yml/badge.svg?branch=main" alt="Tests"></a></p>

Eine kleine Mac-App zum Durchsehen und Aufräumen großer Fotosammlungen: doppelte Fotos, Serienaufnahmen, große Videos und
Bildschirmfotos finden, bewerten und aussortieren. Die App arbeitet direkt mit deinen Ordnern, es gibt keinen Import und
keine eigene Bibliothek.

**Voraussetzung:** macOS 14 (Sonoma) oder neuer, Intel oder Apple-Chip.

Die App gibt es auf Deutsch und Englisch. Sie richtet sich nach der Sprache deines Mac, umstellen kannst du sie auch unter
**Foto-Sichtung → Sprache**.

![Startseite „Platz schaffen“ mit Kacheln für große Videos, doppelte Fotos, Serienaufnahmen und Bildschirmfotos](bilder/platz-schaffen.png)

## So sieht es aus

**Doppelte Fotos:** Original und Kopie stehen nebeneinander, du entscheidest, was bleibt.

![Original und Kopie eines Fotos nebeneinander](bilder/doppelte-fotos.png)

**Serienaufnahmen:** Fotos, die kurz hintereinander entstanden sind, groß ansehen und die besten markieren.

![Eine Serie von sieben Fotos eines fliegenden Reihers](bilder/serienaufnahmen.png)

**Alle Fotos:** durchblättern, Sterne vergeben, behalten oder aussortieren.

![Fotos im Raster mit Sternen und Aktionsleiste](bilder/alle-fotos.png)

## Installieren

1. Unter [Releases](https://github.com/nashxx300/Foto-Sichtung/releases/latest) die `Foto-Sichtung.zip` laden und mit Doppelklick entpacken.
2. `Foto-Sichtung.app` in den Ordner „Programme“ ziehen. Sonst musst du nichts installieren: exiftool, mit dem die App
   Bewertungen in vorhandene XMP-Dateien schreibt, ist in der App aus den Releases schon eingebaut.
3. Die App öffnen. Beim ersten Mal meldet macOS, dass die App nicht überprüft werden konnte, denn sie ist nicht bei Apple
   angemeldet. So gibst du sie frei:
   - Die Meldung schließen (**nicht** in den Papierkorb legen).
   - **Systemeinstellungen → Datenschutz & Sicherheit** öffnen und ganz nach unten gehen.
   - Bei „Foto-Sichtung“ auf **Dennoch öffnen** klicken und bestätigen.

   Unter macOS 14 genügt im Finder ein Rechtsklick auf die App → **Öffnen**.

Danach startet sie wie jede andere App. Ob der Download unverändert ist, kannst du freiwillig prüfen
(siehe [Sicherheit und Datenschutz](#sicherheit-und-datenschutz)). Wer ihr nicht vertrauen möchte, kann den Quelltext lesen und sie selbst bauen (siehe unten).

**Neue Version:** Die App aktualisiert sich nicht selbst. Lade die neue `Foto-Sichtung.zip`, beende die App und ersetze sie im Ordner
„Programme“. Deine Bewertungen und Einstellungen bleiben, die Freigabe aus Schritt 3 kann noch einmal nötig sein.

## Bitte zuerst lesen

- **Mach vorher eine Sicherung** und probiere die App zuerst an einem kopierten Ordner aus. Die Nutzung ist auf eigene Gefahr,
  es gibt keine Garantie.
- **Aussortieren löscht nichts.** Es vergibt nur 1 Stern. Gelöscht wird erst mit „Aussortierte löschen …“ und nur nach Rückfrage.
- **Gelöschtes liegt im Papierkorb** und lässt sich zurückholen. Auf Netzlaufwerken gibt es keinen, dort landet es im Ordner
  `_Papierkorb_Foto-Sichtung` auf demselben Laufwerk.
- **iCloud Drive, OneDrive und Dropbox:** Dort verschwinden gelöschte Fotos auf allen deinen Geräten. Die App warnt davor.
- **Die Mediathek der Fotos-App** fasst die App nicht an. Fotos daraus musst du vorher exportieren.

## Loslegen

1. Links unter „Orte“ einen Ordner wählen oder mit **⌘O** einen anderen öffnen.
2. „Platz schaffen“ zeigt, was am meisten Speicher belegt. Ein Klick auf eine Kachel öffnet die passenden Fotos.
3. Mit den Pfeiltasten blättern, mit der **Leertaste** groß ansehen.

| Taste | Wirkung |
|---|---|
| **V** | Behalten |
| **X** oder **⌫** | Aussortieren (1 Stern) |
| **1–5**, **0** | Sterne vergeben, Bewertung entfernen |
| **C** | Kopie und Original vergleichen |
| **T** | Bei doppelten Fotos: zum Original machen |
| **⇧X** | Bei doppelten Fotos: Original und Kopien aussortieren |
| **⌘I** | Aufnahmedaten zeigen |
| **⌘Z** / **⇧⌘Z** | Rückgängig / Wiederholen |
| **⌘K** | Alle Tasten als schwebendes Fenster zeigen. Dort kannst du sie auch ändern |

Alles Weitere steht in der App unter **Hilfe → Foto-Sichtung Hilfe**. Was sich von Version zu Version geändert hat, steht in
[Was ist neu](CHANGELOG.md).

## Was die App kann

- **Doppelte Fotos** finden, auch mit anderem Namen. Als Kopie gilt nur, was im Inhalt übereinstimmt.
- **Alle Kopien auf einmal aussortieren,** überall oder nur aus einem Ordner, zum Beispiel einer alten Sicherung. Von jedem
  Foto bleibt eines.
- **Serienaufnahmen** als Stapel durchsehen und aussuchen, was bleibt.
- **Gleiches Foto in anderer Qualität** erkennen, zum Beispiel ein per Messenger verschicktes Bild.
- **Unterordner abwählen:** Ordner ohne Häkchen lässt die App überall aus.
- **Session-Papierkörbe leeren:** Fotos in den „Trash“-Ordnern von Fotoprogrammen sichten und löschen.
- **Arbeitsdateien löschen:** große TIFF- und DNG-Dateien vom Bearbeiten, solange das RAW dazu noch da ist.
- **Verwaiste Begleitdateien löschen:** XMP-Dateien, deren Foto nicht mehr da ist.
- **Zwei Ordner vergleichen** und überflüssige Kopien ganzer Ordner löschen.
- **Fotos weitergeben:** in andere Programme ziehen oder teilen.
- **Offline arbeiten:** Ordner auf einer externen Platte oder einem NAS offline verfügbar machen. Ohne das Laufwerk
  kannst du die Fotos dann ansehen und markieren, übernommen wird beim nächsten Anschließen.


Unterstützt werden JPG, HEIC, PNG, TIFF, PSD, die gängigen RAW-Formate (NEF, CR3, ARW, RAF, ORF, DNG …) und Videos.

## Wo die Sterne stehen

Bewertungen speichert die App in einer kleinen XMP-Datei neben dem Foto (`Bild.NEF` → `Bild.xmp`). Das Foto selbst ändert sie nie.


## Sicherheit und Datenschutz

Eine App, die Fotos löschen kann, muss besonders sorgfältig sein. Darauf achte ich:

- **Alles bleibt auf deinem Mac.** Die App lädt nichts hoch, sammelt keine Daten und baut selbst keine Verbindung ins Internet
  auf. Nur wenn du bei einem Foto auf den Kartenlink klickst, öffnet sich Apple Karten mit dem Aufnahmeort, und wenn du teilst,
  geht das Foto an den gewählten Empfänger.
- **Nichts wird endgültig gelöscht.** Gelöschtes kommt immer in den Papierkorb (siehe [Bitte zuerst lesen](#bitte-zuerst-lesen)).
  Das Foto selbst ändert die App nie, Bewertungen stehen in einer eigenen XMP-Datei daneben.
- **Fremde Dateien sind keine Gefahr.** Fotos, Videos und Dateinamen aus fremden Ordnern können keine Programme starten und keine
  Befehle einschleusen. Verknüpfungen (Symlinks) führen nie dazu, dass an anderen Orten etwas gelöscht wird. Der Quelltext wird gezielt auf solche
  Lücken durchgesehen, Funde werden behoben und mit Tests abgesichert.
- **Offen und nachprüfbar.** Der ganze Quelltext steht hier. Wer der fertigen App nicht vertraut, kann sie selbst bauen
  (siehe [Selbst bauen](#selbst-bauen)).

**Download prüfen (freiwillig):** So siehst du, ob deine `Foto-Sichtung.zip` genau die Datei von hier ist und unterwegs nicht
beschädigt oder ausgetauscht wurde.

1. Im Terminal eingeben: `shasum -a 256 ~/Downloads/Foto-Sichtung.zip`
2. Die angezeigte lange Zeichenfolge mit der vergleichen, die unter [Releases](https://github.com/nashxx300/Foto-Sichtung/releases/latest)
   neben der Datei steht (`sha256:…`). Stimmen beide überein, ist alles in Ordnung.

**Sicherheitslücke gefunden?** Bitte nicht öffentlich als Issue melden, sondern vertraulich, wie in [SECURITY.md](SECURITY.md)
beschrieben.

## Selbst bauen

Nötig sind die Xcode-Befehlszeilenwerkzeuge (`xcode-select --install`).

```bash
swift test                     # Tests, arbeiten nur mit Dummy-Dateien
./build_app.sh                 # Foto-Sichtung.app für diesen Mac
./build_app.sh --weitergeben   # für andere Macs, mit exiftool, als Weitergeben/Foto-Sichtung.zip
./sprachen_pruefen.sh          # prüft, ob jeder Text übersetzt ist
```

> **Wichtig: exiftool.** `./build_app.sh` ohne Zusatz baut die App **ohne** exiftool. Dann muss exiftool auf dem Mac
> installiert sein, sonst kann die App Bewertungen in vorhandenen XMP-Dateien nicht ändern, und einige Tests werden
> übersprungen. Installieren mit `brew install exiftool` oder mit dem macOS-Paket von [exiftool.org](https://exiftool.org).
> Die App sucht es unter `/usr/local/bin` und `/opt/homebrew/bin`.
>
> `./build_app.sh --weitergeben` lädt exiftool selbst (mit Prüfsumme) und baut es ein, wie in der App aus den Releases.

**Tests:** `FotoSichtungCoreTests` prüft die Dateilogik, `FotoSichtungTests` die App selbst mit ihren Ansichten. Beide arbeiten nur mit
erzeugten Dummy-Fotos in Temp-Ordnern und rühren weder deine Fotos noch die Einstellungen der App an. Auf GitHub laufen sie bei
jeder Änderung automatisch.

**Übersetzungen:** Der deutsche Text im Code ist zugleich der Schlüssel. Die englischen Texte stehen in
`Sprachen/en.lproj/Localizable.strings`.

## Unterstützen

Foto-Sichtung ist kostenlos und bleibt es. Wer sich bedanken möchte, kann mir gerne einen
[Kaffee spendieren](https://ko-fi.com/nashxx300) ☕. Genauso freue ich mich über Wünsche und Fehlermeldungen.

## Lizenz

Foto-Sichtung steht unter der [MIT-Lizenz](LICENSE).

Die fertige App enthält [ExifTool](https://exiftool.org) von Phil Harvey, unverändert und unter denselben Bedingungen wie Perl
(Artistic License oder GPL). Es liegt in der App unter `Contents/Resources/exiftool`.

Die Beispielfotos in den Bildschirmfotos stammen von der [NASA](https://images.nasa.gov) (Tiere und Natur rund um das Kennedy Space Center).
Ordner, Dateinamen und Bewertungen sind erfunden. Die NASA hat mit diesem Projekt nichts zu tun und empfiehlt es nicht.
