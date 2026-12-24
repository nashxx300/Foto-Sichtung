import SwiftUI
import FotoSichtungCore

/// Hilfe-Fenster für alle, die die App zum ersten Mal benutzen (Menü Hilfe, ⌘?)
enum HelpTopic: String, CaseIterable, Identifiable {
    case start, rate, filter, view, cleanup, compare, green, proposals, keys, faq

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .start: "Erste Schritte"
        case .rate: "Bewerten"
        case .filter: "Filtern & Suchen"
        case .view: "Großansicht & Info"
        case .cleanup: "Aufräumen & Löschen"
        case .compare: "Duplikate vergleichen"
        case .green: "Grüne Auswahl"
        case .proposals: "KI-Vorschläge"
        case .keys: "Tastenkürzel"
        case .faq: "Häufige Fragen"
        }
    }

    var icon: String {
        switch self {
        case .start: return "sparkles"
        case .rate: return "star.fill"
        case .filter: return "line.3.horizontal.decrease.circle"
        case .view: return "photo"
        case .cleanup: return "trash"
        case .compare: return "square.split.2x1"
        case .green: return "flag.fill"
        case .proposals: return "wand.and.stars"
        case .keys: return "keyboard"
        case .faq: return "questionmark.circle"
        }
    }

    var tint: Color {
        switch self {
        case .rate: return .yellow
        case .cleanup: return Theme.reject
        case .proposals: return Theme.proposal
        case .compare: return Theme.original
        case .green: return Theme.green
        default: return .accentColor
        }
    }
}

struct HelpView: View {
    static let windowID = "hilfe"
    @State private var topic: HelpTopic? = .start

    var body: some View {
        NavigationSplitView {
            List(HelpTopic.allCases.filter { $0 != .proposals || Library.hasQwen }, selection: $topic) { t in
                Label { Text(t.title) } icon: { Image(systemName: t.icon).foregroundStyle(t.tint) }
                    .tag(t)
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.s4) {
                    if let topic {
                        HStack(spacing: Theme.s3) {
                            Image(systemName: topic.icon)
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(topic.tint)
                                .frame(width: 44, height: 44)
                                .background(RoundedRectangle(cornerRadius: Theme.radiusM).fill(topic.tint.opacity(0.15)))
                            Text(topic.title).font(.largeTitle.bold())
                        }
                        content(for: topic)
                    }
                }
                .padding(Theme.s5)
                .frame(maxWidth: 720, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 760, minHeight: 520)
    }

    @ViewBuilder
    private func content(for topic: HelpTopic) -> some View {
        switch topic {
        case .start:
            HelpText("Mit Foto-Sichtung gehst du schnell durch viele Fotos, vergibst Sterne und räumst danach die schlechten weg. Nichts wird sofort gelöscht – alles landet erst im Papierkorb.")
            HelpSteps([
                ("folder", "Ordner wählen", "Links unter „Orte“ zum Beispiel „Bilder“ anklicken, oder oben beim Ordnernamen auf „Wechseln …“ (\(Shortcuts.label(.openFolder))). Ein Klick auf einen Unterordner zeigt nur dessen Fotos, der kleine Pfeil davor klappt ihn auf. Ordner ohne Häkchen bleiben außen vor."),
                ("house", "Platz schaffen", "Du siehst, was am meisten Platz belegt: große Videos, doppelte Fotos, Serienaufnahmen, gleiche Fotos in anderer Qualität und Bildschirmfotos. Klicke auf eine Kachel oder links auf ein Thema, das Größte steht zuerst. Zurück geht es links mit „Platz schaffen“ (\(Shortcuts.label(.overview)))."),
                ("arrow.left.and.right", "Durchblättern", "Ein Foto anklicken und mit den Pfeiltasten weitergehen. Doppelklick oder \(Shortcuts.label(.loupe)) zeigt das Foto groß."),
                ("trash.slash", "Aussortieren", "Kann ein Foto weg, klicke unten rechts auf „Aussortieren“ (oder Taste \(Shortcuts.label(.reject)) oder ⌫). Soll es bleiben, klicke auf „Behalten“. Vertan? ⌘Z macht es rückgängig. Wer mag, vergibt mit 2 bis 5 Sterne."),
                ("trash", "Löschen", "Unten rechts auf „Aussortierte löschen …“ klicken. Du siehst vorher alle Bilder, die weg kommen."),
                ("externaldrive", "Papierkorb leeren", "Erst wenn du den Papierkorb im Dock leerst, wird auf dem Mac wirklich Platz frei."),
            ])
            HelpNote("Die App ändert deine Fotos nie. Die Sterne werden in einer kleinen Begleitdatei (.xmp) neben dem Foto gespeichert – so sehen auch andere Fotoprogramme die Bewertung.", icon: "lock.shield", tint: .green)
        case .rate:
            HelpText("Die Knöpfe „Behalten“ und „Aussortieren“ stehen immer unten rechts und in der Großansicht. Sind mehrere Fotos ausgewählt, gelten sie für alle. Noch schneller geht es mit der Tastatur. Nach jeder Bewertung springt die App automatisch zum nächsten Foto (abschaltbar im Menü „Aufräumen“).")
            HelpKeys([
                ("1 … 5", "Sterne vergeben"),
                ("\(Shortcuts.label(.reject))  oder  ⌫", "Aussortieren (= 1 Stern, kommt später weg)"),
                ("\(Shortcuts.label(.keep))", "Behalten (hebt „aussortiert“ wieder auf)"),
                ("0", "Bewertung entfernen"),
                ("⌘Z", "Letzten Schritt rückgängig machen"),
                ("⇧⌘Z", "Rückgängig Gemachtes wiederholen"),
                ("⌘A", "Alle auswählen – dann gilt die Taste für alle ausgewählten Fotos"),
                ("⇧ + Pfeil", "Mehrere Fotos nacheinander auswählen"),
            ])
            HelpText("Alles davon steht auch im Menü „Foto“. Du kannst auch direkt auf die Sterne unter einem Foto klicken. Fotos mit 1 Stern werden im Raster abgedunkelt und rot markiert.")
            HelpNote("Faustregel: 1★ = weg, 2★ = geht so, 3★ = gut, 4★ = sehr gut, 5★ = Lieblingsfoto.", icon: "lightbulb", tint: .yellow)
        case .filter:
            HelpText("Links in der Seitenleiste stehen die Themen zum Aufräumen: Doppelte Fotos, Videos, Bildschirmfotos, Grün markiert, Aussortiert und mehr. Ein Klick zeigt nur diese Fotos, „Alle Fotos und Videos“ wieder alles. Darunter kannst du einen Unterordner wählen. Rechts daneben stehen die Anzahl und der Speicher seiner Fotos und Videos. Dann gelten die Zahlen nur für ihn, bis du auf „Alle Ordner zeigen“ klickst. Ein Klick auf eine Überschrift klappt den Abschnitt zu oder wieder auf.")
            HelpText("**Ordner abwählen:** Nimm links das Häkchen vor einem Unterordner weg, dann lässt die App ihn überall aus: bei den Zahlen, doppelten Fotos, Serien, beim Aussortieren und Löschen. An den Dateien ändert sich nichts. Das Häkchen bei „Alle Ordner“ wählt alle auf einmal ab oder wieder an, und ein Rechtsklick auf einen Ordner bietet „Nur diesen Ordner mitnehmen“. Die App merkt sich die Auswahl für diesen Ordner.")
            HelpText("**Im Finder aufgeräumt?** Die App merkt nicht von selbst, wenn du Fotos im Finder oder in einem anderen Programm löschst oder verschiebst. Klicke links mit der rechten Maustaste auf den Ordner und wähle „Aktualisieren“. Dann liest sie nur diesen Ordner neu und sucht danach die doppelten Fotos noch einmal. Den ganzen geöffneten Ordner liest du mit \(Shortcuts.label(.rescan)) neu ein.")
            HelpText("**Session-Papierkörbe:** Manche Fotoprogramme verschieben Gelöschtes nur in den Ordner „Trash“ der Session. Dort belegt es weiter Platz. Der Punkt links zeigt alle diese Ordner, die größten zuerst. Gib Fotos, die du behalten willst, 2 oder mehr Sterne, und lösche den Rest unten rechts auf einmal.")
            HelpText("**Arbeitsdateien:** Viele Bearbeitungsprogramme legen neben dem RAW große TIFF- oder DNG-Dateien an. Der Punkt links zeigt alle, zu denen das RAW in derselben Session noch da ist. Der Knopf unten rechts löscht sie auf einmal und prüft vorher jedes RAW. Panoramen, HDR und Stapel stehen getrennt und bleiben dabei liegen, ebenso grün markierte und solche mit mehr Sternen als das RAW. Heißt ein TIFF genauso wie das RAW und liegt direkt daneben, zählt beides als ein Foto und erscheint hier nicht.")
            HelpText("**Verwaiste Begleitdateien:** Löschst du ein Foto mit dieser App, gehen seine Begleitdateien mit. Löschst oder verschiebst du es im Finder, bleiben sie oft liegen. Der Punkt links zeigt solche Reste. Vorschauen kannst du bedenkenlos löschen. Bei Bearbeitungen sieh vorher nach, ob du das Foto nur verschoben hast. Gibt es ein Foto mit dem Namen in einem anderen Ordner, löscht die App die Datei nicht.")
            HelpText("Feiner eingrenzen geht mit dem Filter-Knopf oben (Trichter-Symbol, gefüllt solange ein Filter wirkt):")
            HelpBullets([
                "**Aufnahmeart:** Alle, nur Fotos, Videos, Live-Fotos oder Screenshots.",
                "**Bewertung:** z.B. nur aussortierte Fotos oder nur 5 Sterne.",
                "**Dateigröße:** große Dateien finden, die viel Platz brauchen.",
                "**Dateitypen:** z.B. nur JPG oder nur RAW-Dateien der Kamera.",
                "**Unterordner einbeziehen:** auch Fotos in Ordnern innerhalb des Ordners zeigen.",
                "**Suche** (oben rechts): nach einem Teil des Dateinamens suchen.",
            ])
            HelpText("Oben rechts stellst du die Sortierung (Name, Größe, Datum) und mit dem Regler die Größe der Vorschaubilder ein.")
        case .view:
            HelpKeys([
                ("\(Shortcuts.label(.loupe))", "Großansicht öffnen/schließen (auch Doppelklick)"),
                ("← →", "In der Großansicht blättern (auch mit den Pfeilen am Rand)"),
                ("+  −", "Vergrößern und verkleinern"),
                ("\(Shortcuts.label(.play))", "Video oder Live-Clip abspielen und anhalten"),
                ("Esc", "Großansicht schließen"),
                ("\(Shortcuts.label(.info))  oder  \(Shortcuts.label(.infoMenu))", "Info-Spalte rechts ein- und ausblenden: Kamera, Datum, Ort, Dateigröße"),
            ])
            HelpText("**Vergrößern:** mit zwei Fingern auf dem Trackpad, mit dem Mausrad oder den Lupen unter dem Foto. Zum Verschieben das Bild ziehen. Ein Doppelklick zeigt wieder das ganze Foto, noch einer schließt die Großansicht.")
            HelpText("Unten steht, wie das Foto heißt und in welchem Ordner es liegt. Den vollständigen Pfad zeigt „Darstellung → Pfadleiste einblenden“ (\(Shortcuts.label(.pathBar))), den Dateityp auf den Bildern „Darstellung → Dateityp auf Vorschaubildern“. Mit Rechtsklick auf ein Foto gibt es weitere Befehle, z.B. „Öffnen“ oder Bewerten. Das wirkt auf genau dieses Foto – oder auf die ganze Auswahl, wenn es dazugehört.")
            HelpText("**Weitergeben:** Zieh ein Foto mit der Maus in ein anderes Programm oder in einen Ordner im Finder, auch mehrere ausgewählte auf einmal. Dabei entsteht immer eine Kopie, das Foto bleibt an seinem Platz. Der Teilen-Knopf unten rechts schickt es per AirDrop, Nachrichten oder Mail. Gibt es neben dem RAW ein JPG, wird das JPG geteilt.")
            HelpText("Die Info-Spalte (Knopf „i“ ganz rechts oben) zeigt immer das gewählte Foto und wechselt beim Blättern mit.")
            HelpNote("In der Info-Spalte gibt es bei Fotos mit Ortsangabe einen Link zu Apple Karten.", icon: "map", tint: .blue)
        case .cleanup:
            HelpText("Gelöscht wird nur nach einer Rückfrage, die dir alle betroffenen Bilder zeigt.")
            HelpBullets([
                "**Aussortierte löschen …** (unten rechts) verschiebt alle aussortierten Fotos der Ansicht in den Papierkorb. Von dort kannst du sie zurücklegen, solange du ihn nicht leerst.",
                "**Platz wird erst frei, wenn du den Papierkorb leerst.**",
                "Steht im Dialog eine **rote Warnung**, würdest du Original und Kopien zusammen löschen. Willst du eines behalten, brich ab.",
                "**Löschen …** (Rechtsklick auf ein Foto oder ⌘⌫) verschiebt nur die gerade ausgewählten Fotos.",
                "Zu jedem Foto gehören oft Begleitdateien (gleicher Name, andere Endung). Die App verschiebt sie immer gemeinsam.",
                "Bei iPhone-Live-Fotos gehören Foto und kurzes Video zusammen und werden zusammen verschoben.",
            ])
            HelpNote("Auf dem NAS (Netzlaufwerk) gibt es keinen macOS-Papierkorb. Dort landen die Dateien im Ordner „_Papierkorb_Foto-Sichtung“ auf demselben Laufwerk. Endgültig weg sind sie erst, wenn du diesen Ordner im Finder löschst.", icon: "externaldrive", tint: .orange)
            HelpNote("Fotos in iCloud Drive, OneDrive oder Dropbox verschwinden beim Löschen auf allen deinen Geräten. Willst du nur auf diesem Mac Platz schaffen: im Finder Rechtsklick auf die Datei → „Download entfernen“.", icon: "icloud", tint: .orange)
            if Library.hasArchive {
                HelpNote("„Aussortierte in Session-Trash“ und die „Aufräum-Pipeline“ (Menü „Aufräumen“) sind für das eigene Session-Archiv gedacht.", icon: "exclamationmark.triangle", tint: .orange)
            }
        case .green:
            HelpText("Wer mit Sessions arbeitet (Ordner mit Capture, Selects und Output), kann die grün markierten Fotos als eigene, kleinere Session kopieren. Die ursprüngliche Session bleibt, wie sie ist.")
            HelpSteps([
                ("flag", "Grün markieren", "Das machst du in \(Erweiterungen.fotoprogramme). Foto-Sichtung zeigt an grünen Fotos ein Fähnchen. Links unter „Grün markiert“ siehst du nur diese."),
                ("doc.on.doc", "Vorschau öffnen", "Menü „Ablage“ → „Grüne Auswahl als Session kopieren …“. Klicke Fotos an, die nicht mitsollen."),
                ("checkmark.circle", "Kopieren", "Bearbeitungen und passende Exporte kommen mit. Die App vergleicht jede Kopie mit dem Original."),
            ])
            HelpBullets([
                "**Wo liegt die Kopie?** In der Session im Ordner „_Gruen_Auswahl“. Mit „Ändern …“ wählst du einen anderen Ort.",
                "**Später mehr grüne Fotos?** Öffne den Dialog noch einmal und ergänze die Auswahl. Vorhandene Dateien werden nie überschrieben.",
                "**Nicht kopiert** werden aussortierte Fotos und alles im Trash.",
            ])
            HelpNote("Original und Kopie sind danach getrennt: Sterne und Bearbeitungen werden nicht abgeglichen. Als doppelte Fotos schlägt die App diese Kopien nicht vor, solange sie im Ordner „_Gruen_Auswahl“ liegen.", icon: "info.circle", tint: .blue)
        case .compare:
            HelpText("Wenn es dasselbe Foto mehrfach gibt, zeigt die App die Kopien nebeneinander. Umschalten oben mit „Raster“ / „Nebeneinander“ (\(Shortcuts.label(.grid)) / \(Shortcuts.label(.pairs))).")
            HelpBullets([
                "Die **aktive Karte** hat einen kräftigen Rahmen. Nur auf sie wirken 1–5, \(Shortcuts.label(.reject)), \(Shortcuts.label(.acceptProposal)) und \(Shortcuts.label(.keep)). Wechseln: Klick oder Pfeiltasten (↑ ↓ = Gruppe).",
                "**Im Finder zeigen:** Klicke unter dem Bild auf den Ordner oder mit der rechten Maustaste auf die Karte.",
                "**Mehrere auf einmal:** Mit ⌘-Klick nimmst du einzelne Karten dazu, mit ⇧-Klick alle bis dorthin, mit ⌘A alle Kopien. Beim Aussortieren bleibt von jedem Foto mindestens eines, das du nicht gewählt hast.",
                "**Alle Kopien aussortieren …** erledigt alles in einem Schritt. Du kannst auch einen Ordner wählen, zum Beispiel eine alte Sicherung: Dann geht nur weg, was es außerhalb davon genau gleich gibt.",
                "Das **Original** ist blau markiert und bleibt erhalten.",
                "**Als Original** macht eine andere Kopie zum Original. Das geht nur, wenn die Kopie alles enthält, zum Beispiel auch das RAW.",
                "**Welches ist das Original?** Unter den Fotos steht, was für eines spricht, zum Beispiel mehr Sterne oder der ursprüngliche Dateiname. Mit \(Shortcuts.label(.makeOriginal)) wird das gewählte Foto zum Original, danach kannst du die Kopie gleich mit \(Shortcuts.label(.acceptProposal)) aussortieren.",
                "**Beide aussortieren (\(Shortcuts.label(.rejectGroup)))** nimmst du, wenn du das Foto gar nicht mehr brauchst. Vor dem Löschen warnt die App noch einmal, dass kein Exemplar bleibt.",
                "**Vergleichen (\(Shortcuts.label(.compare)))** zeigt links das Original und rechts die Kopie des gewählten Fotos, danach die nächsten doppelten Fotos der Ansicht. Oben steht, warum sie verglichen werden und wann sie gefunden wurden. Mit dem Mausrad wird überall gleichzeitig gezoomt, so siehst du kleinste Unterschiede.",
                "Abweichende Werte (z.B. Größe oder Datum) sind orange hinterlegt.",
            ])
            HelpText("**Serienaufnahmen** (Kachel auf „Platz schaffen“): Zeigt Fotos, die kurz hintereinander entstanden sind, als eine Kachel je Serie. Klicke eine an, blättere mit den Pfeiltasten und markiere mit \(Shortcuts.label(.keep)), was bleiben soll. „Rest aussortieren“ sortiert die übrigen aus und öffnet die nächste Serie. Soll alles bleiben, klicke auf „Zusammen behalten“, soll nichts bleiben, auf „Ganze Serie aussortieren“. Wie dicht die Fotos aufeinander folgen müssen, stellst du oben bei „Abstand höchstens“ ein. In großen Archiven wählst du daneben einen einzelnen Ordner oder blendest mit „Nur offene“ aus, was du schon durchgesehen hast.")
            HelpNote("Fotos für Panoramen, Fokusstapel, Belichtungsstapel und Zeitraffer sehen wie eine Serie aus, man braucht sie aber alle. Die App erkennt viele davon, sperrt sie und zeigt sie über den Kacheln getrennt an. Sie erkennt aber nicht alle. Schau also hin, bevor du den Rest aussortierst.", icon: "square.3.layers.3d", tint: .orange)
            HelpText("**Gleiches Foto, andere Qualität** (Kachel auf „Platz schaffen“): Findet verkleinerte oder stärker komprimierte Fotos, zum Beispiel aus WhatsApp, und dasselbe Foto als HEIC und JPG. Die App schlägt vor, das beste zu behalten. Klicke auf ein Bild, um es groß neben dem besten zu sehen. Damit es schneller geht, hake mehrere Fotos an und klicke unten auf „Bei … angehakten Fotos nur das beste behalten“.")
            HelpNote("Hier vergleicht die App, wie die Bilder aussehen. Bei Serienbildern, die fast gleich sind, kann sie sich irren. Schau deshalb kurz hin, bevor du etwas aussortierst.", icon: "eye", tint: .orange)
            HelpText("**Zwei Ordner vergleichen** (Seitenleiste unter „Orte“, Menü „Aufräumen“ oder \(Shortcuts.label(.compareFolders))): Wähle links und rechts einen Ordner oder ziehe ihn aus dem Finder hinein. Du siehst, welche Fotos in beiden sind und welche nur in einem. Verglichen wird der Inhalt, der Dateiname ist egal. Auf einem Netzlaufwerk kann das lange dauern, die App zeigt deshalb die Restzeit an.")
            HelpText("**Trotz Bearbeitungen aussortieren:** Hat ein Foto auf einer Seite eigene Bearbeitungen, die drüben fehlen oder älter sind, lässt „Alle aussortieren“ es liegen. Dafür gibt es einen eigenen Knopf. Er zeigt vorher, welche Dateien mit Bearbeitungen verloren gehen. Fotos mit mehr Sternen und Live-Fotos bleiben auch dann liegen.")
            HelpText("**Ganzen Ordner löschen:** Steht in der Seitenleiste neben einem Unterordner „nur Kopien“, gibt es alle Fotos darin auch woanders. Klicke mit der rechten Maustaste darauf und wähle „Ganzen Ordner löschen …“. Die App vergleicht zuerst den Inhalt und fragt dann nach. Liegt noch etwas anderes darin, bleibt der Ordner.")
            HelpNote("Aussortieren kannst du dort nur, was auf der anderen Seite genau gleich vorhanden ist und dort auch bleibt. Ist einer der Ordner deine Sicherung, lass beide, wie sie sind.", icon: "externaldrive.badge.checkmark", tint: .orange)
            HelpText("Tasten in der großen Vergleichsansicht:")
            HelpKeys([
                ("\(Shortcuts.label(.acceptProposal))", "Alle Kopien aussortieren, weiter zur nächsten Gruppe"),
                ("\(Shortcuts.label(.rejectGroup))", "Original und Kopien aussortieren, weiter zur nächsten Gruppe"),
                ("\(Shortcuts.label(.keep))", "Alle Kopien behalten, weiter zur nächsten Gruppe"),
                ("← →", "Nur blättern, nichts entscheiden"),
                ("\(Shortcuts.label(.makeOriginal))", "Original und Kopie tauschen"),
                ("\(Shortcuts.label(.info))  oder  \(Shortcuts.label(.infoMenu))", "Infos zum Foto unter dem Mauszeiger (sonst zum Original)"),
            ])
        case .proposals:
            HelpText("Auf diesem Mac kann eine KI (Qwen) über die Fotos schauen. Sie macht nur **Vorschläge** – zum Beispiel „das ist eine Kopie“ oder „das ist ein Screenshot“. Ohne dich passiert nichts.")
            HelpKeys([
                ("\(Shortcuts.label(.acceptProposal))", "Vorschlag übernehmen (setzt die vorgeschlagenen Sterne)"),
                ("\(Shortcuts.label(.keep))", "Foto behalten, Vorschlag verwerfen"),
                ("\(Shortcuts.label(.compare))", "Original und Kopie vergleichen"),
            ])
            HelpNote("Wenn du die KI nicht benutzt, ist dieser Bereich einfach leer – das ist normal.", icon: "info.circle", tint: .blue)
        case .keys:
            HelpText("Lass dir die Liste als kleines Fenster anzeigen, das über den Fotos schwebt. So hast du sie beim Arbeiten im Blick. Es geht auch mit \(Shortcuts.label(.shortcuts)) oder im Menü „Hilfe“.")
            Button { ShortcutPanel.show() } label: { Label("Als schwebendes Fenster zeigen", systemImage: "macwindow.on.rectangle") }
            HelpText("**Eigene Tasten:** Klicke auf eine umrandete Taste und drücke die neue. Gehört sie schon zu etwas anderem, kannst du beide tauschen. Die übrigen Tasten sind fest, zum Beispiel 1 bis 5 für die Sterne.")
            ShortcutList().padding(Theme.s3).cardStyle()
        case .faq:
            HelpFAQ("Die App lässt sich nicht öffnen („nicht verifizierter Entwickler“).",
                    "Die Meldung schließen, dann „Systemeinstellungen → Datenschutz & Sicherheit“ öffnen, ganz nach unten gehen und bei Foto-Sichtung auf „Dennoch öffnen“ klicken. Auf älteren Macs (macOS 14) reicht im Finder Rechtsklick auf die App → „Öffnen“. Das ist nur beim ersten Mal nötig.")
            HelpFAQ("Ich habe aus Versehen ein Foto gelöscht.",
                    "Papierkorb im Dock öffnen, Foto suchen, Rechtsklick → „Zurücklegen“. Auf dem NAS liegt es im Ordner „_Papierkorb_Foto-Sichtung“.")
            HelpFAQ("Ich habe gelöscht, aber der Mac ist genauso voll.",
                    "Die Fotos liegen noch im Papierkorb. Rechtsklick auf den Papierkorb im Dock → „Papierkorb entleeren“. Danach lassen sie sich nicht mehr zurückholen.")
            HelpFAQ("Die Fotos aus der Fotos-App sind nicht zu sehen.",
                    "Apple Fotos verwaltet seine Bilder in einer eigenen Mediathek. Foto-Sichtung fasst sie bewusst nicht an. Bitte dort aufräumen: In der Seitenleiste der Fotos-App gibt es „Duplikate“ und „Videos“.")
            HelpFAQ("Es steht „Laufwerk nicht verbunden“.",
                    "Das Netzlaufwerk (NAS) ist gerade nicht verbunden. Im Finder unter „Netzwerk“ verbinden oder einen Ordner auf dem Mac wählen.")
            HelpFAQ("Kann ich Fotos ansehen, wenn die Platte nicht angesteckt ist?",
                    "Ja. Öffne den Ordner einmal mit Laufwerk und klicke links unter dem Ordnernamen auf „Offline verfügbar machen …“. Danach steht er links unter „Offline verfügbar“. Ohne Laufwerk kannst du ansehen, bewerten und aussortieren, zum Beispiel im Flugzeug. Steckt das Laufwerk wieder, lies den Ordner neu ein: Dann fragt die App, ob sie deine Markierungen übernehmen soll. Löschen geht nur mit Laufwerk.")
            HelpFAQ("Meine Sterne sind in Apple Fotos nicht zu sehen.",
                    "Apple Fotos liest die Begleitdateien nicht. Die Sterne sieht man in Foto-Sichtung und in den meisten Fotoprogrammen, die XMP-Dateien lesen.")
            HelpFAQ("Neben meinen Fotos liegen plötzlich .xmp-Dateien.",
                    "Darin stehen die Sterne. Bitte nicht löschen, sonst ist die Bewertung weg. Die Fotos selbst bleiben unverändert.")
            HelpFAQ("Die App ist langsam.",
                    "Bei sehr vielen Fotos oder auf dem NAS dauert das Einlesen etwas. Lieber einzelne Unterordner öffnen statt eines ganzen Archivs.")
        }
    }
}

// MARK: - Bausteine

private struct HelpText: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }
    var body: some View {
        Text(text).font(.body).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
    }
}

private struct HelpBullets: View {
    let items: [LocalizedStringKey]
    init(_ items: [LocalizedStringKey]) { self.items = items }
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s2) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: Theme.s2) {
                    Circle().fill(Color.secondary).frame(width: 5, height: 5).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 1 }
                    Text(item).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private struct HelpSteps: View {
    let steps: [(String, LocalizedStringKey, LocalizedStringKey)]
    init(_ steps: [(String, LocalizedStringKey, LocalizedStringKey)]) { self.steps = steps }
    var body: some View {
        VStack(spacing: Theme.s2) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                HStack(alignment: .top, spacing: Theme.s3) {
                    Text("\(i + 1)")
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Color.accentColor))
                    VStack(alignment: .leading, spacing: 2) {
                        Label(step.1, systemImage: step.0).font(.headline)
                        Text(step.2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(Theme.s3)
                .cardStyle()
            }
        }
    }
}

private struct HelpKeys: View {
    let rows: [(LocalizedStringKey, LocalizedStringKey)]
    init(_ rows: [(LocalizedStringKey, LocalizedStringKey)]) { self.rows = rows }
    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                HStack(spacing: Theme.s3) {
                    KeyCap(key: row.0).frame(width: 130, alignment: .leading)
                    Text(row.1).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Theme.s3)
                .padding(.vertical, Theme.s2)
                if i < rows.count - 1 { Divider().padding(.leading, Theme.s3) }
            }
        }
        .cardStyle()
    }
}

private struct HelpNote: View {
    let text: LocalizedStringKey
    let icon: String
    let tint: Color
    init(_ text: LocalizedStringKey, icon: String, tint: Color) { self.text = text; self.icon = icon; self.tint = tint }
    var body: some View {
        HStack(alignment: .top, spacing: Theme.s3) {
            Image(systemName: icon).foregroundStyle(tint).font(.title3)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(Theme.s3)
        .cardStyle(tint: tint)
    }
}

private struct HelpFAQ: View {
    let question: LocalizedStringKey
    let answer: LocalizedStringKey
    init(_ question: LocalizedStringKey, _ answer: LocalizedStringKey) { self.question = question; self.answer = answer }
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.s1) {
            Text(question).font(.headline).fixedSize(horizontal: false, vertical: true)
            Text(answer).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.s3)
        .cardStyle()
    }
}
