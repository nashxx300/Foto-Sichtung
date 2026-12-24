import SwiftUI
import FotoSichtungCore
import Observation
#if canImport(FotoSichtungErweiterungen)
import FotoSichtungErweiterungen
#endif

/// Serialisiert Schreibzugriffe auf XMP-Sidecars (schnelles Mehrfach-Bewerten)
actor RatingWriter {
    static let shared = RatingWriter()
    func write(_ rating: Int, for set: PhotoSet) throws -> URL? { try Metadata.writeRating(rating, for: set) }
    func write(_ rating: Int, for sets: [PhotoSet]) -> [String: Result<URL?, Error>] { Metadata.writeRatings(rating, for: sets) }
}

public enum ViewMode: String, CaseIterable, Identifiable, Sendable {
    case grid, pairs

    public var id: String { rawValue }
    public var label: String { self == .grid ? String(localized: "Raster") : String(localized: "Nebeneinander") }
    public var icon: String {
        switch self {
        case .grid: return "square.grid.3x3"
        case .pairs: return "square.split.2x1"
        }
    }
}

/// Ein Schritt für „Rückgängig“ (⌘Z): Bewertungen und erledigte Vorschläge einer Aktion
struct UndoStep {
    let label: String
    var ratings: [(set: PhotoSet, old: Int?)] = []
    /// Aus der Ansicht entfernte Vorschläge (Set-id -> Vorschlag)
    var proposals: [String: Proposal] = [:]
    /// Dieselben Vorschläge, soweit sie in vorschlaege.json standen
    var stored: [String: Proposal] = [:]
    var entries: [[String: Any]] = []
    /// Neue Bewertung je Set-id (die letzte zählt) - für „Wiederholen“
    var news: [String: Int] = [:]
    /// Bewusst alle Exemplare aussortiert: „Wiederholen“ verlangt dann kein bleibendes Original
    var allCopiesGone = false
    var isEmpty: Bool { ratings.isEmpty && proposals.isEmpty && entries.isEmpty }
}

/// Rückfrage, bevor mit der Kopie auch das letzte Exemplar aussortiert wird (das Original ist es schon)
struct LastCopyQuestion {
    let name: String
    let reject: @MainActor () -> Void
}

/// Hinweis nach dem Löschen - bleibt stehen, bis man ihn schließt
struct DeleteSummary: Equatable {
    let title: String
    let detail: String
    /// Ordner für den Knopf (Papierkorb bzw. Ersatz-Papierkorb auf dem Netzlaufwerk)
    let folder: URL?
    let button: String
}

@MainActor @Observable
final class Library {
    /// Ohne Einrichtung ein Pfad, den es nie gibt - `hasArchive` ist dann falsch
    static let archive = URL(fileURLWithPath: Einrichtung.aktuell.archiv ?? "/kein-archiv-eingerichtet")
    static let review = archive.appendingPathComponent("_Trash_Sichtung")
    static let pictures = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures")
    static let downloads = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
    static let documents = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents")

    /// Archiv-Funktionen (Session-Trash, Pipeline, Schnellauswahl Archiv) nur auf dem Mac mit dem Archiv -
    /// auf anderen Macs (Familie) bleiben sie ausgeblendet
    static var hasArchive: Bool { FileManager.default.fileExists(atPath: archive.path) }
    /// KI-Vorschläge nur, wenn Qwen auf diesem Mac schon einmal Vorschläge gespeichert hat - der Ordner
    /// qwen-harness/ allein reicht nicht, er liegt in jedem geklonten Repo (auch auf Macs ohne Modell)
    static var hasQwen: Bool { FileManager.default.fileExists(atPath: proposalsFile.path) }

    var root: URL?
    var recursive: Bool = UserDefaults.standard.object(forKey: "recursive") as? Bool ?? true {
        didSet { UserDefaults.standard.set(recursive, forKey: "recursive"); rescan() }
    }

    /// Fotos der mitgenommenen Ordner - alles in der App arbeitet damit
    var sets: [PhotoSet] = []
    /// Fotos aus abgewählten Unterordnern (siehe `Library+Ordnerwahl.swift`)
    var excludedSets: [PhotoSet] = []
    var folderChoice = FolderChoice(root: "/")
    /// Reihenfolge beim Einlesen, um abgewählte Fotos wieder richtig einzureihen
    @ObservationIgnored var scanOrder: [String: Int] = [:]
    /// Aufgelöste Pfade (`Proposals.key`) seit dem Einlesen - auf dem Netzlaufwerk dauert jeder einzelne
    @ObservationIgnored var resolvedKeys: [String: String] = [:]

    /// `Proposals.key` mit Gedächtnis bis zum nächsten Einlesen - jedes Auflösen fragt das Laufwerk, auf dem NAS hinge das Fenster
    func resolvedKey(_ path: String) -> String {
        if let known = resolvedKeys[path] { return known }
        let k = Proposals.key(path)
        resolvedKeys[path] = k
        return k
    }
    var visible: [PhotoSet] = []
    /// Alle Dateitypen im Ordner (Reihenfolge der Seitenleiste)
    var availableTypes: [TypeStat] = []
    /// Anzahl/Speicher je Typ über die Sets, die alle Filter außer dem Dateityp erfüllen
    var typeStats: [String: TypeStat] = [:]
    /// Sichtbare Sets (alle Filter) bzw. alle eingelesenen Sets
    var viewTotal = StorageTotal()
    var folderTotal = StorageTotal()
    /// Ids, die beim letzten `applyFilters` alle Filter außer dem Dateityp erfüllt haben
    var baseIDs: Set<String> = []
    var isScanning = false
    var scannedDirs = 0 { didSet { trackLoad() } }
    /// Beim Einlesen bisher gefundene Ordner. Solange `scannedDirs` 0 ist, wird noch gesucht.
    var foundDirs = 0 { didSet { trackLoad() } }
    /// Der Ordner wird gerade geöffnet, bis auch die Kopien gesucht sind (`LoadPhase`)
    var isOpening = false
    /// Geschätzte Restzeit des laufenden Schritts in Sekunden, nil = noch unklar
    var loadRemaining: TimeInterval?
    @ObservationIgnored var loadPace = Pace()
    @ObservationIgnored var loadKind: LoadPhase.Kind?
    var isBusy = false
    var scanGeneration = 0
    /// Unterordner, der gerade einzeln aktualisiert wird (`Library+Aktualisieren`)
    var refreshing: String?
    @ObservationIgnored var refreshCount = 0
    var rescanAfterDelete = false
    var acceptingProposals = false
    /// Noch nicht geschriebene Bewertungen (id -> Wert) - überleben ein gleichzeitiges Neu-Einlesen
    var pendingRatings: [String: Int] = [:]
    /// Bewertungen in der Reihenfolge, in der sie noch zu schreiben sind (`writeRatingsInOrder`)
    @ObservationIgnored var ratingJobs: [RatingJob] = []
    @ObservationIgnored var isWritingRatings = false
    struct RatingJob { let rating: Int; let set: PhotoSet; let id: String; let old: Int? }
    /// Dateien werden gerade in den Papierkorb verschoben
    @ObservationIgnored var isDeleting = false

    /// Position je Id in `sets` und `visible` - nach jeder Änderung der Reihenfolge mit `reindex()` erneuern
    @ObservationIgnored var setIndex = SetIndex()
    @ObservationIgnored var visibleIndex = SetIndex()
    /// Zählt Änderungen an Fotos, Filtern, Vorschlägen bzw. an Bewertungen. Was daraus berechnet wird, gilt bis zur
    /// nächsten Änderung (`cached`) - die Oberfläche fragt bei jedem Tastendruck danach.
    var contentVersion = 0
    var ratingVersion = 0
    /// Steigt nur, wenn andere Fotos in `sets` stehen - `contentVersion` auch bei jedem Filtern
    @ObservationIgnored var setsVersion = 0
    @ObservationIgnored var cache: [String: (version: Int, value: Any)] = [:]

    /// Positionen in `sets` in der gewählten Sortierung - das Sortieren tausender Namen dauert, beim Filtern bleibt sie gleich
    @ObservationIgnored var sorted: (field: SortField, descending: Bool, positions: [Int])?

    func sortedSets() -> [PhotoSet] {
        if let s = sorted, s.field == sortField, s.descending == sortDescending, s.positions.count == sets.count {
            return s.positions.map { sets[$0] }
        }
        let result = SetSort(field: sortField, ascending: !sortDescending).sorted(sets)
        sorted = (sortField, sortDescending, result.compactMap { setIndex.position(of: $0.id, in: sets) })
        return result
    }

    /// Nach jeder Änderung, welche Fotos in `sets` stehen
    func reindexSets() {
        setIndex = SetIndex(sets)
        sorted = nil
        setsVersion += 1
        reindex()
    }

    func reindex() {
        visibleIndex = SetIndex(visible)
        contentVersion += 1
    }

    /// `version` hier übergeben heißt auch: SwiftUI zeichnet neu, wenn sie sich ändert
    func cached<T>(_ name: String, _ version: Int, _ make: () -> T) -> T {
        if let c = cache[name], c.version == version, let v = c.value as? T { return v }
        let v = make()
        cache[name] = (version, v)
        return v
    }

    /// Set im geöffneten Ordner
    func loaded(_ id: String) -> PhotoSet? { setIndex.position(of: id, in: sets).map { sets[$0] } }
    func shown(_ id: String) -> PhotoSet? { visibleIndex.position(of: id, in: visible).map { visible[$0] } }

    // Qwen-Vorschläge (qwen-harness/vorschlaege.json)
    static let proposalsFile = repoDirectory.appendingPathComponent("qwen-harness/vorschlaege.json")
    /// Vom Nutzer gepflegte Ordnerliste des Harness - nur Vorschläge darin (und im Archiv) gelten
    static let rootsFile = repoDirectory.appendingPathComponent("qwen-harness/foto_roots.json")
    /// Ordner nur dieses Macs (nicht im Repo, in .gitignore) - ergänzt/überschreibt rootsFile
    static let localRootsFile = repoDirectory.appendingPathComponent("qwen-harness/foto_roots.local.json")
    /// Erlaubte Ordner für Vorschlagspfade, bei jedem Laden neu gelesen (wie im Harness)
    static func proposalRoots() -> [URL] {
        Proposals.allowedRoots(configFile: rootsFile, localFile: localRootsFile) + [archive]
    }
    /// Vorschläge, die beim letzten Laden wegen unzulässiger Pfade ignoriert wurden
    var rejectedProposalsCount = 0
    /// Gefundene Kopien - gesucht wird erst nach dem Einlesen, im Hintergrund (`copiesPending`)
    var foundCopies: [DuplicateDetector.DuplicateMatch] = []
    /// Suche nach Kopien mit ganz anderem Namen: läuft nach dem Einlesen von selbst, auf Netzlaufwerken erst auf Wunsch
    enum RenamedSearch: Equatable { case waiting, running(CopyProgress), finished }
    var renamedSearch = RenamedSearch.waiting { didSet { trackLoad() } }
    /// Netzlaufwerk: Suche nach Kopien mit ähnlichem Namen. total 0 = kommt gleich, auch auf dem Mac (`expectCopies`); nil = fertig
    /// oder von `renamedSearch` abgelöst
    var copySearch: CopyProgress? { didSet { trackLoad() } }
    /// Netzlaufwerk: Sterne, Farben und Videolängen werden noch gelesen (`Library+Nachlesen`); nil = fertig
    var contentProgress: (done: Int, total: Int)? { didSet { trackLoad() } }
    @ObservationIgnored var contentReader: ContentReader?
    @ObservationIgnored var copyTask: Task<[DuplicateDetector.DuplicateMatch], Never>?
    /// Auf dem Netzlaufwerk für diesen Ordner gewünscht - dann auch nach jedem Neu-Einlesen
    @ObservationIgnored var renamedRequested = false
    @ObservationIgnored var renamedTask: Task<[DuplicateDetector.DuplicateMatch], Never>?
    /// Dieselben, nachdem „Als Original“ angewendet wurde
    var copyMatches: [DuplicateDetector.DuplicateMatch] = []
    /// Mit „Als Original“ gewählte Sets, deren Tausch nicht in vorschlaege.json stehen kann (siehe `changeOriginal`)
    @ObservationIgnored var preferredOriginals: Set<String> = []
    /// Alle im Ordner bekannten Paare „gleiches Foto“, auch schon erledigte - für die Warnung vor dem letzten Exemplar
    @ObservationIgnored var copyLinks: [String: Set<String>] = [:]
    /// Automatisch erkannte Kopien im aktuell geöffneten Ordner
    var timestampDuplicatesCount = 0
    var discardedProposalIDs: Set<String> = []
    /// Hier gelöschte Dateien (Schlüssel wie in `Proposals.key`): taugen nicht mehr als Original eines Vorschlags
    @ObservationIgnored var deletedKeys: Set<String> = []
    /// Rückfrage vor "Alle Vorschläge in Ansicht übernehmen"
    var confirmAcceptAll = false
    /// Dialog „Alle Kopien aussortieren …“
    var copyCleanupOpen = false
    /// Eine Rückfrage zu einer Massenaktion ist offen
    var asksBeforeBulk: Bool { confirmAcceptAll || copyCleanupOpen }
    var lastCopyQuestion: LastCopyQuestion?
    var proposalsByPath: [String: Proposal] = [:]
    /// Vorschläge zugeordnet zur Set-id im geöffneten Ordner
    var proposals: [String: Proposal] = [:] { didSet { contentVersion += 1 } }
    /// Vergleichsgruppen (Original + Versionen/Duplikate) aus allen Vorschlägen des aktuellen Ordners
    var comparisonGroups: [ComparisonGroup] = [] {
        didSet {
            var ids: [String: String] = [:]
            for g in comparisonGroups {
                ids[g.id] = g.id
                for p in g.proposals { ids[resolvedKey(p.path)] = g.id }
            }
            groupIDByKey = ids
            groupsByID = Dictionary(comparisonGroups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            contentVersion += 1
        }
    }
    var groupsByID: [String: ComparisonGroup] = [:]
    /// Pfad (Original oder Vorschlag, `Proposals.key`) -> Gruppen-id
    var groupIDByKey: [String: String] = [:]
    /// Aufgelöster Pfad (`Proposals.key`) -> Set-id im geöffneten Ordner und umgekehrt
    var idByKey: [String: String] = [:]
    var keyByID: [String: String] = [:]
    var proposalsWatcher: DispatchSourceFileSystemObject?
    var activeObserver: Any?

    // Ordner- & Unterordner-Filterung
    public struct ScannedFolder: Identifiable, Hashable, Sendable {
        /// `url.plainPath`
        public let id: String
        public let url: URL
        public let displayName: String
        public let count: Int
        /// Belegter Speicher der Fotos samt Begleitdateien
        public let bytes: Int64
        public let duplicateCount: Int
        /// Jedes Foto darin ist eine Kopie, deren Original in einem anderen Ordner liegt: die Originale, sonst leer.
        /// Nur ein Hinweis - vor dem Löschen vergleicht `openFolderCompare(removing:)` den Inhalt.
        public var originals: [URL] = []
        public var onlyCopies: Bool { !originals.isEmpty }
    }

    /// Ausgewählter Ordner zur gezielten Anzeige (nil = alle im Scan enthaltenen Ordner)
    var selectedFolderURL: URL? = nil {
        didSet {
            if selectedFolderURL != oldValue { updateGreenSession() }
            applyFilters()
        }
    }

    /// Alle im aktuellen Scan vorkommenden Ordner mit Set- und Duplikatzahlen
    var scannedFolders: [ScannedFolder] { cached("folders", contentVersion) { countFolders() } }

    /// Unterordner für die Seitenleiste: Baum, dazu Fotos und Kopien je Ordner
    struct FolderList {
        var tree: FolderTree
        /// Nur Ordner, in denen selbst Fotos liegen
        var byPath: [String: ScannedFolder]
        /// Kopien darin samt Unterordnern
        var copies: [String: Int]
        /// Fotos darin samt Unterordnern, die es mehrfach gibt - egal, wo die anderen Exemplare liegen. So viele zeigt „Nebeneinander“.
        var doubled: [String: Int]
        /// Dasselbe nur für Fotos direkt im Hauptordner
        var doubledInRoot: Int
        /// Alle bzw. mitgenommene Fotos darin samt Unterordnern
        var total: [String: Int]
        var included: [String: Int]
        /// Belegter Speicher aller bzw. der mitgenommenen Fotos darin samt Unterordnern
        var totalBytes: [String: Int64]
        var includedBytes: [String: Int64]
        /// Kleine Ordner sind ganz aufgeklappt, große Archive zeigen zuerst nur die Sessions
        var startsOpen: Bool
    }

    var folderList: FolderList {
        cached("tree", contentVersion) {
            let folders = scannedFolders
            let tree = FolderTree(root: root?.plainPath ?? "/", counts: Dictionary(folders.map { ($0.id, $0.count) }, uniquingKeysWith: +))
            let on = folders.filter { folderChoice.includes($0.id) }
            var paths: [URL: String] = [:]
            let groups = comparisonGroups.map { g in
                Set(([g.original] + g.proposals.map(\.path)).compactMap { p -> String? in
                    guard let dir = librarySet(for: p)?.dir else { return nil }
                    if let known = paths[dir] { return known }
                    paths[dir] = dir.plainPath
                    return paths[dir]
                })
            }
            return FolderList(tree: tree, byPath: Dictionary(folders.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }),
                              copies: FolderTree.withParents(folders.filter { $0.duplicateCount > 0 }.map { ($0.id, $0.duplicateCount) }),
                              doubled: FolderTree.groupsPerFolder(groups), doubledInRoot: groups.count { $0.contains(root?.plainPath ?? "/") },
                              total: FolderTree.withParents(folders.map { ($0.id, $0.count) }), included: FolderTree.withParents(on.map { ($0.id, $0.count) }),
                              totalBytes: FolderTree.withParents(folders.map { ($0.id, $0.bytes) }),
                              includedBytes: FolderTree.withParents(on.map { ($0.id, $0.bytes) }),
                              startsOpen: tree.size <= 25)
        }
    }

    /// Von Hand auf- oder zugeklappte Unterordner (abweichend von `startsOpen`)
    var toggledFolders = Set<String>()

    /// Liegt der Ordner in der Auswahl links? Der Hauptordner meint nur die Fotos direkt darin, andere auch alles darunter.
    /// Merkt sich die Antwort je Ordner - für jedes von 20.000 Fotos einzeln dauerte es zu lange.
    func folderCheck() -> (URL) -> Bool {
        guard let selected = selectedFolderURL?.plainPath else { return { _ in true } }
        let isRoot = selected == root?.plainPath
        var known: [URL: Bool] = [:]
        return { dir in
            if let k = known[dir] { return k }
            let path = dir.plainPath
            let hit = path == selected || (!isRoot && path.hasPrefix(selected + "/"))
            known[dir] = hit
            return hit
        }
    }

    func countFolders() -> [ScannedFolder] {
        guard let root else { return [] }
        let rootStd = root.plainPath
        // Jeden Ordner nur einmal umrechnen, nicht bei jedem Vergleich
        var paths: [URL: String] = [:]
        func path(_ dir: URL) -> String {
            if let p = paths[dir] { return p }
            let p = dir.plainPath
            paths[dir] = p
            return p
        }
        var countsByDir: [URL: StorageTotal] = [:]
        var dupCountsByDir: [URL: Int] = [:]
        var originalsByDir: [URL: [URL]] = [:]

        for s in sets {
            countsByDir[s.dir, default: .init()].add(s)
            // Nur die Kopien zählen - die Originale bleiben ja
            if proposals[s.id]?.kind == .duplicate {
                dupCountsByDir[s.dir, default: 0] += 1
                if let o = proposals[s.id]?.original.map({ URL(filePlain: $0) }), !o.plainPath.hasPrefix(path(s.dir) + "/") {
                    originalsByDir[s.dir, default: []].append(o)
                }
            }
        }
        for s in excludedSets { countsByDir[s.dir, default: .init()].add(s) }

        let sortedDirs = countsByDir.keys.map { (dir: $0, path: path($0)) }.sorted { a, b in
            if a.path == rootStd { return b.path != rootStd }
            if b.path == rootStd { return false }
            return a.path.localizedStandardCompare(b.path) == .orderedAscending
        }

        return sortedDirs.map { dir, dirStd in
            let name: String
            if dirStd == rootStd {
                name = String(localized: "\(Self.folderName(root)) (Hauptordner)")
            } else if dirStd.hasPrefix(rootStd + "/") {
                name = dirStd.dropFirst(rootStd.count + 1).split(separator: "/").map { Self.folderName(String($0)) }.joined(separator: "/")
            } else {
                name = dir.lastPathComponent
            }
            return ScannedFolder(
                id: dirStd,
                url: dir,
                displayName: name,
                count: countsByDir[dir]?.count ?? 0,
                bytes: countsByDir[dir]?.bytes ?? 0,
                duplicateCount: dupCountsByDir[dir] ?? 0,
                originals: dirStd != rootStd && originalsByDir[dir]?.count == countsByDir[dir]?.count ? originalsByDir[dir] ?? [] : []
            )
        }
    }

    // Filter
    var onlyProposals = false { didSet { applyFilters() } }
    var onlyDuplicates = false { didSet { applyFilters() } }
    /// Nur grün markierte Fotos
    var greenOnly = false {
        didSet {
            completeColorsIfNeeded()
            applyFilters()
        }
    }
    /// Nur Fotos aus den Papierkörben der Sessions (`SessionTrash`)
    var trashOnly = false { didSet { applyFilters() } }
    /// Papierkörbe im geöffneten Ordner, in denen noch Fotos liegen
    /// Nur TIFF und DNG aus Bearbeitungsschritten, deren RAW noch da ist (`WorkFile`), nil = Filter aus
    enum WorkFileFilter { case all, single, composite }
    var workFileFilter: WorkFileFilter? { didSet { applyFilters() } }
    /// Die Zuordnung hängt nur an den Namen. Ob das RAW bleibt, fragt `workFileSource` bei jedem Mal neu.
    var workFiles: [String: WorkFile] {
        // Liest `contentVersion` nur, damit die Oberfläche Änderungen bemerkt
        _ = contentVersion
        return cached("workFiles", setsVersion) { WorkFile.all(in: sets) }
    }
    func workFileSource(_ id: String) -> PhotoSet? { workFiles[id]?.source { self.loaded($0) } }
    var sessionTrashes: [SessionTrash] { cached("trashes", contentVersion) { SessionTrash.all(in: sets) } }
    /// Netzlaufwerk: Farben werden gerade nachgelesen
    var isCompletingColors = false

    // Grüne Auswahl als Session kopieren (SessionCopy)
    /// Session zum geöffneten bzw. in der Seitenleiste gewählten Ordner, aus der sich eine Auswahl kopieren lässt.
    /// Gemerkt, weil dafür Ordner abgefragt werden (Menü und Seitenleiste fragen ständig).
    var greenSession: URL?
    /// Schon vorhandene grüne Auswahlen dieser Session
    var greenSelections: [URL] = []
    /// Geöffneter Ordner ist eine grüne Auswahl: die Session, aus der sie stammt (falls sie darin liegt)
    var greenSourceSession: URL?
    /// Offener Dialog, nil = geschlossen. Solange er offen ist, darf die App nichts bewerten, löschen oder wechseln.
    var sessionCopy: SessionCopyModel?
    var mediaKindFilter: MediaKindFilter = .all {
        didSet {
            analyzeScreenshotsIfNeeded()
            applyFilters()
        }
    }
    var isScanningSnoopy = false
    var snoopyCache: [String: Bool] = [:]
    /// Screenshot-Erkennung (liest Metadaten jeder Bilddatei - auf dem NAS teuer): nur, wenn ein
    /// Aufnahmeart-Filter sie braucht, im Hintergrund; bleibt über Neu-Einlesen hinweg erhalten.
    var screenshotCache: [String: Bool] = [:] { didSet { screenshotVersion += 1 } }
    var screenshotVersion = 0
    var isAnalyzingScreenshots = false
    var screenshotProgress = (done: 0, total: 0)
    var enabledTypes: Set<String> = [] { didSet { applyFilters() } }
    var minMB: Double? { didSet { applyFilters() } }
    var maxMB: Double? { didSet { applyFilters() } }
    var ratingFilter: RatingFilter = .all { didSet { applyFilters() } }
    var nameFilter = "" { didSet { applyFilters() } }
    var sortField: SortField = UserDefaults.standard.string(forKey: "sortField").flatMap(SortField.init) ?? .name {
        didSet { UserDefaults.standard.set(sortField.rawValue, forKey: "sortField"); applyFilters() }
    }
    var sortDescending: Bool = UserDefaults.standard.bool(forKey: "sortDescending") {
        didSet { UserDefaults.standard.set(sortDescending, forKey: "sortDescending"); applyFilters() }
    }

    // Ansicht
    var viewMode: ViewMode = .grid {
        didSet {
            guard viewMode != oldValue else { return }
            showOverview = false
            if viewMode == .grid { dropPairGuests() }
        }
    }

    // Startseite „Platz schaffen“
    var showOverview = false {
        didSet {
            guard showOverview, !oldValue else { return }
            loupeOpen = false
            comparisonID = nil
            // Die Übersicht zählt den ganzen Ordner - stehen gebliebene Filter würden etwas anderes behaupten
            let wasSettingUp = settingUp
            settingUp = true
            filterOnce {
                resetFilters()
                restoreSort()
            }
            settingUp = wasSettingUp
            analyzeScreenshotsIfNeeded()
        }
    }
    /// Ordner liegt nicht auf einem Netzlaufwerk
    var rootIsLocal = true
    /// Auf dem Netzlaufwerk ist die Screenshot-Suche langsam und läuft in der Übersicht nur auf Wunsch
    var screenshotsRequested = false { didSet { analyzeScreenshotsIfNeeded() } }
    /// Filter werden gerade von der App gesetzt (Einlesen) - dann bleibt die Übersicht offen
    @ObservationIgnored var settingUp = false
    @ObservationIgnored var lastFilter: FilterState?
    @ObservationIgnored var filterBatch = Batch()
    @ObservationIgnored var sortBeforeTopic: (SortField, Bool)?

    struct FilterState: Equatable {
        /// Nur Vorschläge, nur Kopien, nur Grüne, nur Papierkörbe
        let flags: [Bool], folder: URL?, name: String, rating: RatingFilter, sizes: [Double?], kind: MediaKindFilter, types: Set<String>
    }

    /// Umschalter in der Werkzeugleiste
    enum Page: Hashable { case overview, grid, pairs }
    var page: Page {
        get { showOverview ? .overview : (viewMode == .grid ? .grid : .pairs) }
        set {
            if newValue != .overview { viewMode = newValue == .grid ? .grid : .pairs }
            showOverview = newValue == .overview
        }
    }

    /// Spielt in der Großansicht gerade ein Video
    var playing = false

    /// Aufräum-Themen: Kacheln der Startseite und Zeilen der Seitenleiste
    enum Topic: Hashable { case largeVideos, videos, copies, proposals, screenshots, green, sessionTrash, workFiles, rejected, everything }

    var overview: SpaceOverview {
        // Alle Zähler steigen nur - ihre Summe ist nach jeder Änderung neu
        cached("overview", contentVersion + ratingVersion + screenshotVersion) {
            SpaceOverview(sets: sets, copyIDs: Set(proposals.filter { $0.value.kind == .duplicate }.keys),
                          screenshotIDs: Set(screenshotCache.filter(\.value).keys))
        }
    }

    /// Öffnet die zum Thema passende Ansicht, beim Aufräumen das Größte zuerst. Ein gewählter Unterordner bleibt gewählt -
    /// außer von „Platz schaffen“ aus, denn dort gelten die Zahlen für alle Ordner.
    func show(_ topic: Topic) { show { setFilters(for: topic) } pairs: { topic == .copies || topic == .proposals } }

    /// Papierkörbe der Sessions, nil = alle. Ein anderer gewählter Unterordner gilt hier nicht: Man will alle finden.
    func showSessionTrash(_ folder: URL?) {
        show {
            setFilters(for: .sessionTrash)
            selectedFolderURL = folder
        } pairs: { false }
    }

    func showWorkFiles(_ filter: WorkFileFilter) {
        show {
            setFilters(for: .workFiles)
            workFileFilter = filter
        } pairs: { false }
    }

    private func show(_ filters: () -> Void, pairs: () -> Bool) {
        filterOnce(filters)
        viewMode = pairs() ? .pairs : .grid
        showOverview = false
        cursor = visible.first?.id
        selection = cursor.map { [$0] } ?? []
        ensurePairCursor()
    }

    private func setFilters(for topic: Topic) {
        resetFilters(keepFolder: !showOverview)
        if topic == .everything || topic == .green {
            restoreSort()
        } else {
            if sortBeforeTopic == nil { sortBeforeTopic = (sortField, sortDescending) }
            sortField = .size
            sortDescending = true
        }
        switch topic {
        case .largeVideos:
            mediaKindFilter = .videosOnly
            minMB = SpaceOverview.largeVideoMB
        case .videos: mediaKindFilter = .videosOnly
        case .copies: onlyDuplicates = true
        case .proposals: onlyProposals = true
        case .screenshots: mediaKindFilter = .screenshotsOnly
        case .green: greenOnly = true
        case .sessionTrash: trashOnly = true
        case .workFiles: workFileFilter = .all
        case .rejected: ratingFilter = .stars(1)
        case .everything: break
        }
    }

    /// Thema, zu dem die Filter gerade genau passen (für die Markierung in der Seitenleiste), nil = eigene Filterung.
    /// Name und Unterordner zählen nicht mit.
    var activeTopic: Topic? {
        guard !showOverview, maxMB == nil, Set(availableTypes.map(\.ext)).isSubset(of: enabledTypes) else { return nil }
        var found: [Topic] = []
        if onlyDuplicates { found.append(.copies) }
        if onlyProposals { found.append(.proposals) }
        if greenOnly { found.append(.green) }
        if trashOnly { found.append(.sessionTrash) }
        if workFileFilter != nil { found.append(.workFiles) }
        switch ratingFilter {
        case .all: break
        case .stars(1): found.append(.rejected)
        default: return nil
        }
        switch mediaKindFilter {
        case .all: break
        case .videosOnly: found.append(minMB == SpaceOverview.largeVideoMB ? .largeVideos : .videos)
        case .screenshotsOnly: found.append(.screenshots)
        default: return nil
        }
        if minMB != nil, found != [.largeVideos] { return nil }
        guard found.count <= 1 else { return nil }
        return found.first ?? .everything
    }

    /// Wie viele Filter aus dem Filter-Knopf wirken (Aufnahmeart, Bewertung, Größe, Dateitypen)
    var activeFilterCount: Int {
        [mediaKindFilter != .all, ratingFilter != .all, minMB != nil || maxMB != nil,
         !Set(availableTypes.map(\.ext)).isSubset(of: enabledTypes)].filter { $0 }.count
    }

    /// Zahlen der Seitenleiste. `copies` und `proposals` zählen auch, was anderswo liegt, aber hier sein Gegenstück hat -
    /// so zeigt es auch die Ansicht.
    struct TopicCounts { var all = 0, copies = 0, proposals = 0, videos = 0, screenshots = 0, green = 0, rejected = 0
        var workSingle = StorageTotal(), workComposite = StorageTotal()
    }

    /// Ordner, für den die Zahlen gelten; „Platz schaffen“ zählt immer alles
    var countedFolder: URL? { showOverview ? nil : selectedFolderURL }

    /// Im ganzen geöffneten Ordner
    var allTopicCounts: TopicCounts {
        cached("topicsAll", contentVersion + ratingVersion + screenshotVersion) { countTopics("All") { _ in true } }
    }

    /// Im gewählten Unterordner: dieselben Zahlen wie die Ansicht, die `show(_:)` öffnet
    var topicCounts: TopicCounts {
        guard countedFolder != nil else { return allTopicCounts }
        return cached("topics", contentVersion + ratingVersion + screenshotVersion) { countTopics("", folderCheck()) }
    }

    private func countTopics(_ name: String, _ inFolder: (URL) -> Bool) -> TopicCounts {
        // Das Teure hängt nicht an den Sternen: beim Bewerten nicht jedes Mal neu
        var c = cached("topicCopies\(name)", contentVersion) { countCopies(inFolder) }
        for (id, w) in workFiles {
            guard let s = loaded(id), inFolder(s.dir), workFileSource(id) != nil else { continue }
            if w.isComposite { c.workComposite.add(s) } else { c.workSingle.add(s) }
        }
        for s in sets where inFolder(s.dir) {
            c.all += 1
            if s.isVideo || s.hasCompanionVideo { c.videos += 1 }
            if screenshotCache[s.id] == true { c.screenshots += 1 }
            if s.isGreen { c.green += 1 }
            if s.rating == 1 { c.rejected += 1 }
        }
        return c
    }

    private func countCopies(_ inFolder: (URL) -> Bool) -> TopicCounts {
        var c = TopicCounts(), groups = Set<String>()
        for s in sets where inFolder(s.dir) {
            if let g = comparisonGroup(for: s) { groups.insert(g.id) }
        }
        for (id, p) in proposals {
            guard let s = loaded(id), inFolder(s.dir) || comparisonGroup(for: s).map({ groups.contains($0.id) }) == true else { continue }
            c.proposals += 1
            if p.kind == .duplicate { c.copies += 1 }
        }
        return c
    }

    /// Sortierung von vor dem Thema - außer man hat sie inzwischen selbst geändert
    func restoreSort() {
        defer { sortBeforeTopic = nil }
        guard let old = sortBeforeTopic, sortField == .size, sortDescending else { return }
        (sortField, sortDescending) = old
    }
    var thumbSize: Double = UserDefaults.standard.object(forKey: "thumbSize") as? Double ?? 200 {
        didSet { UserDefaults.standard.set(thumbSize, forKey: "thumbSize") }
    }
    var autoAdvance = true
    var selection: Set<String> = []
    var cursor: String? { didSet { if cursor != oldValue { playing = false; readAhead() } } }
    var loupeOpen = false { didSet { playing = false; if loupeOpen != oldValue { preloadLoupe() } } }
    /// Vorgeladene Bilder der Großansicht, die noch unterwegs sind
    @ObservationIgnored var loupePreloads: [URL: Task<Void, Never>] = [:]
    /// Zoom der Großansicht (Tasten + und − kommen aus `PhotoGrid`)
    let loupeZoom = ImageZoom()
    /// Geöffnete Vergleichsansicht (id = Schlüssel des Originals), nil = geschlossen
    var comparisonID: String? {
        didSet {
            guard let id = comparisonID else { comparisonQueue = []; return }
            // Beim Öffnen festhalten, was durchgeblättert wird: nur die Paare der aktuellen Ansicht, in deren
            // Reihenfolge. So bleibt „2 von 5“ stehen, auch wenn erledigte Paare verschwinden.
            if oldValue == nil { comparisonQueue = visibleComparisonGroups.map(\.id) }
            if !comparisonQueue.contains(id) { comparisonQueue.append(id) }
        }
    }
    var comparisonQueue: [String] = []

    /// „Zwei Ordner vergleichen“, nil = geschlossen
    var folderCompare: FolderCompareModel?
    /// „Gleiches Foto, andere Qualität“ im geöffneten Ordner: Suche und Ergebnis, nil = noch nicht gesucht
    var quality: QualityModel?
    /// Ansicht dazu ist offen
    var qualityOpen = false
    /// Ein eigenes Werkzeug verdeckt die Fotoansicht - deren Tasten und Menüs dürfen dann nicht wirken
    var toolOpen: Bool { folderCompare != nil || qualityOpen || seriesOpen || orphanSheet }

    /// „Verwaiste Begleitdateien“
    let orphans = OrphanModel()
    var orphanSheet = false

    /// „Serienaufnahmen“ im geöffneten Ordner; `seriesOpen` = Ansicht dazu ist offen
    let series = SeriesModel()
    var seriesOpen = false

    func searchQuality() {
        guard !isScanning, !isBusy, !rootIsGreenSelection, sessionCopy == nil, !refusesOffline(), !refusesUnread() else { return }
        let model = quality ?? QualityModel()
        quality = model
        // Byte-gleiche Kopien stehen schon unter „Doppelte Fotos“
        model.start(lib: self, skip: Set(proposals.filter { $0.value.kind == .duplicate }.keys))
    }

    func openQuality() {
        guard let quality, quality.result != nil, folderCompare == nil, sessionCopy == nil, !isBusy, !refusesUnread() else { return }
        loupeOpen = false
        comparisonID = nil
        deleteSummary = nil
        quality.sync(with: sets)
        quality.notice = nil
        qualityOpen = true
    }

    /// Zuletzt gelöschte Sets - der Ordnervergleich nimmt sie aus seinen Listen
    var lastDeleted = Set<String>()
    var deleteCounter = 0

    // Dialoge
    var deletePlan: DeletePlan?
    var pipelineStep: PipelineStep?
    /// Info-Fenster über Werkzeugen und für Fotos außerhalb der Ansicht; sonst zeigt die Info-Spalte das gewählte Foto
    var inspectingSet: PhotoSet?
    /// Info-Spalte rechts neben den Fotos (⌘I), läuft beim Blättern mit
    var infoPanelOpen = false
    var errorMessage: String?
    var notice: String?
    var deleteSummary: DeleteSummary?

    /// Mediatheken der Apple-Fotos-App direkt im geöffneten Ordner (werden nie durchsucht)
    var photosLibraries: [URL] = []
    /// Geöffneter Ordner liegt in einer Cloud
    var rootCloud: CloudStorage?

    // Rückgängig
    var undoStack: [UndoStep] = []
    @ObservationIgnored var openStep: UndoStep?
    @ObservationIgnored var isUndoing = false
    /// Rückgängig gemachte Schritte für „Wiederholen“ (⇧⌘Z) - eine neue Aktion leert sie
    var redoStack: [UndoStep] = []
    @ObservationIgnored var isRedoing = false
    /// Zählt jedes Rückgängig - die Vergleichsansicht liest ihre Spalten dann neu
    var undoCounter = 0

    init() {
        #if canImport(FotoSichtungErweiterungen)
        // Eigene Fassung: Anbindungen an weitere Programme eintragen, bevor irgendetwas eingelesen wird
        FotoSichtungErweiterungen.einrichten()
        #endif
        loadProposals(refilter: false)
        startWatchingProposals()
        startWatchingDrives()
        if let path = UserDefaults.standard.string(forKey: "root"),
           FileManager.default.fileExists(atPath: path) || Self.offlineStore.entry(for: URL(fileURLWithPath: path)) != nil {
            open(URL(fileURLWithPath: path))
        }
    }

    /// Zuletzt gesehener Stand je Datei - wurde sie ersetzt oder neu exportiert, gelten alte Vorschaubilder nicht mehr
    @ObservationIgnored var imageStamps: [String: ImageStamp] = [:]

    /// Gespeicherte Fassung des geöffneten Ordners (`Library+Offline`), nil = nicht gespeichert
    @ObservationIgnored var offline: OfflineState?
    /// Gespeicherter Stand, der gerade ohne Laufwerk zu sehen ist (`isOffline`); nil = die echten Dateien
    var offlineSince: Date? { didSet { DragOut.shared.allowed = offlineSince == nil } }
    var offlineEntry: OfflineStore.Entry?
    var offlineConnection = OfflineStore.Connection.connected
    var offlineProgress: PreviewStore.Progress?
    /// Geschätzte Restzeit in Sekunden, nil = noch unklar
    var offlineRemaining: TimeInterval?
    @ObservationIgnored var offlinePace = Pace()
    var offlineResult: PreviewStore.Result?
    var offlineFolders: [OfflineFolder] = []
    var offlineSheet = false
    /// Übersicht „Offline-Daten verwalten“
    var offlineManager = false
    /// Ohne Laufwerk vorgemerkt, noch nicht übertragen (`Library+Markierungen`)
    var offlineMarks: OfflineMarks = [:]
    var offlineMarksDamaged = false
    var marksReview: OfflineMarksCheck?
    /// Noch nicht gespeichert je Eintrag; innen nil = der aktuelle Stand
    @ObservationIgnored var unsavedMarks: [String: OfflineMarks?] = [:]
    @ObservationIgnored var marksSaver: Task<Void, Never>?
    /// „Später“ gewählt: in dieser Sitzung nicht noch einmal von selbst fragen
    @ObservationIgnored var postponedMarks: Set<String> = []
    /// Fortschritt in Prozent, während die Daten an einen anderen Ort kopiert werden
    var offlineMoving: Int?
    /// Liegt auf einem anderen Laufwerk als der Benutzerordner - nur dann lohnt sich das Speichern. Beim Einlesen ermittelt.
    var rootIsExternal = false
    /// Beim letzten Einlesen fehlte ein Teil (Netz unterbrochen, Laufwerk weg)
    var partlyUnreadable = false
    @ObservationIgnored var offlineWanted: OfflineStore.Entry?
    @ObservationIgnored var storedCopies: [DuplicateDetector.DuplicateMatch] = []
    @ObservationIgnored var driveObservers: [Any] = []
    @ObservationIgnored var offlineTask: Task<Void, Never>?
    @ObservationIgnored var offlineSave: Task<Void, Never>?

    struct ImageStamp: Equatable { let modified: Date, size: Int64 }
}
