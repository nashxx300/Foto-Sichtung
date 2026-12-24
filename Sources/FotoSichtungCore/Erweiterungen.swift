import Foundation

/// Anschlussstellen für andere Programme. Ohne Einträge kennt die App nur XMP-Dateien. Eine eigene Fassung kann hier
/// beim Start weitere Quellen eintragen - einmal, bevor irgendetwas eingelesen wird, danach nur noch lesen.
public enum Erweiterungen {
    /// Weitere Quellen für die grüne Markierung neben der XMP
    nonisolated(unsafe) public static var farbquellen: [Farbquelle] = []
    /// Unterordner neben den Fotos, deren Dateien zum Foto gehören (`PhotoSet.subfolderFiles`)
    nonisolated(unsafe) public static var begleitordner: [Begleitordner] = []
    /// Endungen von Dateien, die Programme neben ein Foto legen (außer XMP) - für `OrphanFiles`
    nonisolated(unsafe) public static var begleitendungen: Set<String> = []
    /// Namensteile (klein geschrieben), an denen man ein aus einer Bearbeitung entstandenes DNG erkennt.
    /// Ohne Einträge gilt jedes DNG als mögliches Original und ist im Zweifel geschützt.
    nonisolated(unsafe) public static var bearbeiteteDNGKennungen: [String] = []
    /// Zusätzliche Paket-Endungen, in die der Scanner nie hineinliest
    nonisolated(unsafe) public static var weiterePaketendungen: Set<String> = []
    /// Session-Datei eines Programms, die beim Kopieren einer grünen Auswahl auf Wunsch mitkommt
    nonisolated(unsafe) public static var sessiondatei: Sessiondatei?
    /// Für Hinweise in der Oberfläche: „Markiere Fotos in … grün“
    nonisolated(unsafe) public static var fotoprogramme = String(localized: "deinem Fotoprogramm")
    /// Freiwillige Spende im Menü Hilfe (derselbe Link wie in README und `.github/FUNDING.yml`). Die eigene Fassung
    /// für Familie und eigene Macs setzt ihn auf nil, dann fehlt der Menüpunkt.
    nonisolated(unsafe) public static var spendenlink = URL(string: "https://ko-fi.com/nashxx300")

    /// Alle Vorschau-Unterordner der Begleitordner (zählen nicht als Bearbeitung und werden nicht mitkopiert)
    static var vorschauordner: Set<String> { Set(begleitordner.flatMap(\.vorschauordner)) }

    /// `dir` ist ein Begleitordner (und kein gleichnamiger gewöhnlicher Ordner)
    static func istBegleitordner(_ dir: URL) -> Bool { begleitordner.contains { $0.erkennen(dir) } }

    /// Liegt `relative` (Pfad ab einem Fotoordner) in einem Vorschau-Unterordner eines Begleitordners?
    static func istVorschau(_ relative: [String]) -> Bool {
        begleitordner.contains { b in
            relative.lastIndex(of: b.name).map { i in relative[i...].contains { b.vorschauordner.contains($0) } } ?? false
        }
    }
}

/// Eine weitere Quelle für die grüne Markierung, z.B. die Einstellungsdatei eines Bildbearbeiters
public struct Farbquelle: Sendable {
    /// Für Hinweise wie „Grün in XMP, nicht in …“
    public let name: String
    /// Auf Netzlaufwerken nur lesen, wenn die XMP nichts sagt; den Rest holt `Scanner.completeColors` bei Bedarf
    public let spaetAufNetzlaufwerken: Bool
    /// Hat das Set überhaupt Dateien dieser Quelle?
    public let hatDaten: @Sendable (PhotoSet) -> Bool
    /// true = grün, false = andere oder keine Farbe, nil = keine Aussage
    public let gruen: @Sendable (PhotoSet) -> Bool?

    public init(name: String, spaetAufNetzlaufwerken: Bool, hatDaten: @escaping @Sendable (PhotoSet) -> Bool,
                gruen: @escaping @Sendable (PhotoSet) -> Bool?) {
        self.name = name
        self.spaetAufNetzlaufwerken = spaetAufNetzlaufwerken
        self.hatDaten = hatDaten
        self.gruen = gruen
    }
}

/// Unterordner neben den Fotos, in dem ein Programm je Foto eigene Dateien ablegt. Sie heißen „<Bilddateiname>.<…>“
/// und gehören zum Foto: Sie werden mit ihm verschoben, gelöscht und kopiert und behalten dabei ihren Unterordner.
public struct Begleitordner: Sendable {
    public let name: String
    /// Unterordner darin, die nur Vorschauen enthalten
    public let vorschauordner: Set<String>
    /// Endungen der Dateien und ihre Beschreibung in der Info-Ansicht
    public let endungen: Set<String>
    public let beschreibung: String
    /// Ist `dir` wirklich so ein Ordner? Ein gleichnamiger gewöhnlicher Ordner wird ganz normal eingelesen.
    public let erkennen: @Sendable (URL) -> Bool

    public init(name: String, vorschauordner: Set<String>, endungen: Set<String>, beschreibung: String,
                erkennen: @escaping @Sendable (URL) -> Bool) {
        self.name = name
        self.vorschauordner = vorschauordner
        self.endungen = endungen
        self.beschreibung = beschreibung
        self.erkennen = erkennen
    }
}

/// Session-Datei eines Programms (eine SQLite-Datenbank neben `Capture`)
public struct Sessiondatei: Sendable {
    public let endung: String
    /// Für Texte wie „Session-Datei für … mitkopieren“
    public let programm: String
    /// Zusätzlicher Hinweis in der Oberfläche
    public let hinweis: String

    public init(endung: String, programm: String, hinweis: String = "") {
        self.endung = endung
        self.programm = programm
        self.hinweis = hinweis
    }
}
