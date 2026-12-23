import Foundation
import Testing
@testable import FotoSichtungCore

/// Dummy-Dateien in einem Temp-Ordner, danach gelöscht
private func withFiles<T>(_ files: [String: Data], _ body: (URL) throws -> T) throws -> T {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("Umbenannt-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: base) }
    for (path, data) in files {
        let u = base.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: u)
    }
    return try body(base)
}

private func pairs(_ base: URL, anyName: Bool = true) -> Set<String> {
    Set(DuplicateDetector.findCopies(in: Scanner.scan(root: base, recursive: true), anyName: anyName).map {
        "\($0.duplicate.dir.lastPathComponent)/\($0.duplicate.stem)<\($0.original.dir.lastPathComponent)/\($0.original.stem)"
    })
}

private func d(_ s: String) -> Data { Data(s.utf8) }

@Test func renamedCopiesPreferSession() throws {
    try withFiles(["K/DSC_1.NEF": d("eins"), "K/DSC_2.NEF": d("zwei"),
                   "Lange_Session_2026/Capture/Fokus_0009.NEF": d("eins"), "Lange_Session_2026/Capture/Fokus_0010.NEF": d("zwei"),
                   "K/DSC_3.NEF": d("drei")]) { base in
        // Gleich große, aber verschiedene Fotos sind keine Kopien; das Original ist das in der Session
        #expect(pairs(base) == ["K/DSC_1<Capture/Fokus_0009", "K/DSC_2<Capture/Fokus_0010"])
        #expect(pairs(base, anyName: false).isEmpty)
    }
}

@Test func renamedCopiesNeedEveryFileAndSkipGreenAndTrash() throws {
    try withFiles([
        // Eines hat zusätzlich das RAW: dieses Set ist nie eine Kopie (das einzelne JPG wird vorsichtshalber nicht gemeldet)
        "a/x.jpg": d("jpg1"), "b/y.jpg": d("jpg1"), "b/y.NEF": d("raw-1"),
        // Beide haben etwas Eigenes -> keine Kopie
        "a/m.jpg": d("jpg-22"), "a/m.NEF": d("raw-m-m"), "b/n.jpg": d("jpg-22"), "b/n.NEF": d("raw-n-nn"),
        // Gewollte Kopie in der grünen Auswahl
        "S/Capture/g.jpg": d("gruen..."), "S/_Gruen_Auswahl/S_Gruen/Capture/h.jpg": d("gruen..."),
        // Im Trash nie das Original
        "S/Trash/t.jpg": d("trash......"), "lang/lang/u.jpg": d("trash......"),
    ]) { base in
        #expect(pairs(base) == ["Trash/t<lang/u"])
    }
}

@Test func renamedCopiesLargeFilesDifferingInTheMiddle() throws {
    let big = Data(repeating: 1, count: 5 << 20)
    var changed = big
    changed[(5 << 20) / 2 + 100] = 9
    try withFiles(["a/eins.jpg": big, "a/zwei.jpg": changed, "a/drei.jpg": big]) { base in
        #expect(pairs(base) == ["a/eins<a/drei"] || pairs(base) == ["a/drei<a/eins"])
    }
}

@Test func renamedCopiesJoinNamedGroups() throws {
    try withFiles(["a/IMG_1.jpg": d("gleich"), "a/IMG_1 2.jpg": d("gleich"), "a/Strand am Abend.jpg": d("gleich")]) { base in
        // Ein gemeinsames Original statt zwei Gruppen
        #expect(pairs(base) == ["a/IMG_1 2<a/IMG_1", "a/Strand am Abend<a/IMG_1"])
    }
}

@Test func renamedCopiesStopWhenCancelled() async throws {
    let sets = try withFiles(["a/x.jpg": d("gleich"), "a/y.jpg": d("gleich")]) { Scanner.scan(root: $0, recursive: true) }
    let task = Task.detached { () -> Int in
        while !Task.isCancelled { await Task.yield() }
        return DuplicateDetector.findCopies(in: sets, anyName: true).count
    }
    task.cancel()
    #expect(await task.value == 0)
}

/// Viele Gruppen laufen gleichzeitig: Es darf keine fehlen und die Reihenfolge bleibt gleich
@Test func manyCopiesAreFoundInParallel() throws {
    var files: [String: Data] = [:]
    for i in 0..<300 {
        files["a/IMG_\(i).jpg"] = d("foto \(i)")
        // Jedes dritte ist nur gleich groß, aber ein anderes Foto
        files["b/IMG_\(i) 2.jpg"] = d(i % 3 == 0 ? "bild \(i)" : "foto \(i)")
    }
    try withFiles(files) { base in
        let sets = Scanner.scan(root: base, recursive: true)
        var steps: [Int] = []
        let found = DuplicateDetector.findCopies(in: sets) { p in
            #expect(p.isComparing && p.total == 600)
            steps.append(p.done)
        }
        #expect(Set(found.map(\.duplicate.stem)) == Set((0..<300).filter { $0 % 3 != 0 }.map { "IMG_\($0) 2" }))
        #expect(found.allSatisfy { $0.original.stem + " 2" == $0.duplicate.stem })
        #expect(found == DuplicateDetector.findCopies(in: sets.shuffled()))
        #expect(steps == steps.sorted() && steps.first == 0 && steps.last == 600)
        // Mit beliebigem Namen meldet auch der zweite Teil seinen Stand, sonst bliebe der Balken voll stehen
        var both: [CopyProgress] = []
        _ = DuplicateDetector.findCopies(in: sets, anyName: true) { both.append($0) }
        #expect(both.contains { !$0.isComparing })
        #expect(both.filter(\.isComparing).map(\.done).first == 0 && both.last?.isComparing == true)
        #expect(both.last?.done == both.last?.total && (both.last?.total ?? 0) >= 600)
        #expect(pairs(base) == pairs(base, anyName: false))
    }
}

/// Zum Löschen vorgesehene Fotos, solange die Suche noch läuft: nur ihre Verwandten prüfen
@Test func relativesShareTheName() throws {
    try withFiles(["a/IMG_1.jpg": d("x"), "b/IMG_1 2.jpg": d("x"), "b/20250503_232705_IMG_1.jpg": d("x"), "b/IMG_2.jpg": d("x")]) { base in
        let sets = Scanner.scan(root: base, recursive: true)
        let one = sets.filter { $0.stem == "IMG_1 2" }
        #expect(Set(DuplicateDetector.relatives(of: one, in: sets).map(\.stem)) == ["IMG_1", "IMG_1 2", "20250503_232705_IMG_1"])
    }
}

/// Muss genau dasselbe liefern wie `key` je Foto, auch hinter einem verlinkten Ordner
@Test func keysOfManyMatchSingleKeys() throws {
    try withFiles(["echt/a/IMG_1.jpg": d("x"), "echt/a/IMG_2.jpg": d("y"), "echt/Ä b/IMG_3.jpg": d("z")]) { base in
        let link = base.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: base.appendingPathComponent("echt"))
        for root in [base.appendingPathComponent("echt"), link] {
            let sets = Scanner.scanDirectory(root.appendingPathComponent("a")) + Scanner.scanDirectory(root.appendingPathComponent("Ä b"))
            #expect(sets.count == 3)
            let keys = Proposals.keys(of: sets)
            for s in sets { #expect(keys[s.id] == Proposals.key(s.primary.path)) }
        }
    }
}
