# Was ist neu

Alle Änderungen an Foto-Sichtung, die neueste Version oben. [English version](CHANGELOG.en.md)

## 1.6.6

### Behoben

- **Beschädigte Dateien:** Unsinnige Angaben in einem Foto oder Video (Sterne, Spieldauer, Codec, Aufnahmedaten) konnten die App zum
  Absturz bringen. Solche Werte lässt sie jetzt weg oder begrenzt sie.
- **Löschen:** Lässt sich eine Datei eines Fotos nicht verschieben, zum Beispiel weil sie im Finder geschützt ist, bleibt jetzt das
  ganze Foto an seinem Platz. Bisher konnten RAW und JPG dabei getrennt werden.

## 1.6.5

### Verbessert

- **Zwei Ordner vergleichen:** Hat ein Foto auf einer Seite zusätzlich das RAW, steht das jetzt dabei („RAW + JPG“, „links fehlt
  das RAW“). Solche Fotos zählen nicht mehr unter „Nur links“ oder „Nur rechts“, sondern als „mehr vorhanden“.

## 1.6.4

### Neu

- **Verwaiste Begleitdateien:** Wurde ein Foto im Finder oder in einem anderen Programm gelöscht oder verschoben, bleibt
  die XMP-Datei mit Sternen und Bearbeitungen oft liegen. Der neue Punkt links zeigt sie, getrennt nach Art, und löscht sie auf
  Wunsch in den Papierkorb. Gibt es ein Foto mit dem Namen in einem anderen Ordner, bleibt die Datei liegen.

### Behoben

- **Seitenleiste:** „Aufräumen“ und „Unterordner“ konnten nach dem Aufklappen leer bleiben.

## 1.6.3

### Neu

- **Zwei Ordner vergleichen, trotz Bearbeitungen aussortieren:** Hat ein Foto auf einer Seite eigene Bearbeitungen, die drüben
  fehlen oder älter sind, lässt „Alle aussortieren“ es liegen. Dafür gibt es jetzt einen eigenen Knopf. Er zeigt vorher, welche
  Dateien mit Bearbeitungen verloren gehen. Fotos mit mehr Sternen und Live-Fotos bleiben auch dann liegen.

## 1.6.2

### Neu

- **Arbeitsdateien löschen:** Viele Bearbeitungsprogramme legen neben dem RAW große TIFF- oder DNG-Dateien an. Links und auf
  „Platz schaffen“ siehst du jetzt alle, zu denen das RAW in derselben Session noch da ist, und kannst sie auf einmal löschen.
  Vorher prüft die App jedes RAW. Ist es aussortiert oder fehlt es, bleibt die Datei liegen.
- **Panoramen, HDR und Stapel** stehen dabei getrennt und bleiben beim Löschen auf einmal liegen, ebenso grün markierte Dateien
  und solche mit mehr Sternen als das RAW.

Heißt ein TIFF genauso wie das RAW und liegt direkt daneben, zählt beides als ein Foto und erscheint dort nicht.

## 1.6.1

### Verbessert

- **Von doppelten Fotos direkt in den Finder:** Klicke in „Nebeneinander“ oder im großen Vergleich auf den Ordner beim Foto, dann
  zeigt der Finder genau diese Datei. In „Nebeneinander“ geht es auch mit der rechten Maustaste auf die Karte.

## 1.6.0

### Neu

- **Serienaufnahmen nach Art:** Über den Kacheln wählst du jetzt, ob du nur Serien, Belichtungsstapel, Fokusstapel oder
  Panoramen sehen willst. Gibt es Zeitraffer oder lange Belichtungen, haben auch die eine eigene Auswahl.
- **Panoramen erkennen:** Die App merkt, wenn die Kamera von Foto zu Foto in eine Richtung schwenkt. Solche Serien sind wie Stapel
  gesperrt, bis du „Kein Panorama“ anklickst.
- **Fokusstapel erkennen:** Viele Kameras notieren im Foto, dass sie den Fokus verstellt haben. Das wertet die App jetzt aus.

Die Prüfung läuft im Hintergrund, das Ergebnis wird gemerkt. Alles erkennt sie nicht, schau also weiter selbst hin.

## 1.5.5

### Verbessert

- **Zwei Ordner vergleichen:** „Alle aussortieren“ speichert die Sterne jetzt in Paketen statt Foto für Foto und ist damit
  deutlich schneller. Auch die Prüfung davor und vor dem Löschen läuft schneller.

## 1.5.4

### Verbessert

- **Doppelte Fotos je Ordner:** Links steht jetzt zum Beispiel „230 doppelt“, wenn es 230 Fotos des Ordners mehrfach gibt, egal,
  wo die anderen Exemplare liegen. Unten in „Nebeneinander“ steht dieselbe Zahl. Bisher zählten links nur die Kopien, nicht die
  Originale.
- **Gleichnamige Ordner unterscheiden:** Unter den Fotos steht so viel vom Pfad, dass du siehst, welches Exemplar wo liegt, zum
  Beispiel „2025 / Urlaub / Capture“ und „Sicherung / Urlaub / Capture“.

## 1.5.3

### Verbessert

- **Vorschaubilder: Schnelles zuerst.** Große TIFs und Panoramen halten die anderen Bilder nicht mehr auf. Sie kommen zum Schluss
  und höchstens zwei zugleich. Das merkt man vor allem auf langsamen Platten.

## 1.5.2

### Verbessert

- **Nebeneinander: Jede Karte lässt sich auswählen.** War links ein Unterordner gewählt, konntest du bisher nur die Fotos aus
  diesem Ordner anklicken, nicht die gleichen Fotos daneben aus anderen Ordnern. Jetzt geht das bei allen Karten, die du siehst,
  auch Aussortieren und Löschen. ⌘A und „Alle Kopien aussortieren …“ gelten weiter nur für den gewählten Ordner.
- In „Nebeneinander“ sind die Bilder einer Gruppe jetzt immer gleich hoch.

## 1.5.1

### Neu

- **Einen Ordner aktualisieren.** Hast du im Finder oder in einem anderen Programm aufgeräumt, klicke links mit der rechten
  Maustaste auf den Ordner und wähle **Aktualisieren**. Die App liest nur diesen Ordner neu, die Zahlen stimmen sofort wieder,
  und danach sucht sie die doppelten Fotos noch einmal. Unten steht, wie viele Fotos nicht mehr da, neu oder geändert sind.

## 1.5.0

### Neu

- **Tastenkürzel als schwebendes Fenster.** Mit **⌘K** oder im Menü **Hilfe** zeigst du eine Liste aller Tasten an. Sie schwebt
  über den Fotos, du kannst dabei ganz normal weiterarbeiten.
- **Eigene Tasten.** Klicke in der Liste auf eine umrandete Taste und drücke die neue. Gehört sie schon zu etwas anderem, kannst
  du beide tauschen. Menüs, Hinweise und Hilfe zeigen danach überall deine Tasten. Fest bleiben zum Beispiel 1 bis 5 für die
  Sterne und ⌘Z.

### Verbessert

- **Doppelte Fotos beim zweiten Mal viel schneller.** Die App merkt sich, welche Dateien sie schon geprüft hat, und liest beim
  nächsten Öffnen nur neue und geänderte. Auch eine abgebrochene Suche geht fast dort weiter, wo sie war. Direkt vor dem
  Aussortieren mehrerer Kopien vergleicht die App weiter den ganzen Inhalt.
- Links unter dem Ordnernamen bleibt keine Lücke mehr, wenn gerade nichts geladen wird.

## 1.4.4

### Verbessert

- **Der Balken bleibt bei der Suche nach doppelten Fotos nicht mehr stehen.** Die Suche hat zwei Teile: mögliche Kopien finden
  und diese genau vergleichen. Der zweite Teil dauert oft länger, meldete bisher aber keinen Fortschritt. Jetzt siehst du
  auch dort, wie viele Fotos schon geprüft sind und wie lange es noch etwa dauert.

## 1.4.3

### Neu

- **Restzeit beim Ordnervergleich.** Gerade mit einem NAS dauert „Zwei Ordner vergleichen“ lange. Die App zeigt jetzt, bei
  welchem der zwei Schritte sie ist und wie lange er noch etwa braucht.
- **Schneller aufräumen bei „Gleiches Foto, andere Qualität“.** Hake mehrere Fotos an und behalte unten mit einem Klick bei
  allen nur das beste. Angehakt wird bewusst einzeln: Diese Bilder sehen nur gleich aus, deshalb lohnt sich ein kurzer
  Blick. Direkt vor dem Aussortieren prüft die App jedes Foto noch einmal, ⌘Z holt alles zurück.

### Verbessert

- **Die App hängt nicht mehr bei großen Ordnern auf dem NAS.** Bei tausenden Unterordnern reagierte sie nach dem Einlesen
  minutenlang nicht, weil sie für die Ordnerliste links immer wieder beim Netzlaufwerk nachfragte. Das fällt jetzt weg.
- **Schneller bei Foto-Katalogen auf dem NAS.** Vorschau-Speicher anderer Programme mit tausenden kleinen Ordnern erkennt die
  App jetzt auch, wenn die Katalogdatenbank nicht daneben liegt, und lässt sie aus.
- **Fortschritt an einem festen Platz.** Links unter dem Ordnernamen siehst du mit Balken, bei welchem Schritt die App ist:
  Ordner suchen, Ordner lesen, Sterne lesen (nur auf dem NAS), Kopien suchen. Dauert es länger, steht die Restzeit dabei.

## 1.4.2

### Sicherheit

- **Absturz durch präparierte Videos behoben.** Ein absichtlich manipuliertes Video in einem Ordner konnte die App beim
  Einlesen immer wieder abstürzen lassen. Fremder Code konnte dabei nicht laufen, und es ging nichts verloren. Normale
  Videos waren nicht betroffen. Jetzt werden solche Dateien einfach übersprungen, ein Test sichert das ab.
- Ebenso stürzt die App nicht mehr ab, wenn beim Lesen eines Videos die Verbindung zum Netzlaufwerk abreißt.
- **Download prüfen:** In der Anleitung steht jetzt, wie du mit der Prüfsumme kontrollierst, dass die heruntergeladene
  `Foto-Sichtung.zip` unverändert ist. Sicherheitslücken lassen sich vertraulich melden ([SECURITY.md](SECURITY.md)).

### Neu

- **Kaffee spendieren:** Wer sich bedanken möchte, findet im Menü **Hilfe** den Punkt „Kaffee spendieren …“. Die App bleibt
  kostenlos, die Spende ist ganz freiwillig.

## 1.4.1

### Neu

- **Ganze Serie aussortieren.** Bei den Serienaufnahmen musste bisher mindestens ein Foto bleiben. Mit dem neuen Knopf
  „Ganze Serie aussortieren“ geht auch die komplette Serie weg, immer nur die gerade geöffnete. Sind Fotos zum Behalten
  markiert, grün oder bearbeitet oder haben sie mehr Sterne als andere, fragt die App vorher nach. Gelöscht wird dabei
  nichts, ⌘Z holt die Serie zurück.

## 1.4.0

### Neu

- **Alle Kopien auf einmal aussortieren.** In der Ansicht „Nebeneinander“ gibt es dafür den Knopf „Alle Kopien
  aussortieren …“. Du wählst, was weg soll:
  - **Überall die Kopien:** Von jedem doppelten Foto bleibt das Original.
  - **Alles aus einem Ordner,** zum Beispiel aus einer alten Sicherung: Es geht nur weg, was es außerhalb dieses Ordners
    genau gleich gibt. Fotos, die nur dort liegen, bleiben.
- **Mehrere Fotos in „Nebeneinander“ markieren:** mit ⌘-Klick einzelne, mit ⇧-Klick alle bis dorthin, mit ⌘A alle Kopien.
- Bei beidem vergleicht die App vorher den ganzen Inhalt, und von jedem Foto bleibt eines. Gelöscht wird dabei nichts,
  ⌘Z nimmt alles in einem Schritt zurück.

## 1.3.0

### Neu

- **Beide aussortieren.** Brauchst du ein doppeltes Foto gar nicht mehr, sortierst du mit **⇧X** Original und Kopien
  zusammen aus. Vor dem Löschen warnt die App noch einmal, dass kein Exemplar bleibt.
- **Original leichter erkennen.** Unter doppelten Fotos steht, was für eines spricht, zum Beispiel mehr Sterne oder der
  ursprüngliche Dateiname. Mit **T** wird das gewählte Foto zum Original.
- **Speicher je Unterordner.** In der Seitenleiste steht neben der Anzahl, wie viel Platz ein Ordner belegt.
- **Session-Papierkörbe.** Manche Fotoprogramme verschieben Gelöschtes nur in den Ordner „Trash“ der Session. Die App zeigt
  diese Fotos jetzt gesammelt und löscht sie auf Wunsch. Fotos ab 2 Sternen und grün markierte bleiben liegen.

### Schneller

- Die Fotos sind schon zu sehen, während die App noch nach Kopien sucht.
- Beim Scrollen erscheinen die Vorschaubilder schneller, weil die App nicht mehr sichtbare zurückstellt.
- Das Wechseln zwischen den Themen in der Seitenleiste geht in großen Ordnern flotter.

## 1.2.0

### Neu

- **Ordner offline verfügbar machen.** Für Ordner auf einer externen Festplatte oder einem NAS speichert die App auf Wunsch
  eine Liste und Vorschaubilder auf dem Mac. Ohne das Laufwerk kann man die Fotos dann trotzdem ansehen, filtern und
  vergleichen, zum Beispiel unterwegs.
  - Die Bildgröße ist wählbar (groß, mittel oder klein) und lässt sich später ändern.
  - Der Speicherort ist wählbar, die Daten können auch auf eine andere Platte umziehen.
  - Das Speichern lässt sich anhalten, fortsetzen oder abbrechen. Eine Übersicht zeigt alle gespeicherten Ordner und
    wie viel Platz sie brauchen.
- **Markieren ohne Laufwerk.** Sterne, „Aussortieren“ und „Behalten“ gehen auch offline. Die App merkt sie sich und fragt
  beim nächsten Anschließen, ob sie übernommen werden sollen. Wurde ein Foto inzwischen auf dem Laufwerk anders bewertet,
  zeigt sie beide Stände; ohne deine Wahl gilt das Laufwerk. Gelöscht wird offline nie etwas.

### Schneller auf dem NAS

- Die Fotos sind gleich nach dem Auflisten zu sehen. Sterne, Farben und Videolängen liest die App im Hintergrund nach,
  zuerst die Fotos, die gerade zu sehen sind. Ein Foto, dessen Sterne noch fehlen, lässt sich so lange nicht bewerten
  oder löschen.
- Beim nächsten Öffnen liest die App nur neue oder geänderte Fotos. Vor dem Löschen liest sie die Sterne weiterhin
  frisch vom Laufwerk.
- Die Suche nach doppelten Fotos läuft im Hintergrund und prüft mehrere Fotos zugleich.
- Offline verfügbar machen ist deutlich schneller: erst alle Vorschaubilder, dann die Angaben zu Videos, und jedes Foto
  wird nur einmal geöffnet. Die App zeigt, wie lange es noch etwa dauert.
- Gemessen an einem Ordner mit 5.070 Handyfotos auf einem NAS über WLAN: Fotos nach 13 Sekunden statt nach knapp sechs
  Minuten zu sehen, Sterne nach zwei statt nach sechs Minuten. Vorschaubilder entstehen etwa viermal so schnell.

### Geändert

- Ist links ein Unterordner gewählt, gelten die Zahlen in der Seitenleiste nur für diesen Ordner, wie die Ansicht.

## 1.1.0

### Neu

- Die App gibt es jetzt auch auf Englisch. Sie richtet sich nach der Sprache des Mac, umstellen lässt sie sich unter
  **Foto-Sichtung → Sprache**.
- README auf Englisch.

### Geändert

- Klarere Hinweise zu exiftool in README und Fehlermeldung.

## 1.0.2

### Behoben

- Vorschau- und Cache-Ordner anderer Fotoprogramme wurden als Fotos eingelesen. In großen Archiven waren das
  Hunderttausende Schein-Fotos, die App wurde dadurch sehr langsam.

### Geändert

- Grün markierte Fotos erkennt die App über die Farbmarkierung in der XMP-Datei.
- Bearbeitete DNG-Dateien gelten im Zweifel als Original und werden nicht mehr gesammelt aussortiert.
- Tests, die exiftool brauchen, werden ohne exiftool übersprungen.

## 1.0.1

### Neu

- Einzelne Unterordner lassen sich abwählen. Die App lässt sie dann überall aus: bei den Zahlen, doppelten Fotos,
  Serien, beim Aussortieren und Löschen.
- Neues Logo.

## 1.0.0

- Erste Version für die Fotogruppe.
