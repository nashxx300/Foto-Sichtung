import FotoSichtungCore
import SwiftUI

/// Zustand von „Serienaufnahmen“. Woran eine Serie erkannt wird, steht in `BurstSeries`.
@MainActor @Observable
final class SeriesModel {
    private(set) var series: [BurstSeries] = [] { didSet { sortIntoSessions() } }
    /// Serien einer Session (oder eines Ordners), in der Reihenfolge der Aufnahme
    struct Session: Identifiable { let id: String, name: String; var series: [BurstSeries] }
    private(set) var sessions: [Session] = []
    /// Nur diese Session zeigen, nil = alle
    var sessionID: String? { didSet { if sessionID != oldValue { openID = nil } } }
    /// Nur Serien dieser Art zeigen, nil = alle
    var kindFilter: BurstSeries.Kind?
    /// Durchgesehene Serien ausblenden
    var onlyOpen = false
    @ObservationIgnored private var rootPath = "/"
    /// Aufnahmedaten sind gelesen, `series` gilt
    private(set) var searched = false
    private(set) var progress: (done: Int, total: Int)?
    private(set) var problem: String?
    private(set) var cloudOnly = 0
    /// Zählt Änderungen für `Library.cached`
    private(set) var version = 0
    /// Auf dem Netzlaufwerk für diesen Ordner gewünscht - dann auch nach jedem Neu-Einlesen
    @ObservationIgnored var requested = false

    /// Höchstens so viele Sekunden zwischen zwei Fotos einer Serie
    var gap: Double = UserDefaults.standard.object(forKey: "seriesGap") as? Double ?? BurstSeries.defaultGap {
        didSet {
            UserDefaults.standard.set(gap, forKey: "seriesGap")
            if gap != oldValue { regroup() }
        }
    }

    /// Geöffnete Serie, nil = Kacheln
    var openID: String?
    /// Gezeigtes Foto der geöffneten Serie (Id der Auslösung)
    var cursor: String?
    var notice: String?
    private(set) var working = false
    /// „Ganze Serie aussortieren“ fragt nach, weil etwas Markiertes oder Besonderes dabei ist
    var wholeQuestion: WholeQuestion?
    struct WholeQuestion: Equatable { let seriesID: String, count: Int }
    /// Was bleiben soll, je Serie (Ids der Auslösungen) - geschrieben wird erst mit „Rest aussortieren“
    private var marks: [String: Set<String>] = [:]
    /// Von Hand als „kein Stapel“ freigegeben
    private var unlocked = Set<String>()
    /// Was die genauere Prüfung ergeben hat (Serien-Id)
    private var looks: [String: SeriesLook] = [:]
    /// Wie viele Serien gerade noch auf Stapel und Panoramen geprüft werden
    private(set) var lookProgress: (done: Int, total: Int)?
    /// Alles je Geprüfte (`SeriesLook.Job.key`), nil = noch nicht von der Platte geladen
    @ObservationIgnored private var knownLooks: [String: SeriesLook]?
    @ObservationIgnored private var lookTask: Task<Void, Never>?
    /// Ohne Laufwerk gilt nur, was schon bekannt ist
    @ObservationIgnored private var canLook = false
    /// Woran schon gearbeitet wurde (Set-Id -> Grund)
    private var work: [String: String] = [:]
    /// Angesehen und behalten - damit eine Serie nach dem Neustart nicht wieder als offen gilt
    private var decided = SeriesModel.loadDecided()

    @ObservationIgnored private(set) var entries: [String: BurstSeries.Entry] = [:]
    @ObservationIgnored private var sets: [PhotoSet] = []
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    /// Mit „Ganze Serie aussortieren“ bewusst komplett aussortiert (Set-Ids) - nur solche Serien darf „löschen“ hier mitnehmen
    @ObservationIgnored private var rejectedWhole = Set<String>()
    /// Zuletzt erledigte Serie: ⌘Z führt dorthin zurück
    @ObservationIgnored private var last: (id: String, marks: Set<String>)?

    /// Was gerade durchgesehen wird: eine Session oder alles
    var listed: [BurstSeries] {
        let list = inSession
        return kindFilter == nil ? list : list.filter(matches)
    }

    private var inSession: [BurstSeries] { sessions.first { $0.id == sessionID }?.series ?? series }

    /// Passt zum Filter. Die geöffnete Serie bleibt dabei, auch wenn sich ihre Art gerade erst herausstellt - sonst ginge das Blättern nicht weiter
    func matches(_ s: BurstSeries) -> Bool { kindFilter == nil || kind(s) == kindFilter || s.id == openID }

    /// Von Hand freigegeben = eine normale Serie
    func kind(_ s: BurstSeries) -> BurstSeries.Kind { unlocked.contains(s.id) ? .burst : s.kind(looks[s.id]) }

    /// Wie viele Serien jeder Art es in der gewählten Session gibt
    func kindCounts(lib: Library) -> [BurstSeries.Kind: Int] {
        inSession.reduce(into: [:]) { n, s in if !onlyOpen || !isDone(s, lib: lib) { n[kind(s), default: 0] += 1 } }
    }

    private func sortIntoSessions() {
        var order: [String] = [], groups: [String: [BurstSeries]] = [:]
        for s in series {
            let dir = URL(filePlain: s.id).deletingLastPathComponent().pathComponents
            // „…/Session/Capture/24-04-11“ gehört zur Session
            let path = NSString.path(withComponents: Array(dir[..<(dir.lastIndex { ["Capture", "Selects"].contains($0) } ?? dir.count)]))
            if groups[path] == nil { order.append(path) }
            groups[path, default: []].append(s)
        }
        sessions = order.map { path in
            let inside = path.hasPrefix(rootPath + "/") ? String(path.dropFirst(rootPath.count + 1)) : URL(filePlain: path).lastPathComponent
            return Session(id: path, name: inside, series: groups[path] ?? [])
        }
        if let id = sessionID, groups[id] == nil { sessionID = nil }
    }

    /// Vor dem Öffnen: ist links ein Ordner einer Session gewählt, nur deren Serien zeigen
    func preselect(folder: URL?) {
        sessionID = folder.flatMap { session(containing: $0) }?.id
    }

    /// Session, in der dieser Ordner liegt
    func session(containing folder: URL) -> Session? {
        let path = folder.plainPath
        return sessions.first { session in
            let own = URL(filePlain: session.id).plainPath
            return path == own || path.hasPrefix(own + "/")
        }
    }

    var current: BurstSeries? { openID.flatMap { id in series.first { $0.id == id } } }

    // MARK: Suchen

    func start(lib: Library) {
        cancel()
        problem = nil
        let mine = generation
        sets = lib.sets
        let snapshot = sets, inMemory = entries
        // Set-Ids sind Pfade wie beim Einlesen, also mit dem Hauptordner so, wie er geöffnet wurde
        rootPath = lib.root?.path ?? "/"
        canLook = true
        progress = (0, 0)
        // Nur die Hälfte der Kerne: es läuft nebenbei. Auf dem Netzlaufwerk wartet man nur auf das Lesen
        let parallel = lib.rootIsLocal ? max(ProcessInfo.processInfo.activeProcessorCount / 2, 2) : 4
        task = Task {
            do {
                let stored = inMemory.isEmpty ? await Task.detached { Self.store.load() }.value : [:]
                let known = inMemory.isEmpty ? stored : inMemory
                guard generation == mine else { return }
                let r = try await BurstSeries.read(snapshot, known: known, parallel: parallel) { done, total in
                    guard done % 50 == 0 || done == total else { return }
                    Task { @MainActor in if self.generation == mine, self.progress != nil { self.progress = (done, total) } }
                }
                guard generation == mine else { return }
                entries = r.entries
                if r.fresh > 0 {
                    Task.detached(priority: .background) { Self.store.save(r.entries, known: inMemory.isEmpty ? stored : Self.store.load()) }
                }
                cloudOnly = r.cloudOnly
                await group(mine)
                guard generation == mine else { return }
                searched = true
                progress = nil
                lib.saveOfflineList()
                lookCloser()
            } catch {
                guard generation == mine else { return }
                progress = nil
                if !(error is CancellationError) { problem = error.localizedDescription }
            }
        }
    }

    /// Ohne Laufwerk: gruppieren, was die gespeicherte Liste an Aufnahmedaten kennt. Gelesen wird nichts.
    func showStored(_ stored: [String: BurstSeries.Entry], lib: Library) {
        cancel()
        problem = nil
        sets = lib.sets
        entries = stored
        rootPath = lib.root?.path ?? "/"
        searched = !stored.isEmpty
        canLook = false
        let mine = generation
        Task { await group(mine) }
    }

    func cancel() {
        generation += 1
        task?.cancel()
        task = nil
        progress = nil
        lookTask?.cancel()
        lookTask = nil
        lookProgress = nil
    }

    /// Anderer Ordner
    func reset() {
        cancel()
        sessionID = nil
        kindFilter = nil
        onlyOpen = false
        series = []
        looks = [:]
        canLook = false
        searched = false
        requested = false
        problem = nil
        cloudOnly = 0
        openID = nil
        cursor = nil
        notice = nil
        marks = [:]
        unlocked = []
        work = [:]
        entries = [:]
        sets = []
        last = nil
        rejectedWhole = []
        wholeQuestion = nil
        version += 1
    }

    /// Anderer Abstand: nur neu gruppieren, die Aufnahmedaten sind schon da
    private func regroup() {
        guard searched, progress == nil else { return }
        let mine = generation
        Task {
            await group(mine)
            if generation == mine { lookCloser() }
        }
    }

    // MARK: Stapel und Panoramen

    private func jobs(_ list: [BurstSeries]) -> [SeriesLook.Job] {
        let byID = Dictionary(sets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return list.compactMap { SeriesLook.Job($0, sets: byID) }
    }

    /// Schon Bekanntes übernehmen; liest keine Fotos
    private func useKnownLooks() async {
        if knownLooks == nil {
            let stored = await Task.detached { Self.lookStore.load() }.value
            if knownLooks == nil { knownLooks = stored }
        }
        let known = knownLooks ?? [:]
        looks = Dictionary(jobs(series).compactMap { j in known[j.key].map { (j.series.id, $0) } }, uniquingKeysWith: { a, _ in a })
        version += 1
    }

    /// Alle noch nicht geprüften Serien im Hintergrund ansehen
    private func lookCloser() {
        lookTask?.cancel()
        lookProgress = nil
        guard canLook else { return }
        let todo = jobs(series.filter { looks[$0.id] == nil })
        guard !todo.isEmpty else { return }
        lookProgress = (0, todo.count)
        lookTask = Task {
            await SeriesLook.read(todo, parallel: 3) { found in await self.took(found, of: todo) }
            guard !Task.isCancelled else { return }
            lookProgress = nil
            saveLooks()
        }
    }

    private func took(_ found: [String: SeriesLook], of jobs: [SeriesLook.Job]) {
        // Inzwischen anders gruppiert oder anderer Ordner: merken ja, anzeigen nur, was es noch gibt
        knownLooks?.merge(found) { _, new in new }
        guard let p = lookProgress else { return }
        for j in jobs { if let l = found[j.key] { looks[j.series.id] = l } }
        lookProgress = (min(p.done + max(found.count, 1), p.total), p.total)
        version += 1
        if p.done / 500 != (p.done + found.count) / 500 { saveLooks() }
    }

    private func saveLooks() {
        guard let all = knownLooks else { return }
        Task.detached(priority: .background) { Self.lookStore.save(all) }
    }

    /// Vor dem Aussortieren muss feststehen, ob man die Fotos alle zusammen braucht
    private func lookNow(_ s: BurstSeries) async {
        guard canLook, looks[s.id] == nil, let job = jobs([s]).first else { return }
        guard let l = await Task.detached(priority: .userInitiated, operation: { await SeriesLook.read(job) }).value else { return }
        knownLooks?[job.key] = l
        looks[s.id] = l
        version += 1
    }

    private func group(_ mine: Int) async {
        let sets = sets, info = entries.compactMapValues(\.info), gap = gap
        let (found, work) = await Task.detached { () -> ([BurstSeries], [String: String]) in
            let candidates = sets.filter { info[$0.id] != nil }
            let found = BurstSeries.find(in: candidates, info: info, gap: gap, stacks: Deleter.stacks(near: candidates))
            return (found, BurstSeries.work(in: found, sets: Dictionary(candidates.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })))
        }.value
        // Inzwischen anderer Ordner, neu eingelesen oder schon wieder ein anderer Abstand
        guard generation == mine, gap == self.gap else { return }
        series = found
        self.work = work
        await useKnownLooks()
        guard generation == mine, gap == self.gap else { return }
        version += 1
        if openID != nil, current == nil { openID = nil }
        if let c = current, !c.shots.contains(where: { $0.id == cursor }) { cursor = c.shots.first?.id }
    }

    /// Gelöschte Fotos entfernen
    func sync(with lib: Library) {
        sets.removeAll { lib.loaded($0.id) == nil }
        let position = openID.flatMap { id in series.firstIndex { $0.id == id } }
        series = series.compactMap { s in
            var s = s
            let id = s.id
            s.shots = s.shots.compactMap { shot in
                var shot = shot
                shot.ids.removeAll { lib.loaded($0) == nil }
                return shot.ids.isEmpty ? nil : shot
            }
            guard s.shots.count >= BurstSeries.minShots else { return nil }
            if s.id != id { looks[s.id] = looks[id] }
            return s
        }
        version += 1
        if position != nil, current == nil { openID = nil }
    }

    // MARK: Zustand einer Serie

    static func isRejected(_ s: PhotoSet) -> Bool { s.rating == 1 || s.rating == -1 }

    func isRejected(_ shot: BurstSeries.Shot, lib: Library) -> Bool {
        shot.ids.allSatisfy { lib.loaded($0).map(Self.isRejected) ?? true }
    }

    /// Warum ein Foto von selbst bleibt (mehr Sterne als andere der Serie, grün, bearbeitet), sonst nil
    func reasonToKeep(_ shot: BurstSeries.Shot, lowest: Int, lib: Library) -> String? {
        for id in shot.ids {
            guard let s = lib.loaded(id), !Self.isRejected(s) else { continue }
            if BurstSeries.standsOut(s.rating, lowest: lowest) { return String(localized: "mehr Sterne als andere") }
            if s.isGreen { return String(localized: "grün markiert") }
            if let w = work[id] { return w }
        }
        return nil
    }

    /// Wenigste Sterne unter den nicht aussortierten Fotos der Serie
    func lowestRating(_ s: BurstSeries, lib: Library) -> Int {
        s.ids.compactMap(lib.loaded).filter { !Self.isRejected($0) }.map { $0.rating ?? 0 }.min() ?? 0
    }

    func survivors(_ s: BurstSeries, lib: Library) -> [BurstSeries.Shot] { s.shots.filter { !isRejected($0, lib: lib) } }

    /// Alles, was noch da ist, wurde angesehen und behalten
    func isDone(_ s: BurstSeries, lib: Library) -> Bool {
        survivors(s, lib: lib).allSatisfy { $0.ids.contains(where: decided.contains) }
    }

    func lock(_ s: BurstSeries) -> String? { unlocked.contains(s.id) ? nil : s.why(looks[s.id]) }
    func unlock(_ s: BurstSeries) {
        unlocked.insert(s.id)
        version += 1
    }

    private func checkKind(_ s: BurstSeries) async {
        guard canLook, looks[s.id] == nil else { return }
        working = true
        notice = String(localized: "Prüfe noch, ob die Fotos zusammengehören …")
        await lookNow(s)
        working = false
        notice = nil
    }

    private func lockedNotice(_ s: BurstSeries) -> String {
        kind(s) == .panorama ? String(localized: "Gesperrt: Das sind vielleicht Einzelbilder für ein Panorama. Mit „Kein Panorama“ gibst du die Serie frei.")
            : String(localized: "Gesperrt: Das ist vielleicht ein Stapel. Mit „Kein Stapel“ gibst du die Serie frei.")
    }

    func kept(_ s: BurstSeries, lib: Library) -> Set<String> {
        if let m = marks[s.id] { return m }
        let left = survivors(s, lib: lib), lowest = lowestRating(s, lib: lib)
        return Set((isDone(s, lib: lib) ? left : left.filter { reasonToKeep($0, lowest: lowest, lib: lib) != nil }).map(\.id))
    }

    func toggle(_ shot: String, in s: BurstSeries, lib: Library, keep: Bool? = nil) {
        guard !working else { return }
        var m = kept(s, lib: lib)
        if keep ?? !m.contains(shot) { m.insert(shot) } else { m.remove(shot) }
        marks[s.id] = m
        notice = nil
    }

    // MARK: Blättern

    func open(_ s: BurstSeries, lib: Library) {
        notice = nil
        openID = s.id
        cursor = (survivors(s, lib: lib).first ?? s.shots.first)?.id
        Task { await lookNow(s) }
    }

    func step(_ delta: Int) {
        guard let s = current, let i = s.shots.firstIndex(where: { $0.id == cursor }), s.shots.indices.contains(i + delta) else { return }
        cursor = s.shots[i + delta].id
    }

    func neighbour(_ delta: Int) -> BurstSeries? {
        let list = listed
        guard let i = list.firstIndex(where: { $0.id == openID }), list.indices.contains(i + delta) else { return nil }
        return list[i + delta]
    }

    /// Nächste offene Serie nach dieser, sonst die erste offene davor; keine mehr = zurück zu den Kacheln
    private func openNext(after s: BurstSeries, lib: Library) {
        let list = listed
        let i = list.firstIndex { $0.id == s.id } ?? 0
        let order = list.dropFirst(i + 1) + list.prefix(i)
        let text = notice
        if let next = order.first(where: { !isDone($0, lib: lib) }) { open(next, lib: lib) } else { openID = nil }
        notice = text
    }

    // MARK: Entscheiden

    /// Markierte behalten, alle anderen dieser Serie aussortieren
    func rejectRest(lib: Library) async {
        guard !working, let s = current, lib.sessionCopy == nil, !lib.isBusy, !lib.isScanning, !lib.contentPending else { return }
        guard !lib.isOffline || lib.canMark else { notice = lib.offlineHint; return }
        await checkKind(s)
        guard !working, openID == s.id, lib.sessionCopy == nil, !lib.isBusy, !lib.isScanning, !lib.contentPending else { return }
        guard lock(s) == nil else { notice = lockedNotice(s); return }
        let keep = kept(s, lib: lib)
        guard !keep.isEmpty else { notice = String(localized: "Markiere zuerst mit V, was bleiben soll."); return }
        guard keep.count < s.shots.count else { notice = String(localized: "Es sind alle markiert. Sollen alle bleiben, klicke auf „Zusammen behalten“."); return }
        await reject(s, keep: keep, lib: lib)
    }

    /// Was „Ganze Serie aussortieren“ nicht ohne Rückfrage nimmt: zum Behalten Markiertes, mehr Sterne, Grünes, Bearbeitetes
    func special(_ s: BurstSeries, lib: Library) -> [BurstSeries.Shot] {
        let keep = kept(s, lib: lib), lowest = lowestRating(s, lib: lib)
        return survivors(s, lib: lib).filter { keep.contains($0.id) || reasonToKeep($0, lowest: lowest, lib: lib) != nil }
    }

    /// Kein Foto dieser Serie soll bleiben. Ausdrücklicher Wunsch für genau die geöffnete Serie, nie für mehrere.
    func rejectWhole(lib: Library, confirmed: WholeQuestion? = nil) async {
        wholeQuestion = nil
        guard !working, let s = current, lib.sessionCopy == nil, !lib.isBusy, !lib.isScanning, !lib.contentPending else { return }
        guard !lib.isOffline || lib.canMark else { notice = lib.offlineHint; return }
        await checkKind(s)
        guard !working, openID == s.id, lib.sessionCopy == nil, !lib.isBusy, !lib.isScanning, !lib.contentPending else { return }
        guard lock(s) == nil else { notice = lockedNotice(s); return }
        guard !survivors(s, lib: lib).isEmpty else { return }
        let count = special(s, lib: lib).count
        // Die Zustimmung gilt nur für das, wonach gefragt wurde
        let question = WholeQuestion(seriesID: s.id, count: count)
        guard count == 0 || confirmed == question else {
            wholeQuestion = question
            return
        }
        await reject(s, keep: [], lib: lib)
    }

    /// Leeres `keep` = die ganze Serie
    private func reject(_ s: BurstSeries, keep: Set<String>, lib: Library) async {
        let whole = keep.isEmpty
        let before = kept(s, lib: lib)
        working = true
        defer { working = false }
        // Offene Bewertungen abwarten, dann direkt vor dem Aussortieren nachsehen, was wirklich auf der Platte steht
        await lib.ratingsWritten()
        let staying = s.shots.filter { keep.contains($0.id) }.flatMap(\.ids).compactMap(lib.loaded)
        let going = s.shots.filter { !keep.contains($0.id) }.flatMap(\.ids).compactMap(lib.loaded)
        // Ohne Laufwerk nur vormerken: Vor dem Übertragen werden Sterne und Dateien geprüft
        let offline = lib.isOffline
        let (safe, starred) = await Task.detached { () -> (Bool, Set<String>) in
            if offline { return (whole || !staying.isEmpty, []) }
            return (whole || staying.contains { FileManager.default.fileExists(atPath: $0.primary.path) },
             Set(going.filter { (FolderComparison.withFreshRating($0).rating ?? 0) > max($0.rating ?? 0, 1) }.map(\.id)))
        }.value
        guard lib.seriesOpen, openID == s.id, !lib.isScanning, !lib.contentPending else { return }
        guard safe else { notice = String(localized: "Nichts aussortiert: Die Fotos, die bleiben sollen, sind nicht mehr da. Bitte neu einlesen."); return }
        let rejected = going.filter { !starred.contains($0.id) && !Self.isRejected($0) }
        lib.grouped(String(localized: "Serie aussortiert")) {
            for x in staying where Self.isRejected(x) { lib.write(0, to: x.id) }
            for x in rejected { lib.write(1, to: x.id) }
        }
        if whole {
            // Nach ⌘Z gilt die Serie wieder als offen, auch wenn sie vorher schon erledigt war
            decided.subtract(s.ids)
            rejectedWhole.formUnion(s.ids)
        }
        remember(staying.map(\.id))
        last = (s.id, before)
        marks[s.id] = nil
        notice = (whole ? String(localized: "Ganze Serie aussortiert (\(MediaCount.text(rejected))). Rückgängig mit ⌘Z.")
                  : String(localized: "\(MediaCount.text(rejected)) aussortiert, \(keep.count) behalten. Rückgängig mit ⌘Z."))
            + (starred.isEmpty ? "" : " " + String(localized: "\(starred.count) übersprungen, weil sie inzwischen mehr Sterne haben."))
        if starred.isEmpty { openNext(after: s, lib: lib) }
    }

    /// Stapel oder Serie, aus der nichts weg soll
    func keepAll(lib: Library) {
        guard !working, let s = current, lib.sessionCopy == nil else { return }
        guard !lib.isOffline || lib.canMark else { notice = lib.offlineHint; return }
        remember(survivors(s, lib: lib).flatMap(\.ids))
        marks[s.id] = nil
        last = nil
        notice = String(localized: "Serie mit \(s.shots.count) Fotos bleibt zusammen.")
        openNext(after: s, lib: lib)
    }

    /// Erledigte Serie noch einmal ansehen
    func reopen(_ s: BurstSeries, lib: Library) {
        marks[s.id] = kept(s, lib: lib)
        decided.subtract(s.ids)
        saveDecided()
        version += 1
    }

    /// Nach ⌘Z zurück zu der Serie, die es betrifft
    func undone(lib: Library) {
        version += 1
        notice = lib.notice
        guard let l = last, let s = series.first(where: { $0.id == l.id }), !isDone(s, lib: lib) else { return }
        last = nil
        marks[s.id] = l.marks
        open(s, lib: lib)
        notice = lib.notice
    }

    /// Hier aussortiert: Aus derselben Serie bleibt mindestens ein Foto, oder der Nutzer wollte ausdrücklich keines behalten
    func rejected(lib: Library) -> [PhotoSet] {
        series.filter { !survivors($0, lib: lib).isEmpty || $0.ids.allSatisfy(rejectedWhole.contains) }.flatMap(\.ids).compactMap(lib.loaded).filter { $0.rating == 1 }
    }

    // MARK: Merken

    /// Aufnahmedaten: darf jederzeit gelöscht werden, dann liest die App sie neu
    private nonisolated static let store = BurstSeries.Store(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Foto-Sichtung/aufnahmedaten.plist"))

    private nonisolated static let lookStore = SeriesLook.Store(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Foto-Sichtung/serienart.plist"))

    private static let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Foto-Sichtung/serien.json")

    private static func loadDecided() -> Set<String> {
        (try? JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: file))) ?? []
    }

    private func remember(_ ids: [String]) {
        decided.formUnion(ids)
        saveDecided()
        version += 1
    }

    /// Nur eine Merkhilfe: Geht das Speichern schief, gelten die Serien nach dem Neustart wieder als offen
    private func saveDecided() {
        try? FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(decided).write(to: Self.file, options: .atomic)
    }
}

extension Library {
    /// Offene Serien für Kachel und Seitenleiste
    struct SeriesTotal { var series = 0, photos = 0, bytes: Int64 = 0 }

    var openSeries: SeriesTotal {
        cached("series", contentVersion + ratingVersion + series.version) {
            var t = SeriesTotal()
            for s in series.series where !series.isDone(s, lib: self) {
                t.series += 1
                t.photos += s.shots.count
                t.bytes += s.ids.reduce(0) { $0 + (loaded($1)?.totalSize ?? 0) }
            }
            return t
        }
    }

    /// Offene Serien zum gewählten Ordner, wie `openSeriesView` sie zeigt; nil = dort gibt es keine
    var openSeriesInFolder: Int? {
        guard let folder = countedFolder else { return openSeries.series }
        guard let session = series.session(containing: folder) else { return nil }
        return cached("seriesFolder-\(session.id)", contentVersion + ratingVersion + series.version) {
            session.series.filter { !series.isDone($0, lib: self) }.count
        }
    }

    func searchSeries() {
        guard !isScanning, !rootIsGreenSelection, sessionCopy == nil, !refusesOffline(), !refusesUnread() else { return }
        series.requested = true
        series.start(lib: self)
    }

    func openSeriesView() {
        guard series.searched, folderCompare == nil, !qualityOpen, sessionCopy == nil, !isBusy, !refusesUnread() else { return }
        loupeOpen = false
        comparisonID = nil
        deleteSummary = nil
        series.openID = nil
        series.notice = nil
        series.preselect(folder: showOverview ? nil : selectedFolderURL)
        seriesOpen = true
    }
}
