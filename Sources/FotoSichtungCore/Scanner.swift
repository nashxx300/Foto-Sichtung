import Foundation

public enum Scanner {
    /// Durchsucht `root` (optional rekursiv) und gruppiert alle Bilddateien zu Sets.
    /// `progress` bekommt die Anzahl fertig gescannter Ordner.
    public static func scan(root: URL, recursive: Bool, progress: (@Sendable (Int) -> Void)? = nil) -> [PhotoSet] {
        let dirs = directories(root: root, recursive: recursive)
        let lock = NSLock()
        var result: [PhotoSet] = []
        var done = 0
        DispatchQueue.concurrentPerform(iterations: dirs.count) { i in
            let sets = scanDirectory(dirs[i])
            lock.lock()
            result += sets
            done += 1
            progress?(done)
            lock.unlock()
        }
        return result
    }

    static func directories(root: URL, recursive: Bool) -> [URL] {
        guard recursive else {
            let fm = FileManager.default
            var dirs = [root]
            for sub in ["Capture", "Selects", "Output", "Trash"] {
                let u = root.appendingPathComponent(sub)
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue {
                    dirs.append(u)
                }
            }
            return dirs
        }
        var dirs = [root]
        let insideReview = root.pathComponents.contains("_Trash_Sichtung")
        // Auch in _Trash_Sichtung lesen: Dorthin spiegelt collect_trash.sh den Trash einer Auswahl, und
        // delete_one_star.sh löscht daraus - was dort wegkommen kann, muss man auch sehen
        let insideGreen = insideReview || FileKinds.isInGreenSelection(root)
        let en = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants])
        while let u = en?.nextObject() as? URL {
            guard (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            let name = u.lastPathComponent
            // _Trash_Sichtung enthält Kopien aus dem Archiv - nur scannen, wenn er selbst gewählt ist
            if FileKinds.skippedDirNames.contains(name)
                || FileKinds.skippedDirExts.contains(u.pathExtension.lowercased())
                || Erweiterungen.weiterePaketendungen.contains(u.pathExtension.lowercased())
                || Erweiterungen.istBegleitordner(u)
                || FileKinds.isCatalogPreviews(u)
                || (name == "_Trash_Sichtung" && !insideReview)
                || (name == FileKinds.greenSelectionName && !insideGreen) {
                en?.skipDescendants()
                continue
            }
            dirs.append(u)
        }
        return dirs
    }

    public static func scanDirectory(_ dir: URL) -> [PhotoSet] {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let items = try? fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) else { return [] }

        var info: [URL: (size: Int64, date: Date)] = [:]
        var imagesByStem: [String: [URL]] = [:]
        var others: [URL] = []
        for u in items {
            guard let v = try? u.resourceValues(forKeys: keys), v.isRegularFile == true else { continue }
            info[u] = (Int64(v.fileSize ?? 0), v.contentModificationDate ?? .distantPast)
            if FileKinds.isMedia(u.pathExtension) {
                imagesByStem[u.deletingPathExtension().lastPathComponent, default: []].append(u)
            } else {
                others.append(u)
            }
        }
        guard !imagesByStem.isEmpty else { return [] }

        var stemByFileName: [String: String] = [:]
        for (stem, urls) in imagesByStem {
            for u in urls { stemByFileName[u.lastPathComponent] = stem }
        }

        // Zuerst nach vollem Bilddateinamen zuordnen (foo.NEF.dop gehört zu foo.NEF, nicht zu
        // foo.NEF.tif), erst dann nach Stem (foo.xmp, foo.ON1)
        var sidecars: [String: [URL]] = [:]
        for u in others {
            let name = u.lastPathComponent
            if let stem = matchingKey(for: name, in: stemByFileName).flatMap({ stemByFileName[$0] })
                ?? matchingKey(for: name, in: imagesByStem) {
                sidecars[stem, default: []].append(u)
            }
        }

        // Dateien in Begleitordnern heißen "<Bilddateiname>.<...>" und gehören zu diesem Bild
        var inFolders: [String: [URL]] = [:]
        for folder in Erweiterungen.begleitordner {
            let sub = dir.appendingPathComponent(folder.name)
            guard fm.fileExists(atPath: sub.path) else { continue }
            let en = fm.enumerator(at: sub, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
            while let u = en?.nextObject() as? URL {
                guard let v = try? u.resourceValues(forKeys: keys), v.isRegularFile == true,
                      let fileName = matchingKey(for: u.lastPathComponent, in: stemByFileName),
                      let stem = stemByFileName[fileName] else { continue }
                info[u] = (Int64(v.fileSize ?? 0), v.contentModificationDate ?? .distantPast)
                inFolders[stem, default: []].append(u)
            }
        }

        var sets: [PhotoSet] = imagesByStem.map { stem, urls in
            let images = urls.sorted { a, b in
                let ra = FileKinds.isRaw(a.pathExtension), rb = FileKinds.isRaw(b.pathExtension)
                if ra != rb { return ra }
                let va = FileKinds.isVideo(a.pathExtension), vb = FileKinds.isVideo(b.pathExtension)
                if va != vb { return !va }
                return a.lastPathComponent < b.lastPathComponent
            }
            let side = (sidecars[stem] ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }
            let sub = inFolders[stem] ?? []
            let all = images + side + sub
            return PhotoSet(
                dir: dir, stem: stem, images: images, sidecars: side, subfolderFiles: sub,
                rating: nil,
                primarySize: info[images[0]]?.size ?? 0,
                totalSize: all.reduce(0) { $0 + (info[$1]?.size ?? 0) },
                modified: info[images[0]]?.date ?? .distantPast)
        }

        // Bewertung und Videomerkmale lesen je Set Dateiinhalte - parallel, denn auf dem NAS (SMB)
        // zählt die Wartezeit pro Zugriff, und Handy-Backups haben oft tausende Dateien in einem Ordner
        let isLocal = (try? dir.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal ?? true
        sets.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            DispatchQueue.concurrentPerform(iterations: buf.count) { i in
                // Gibt es eine Sidecar, gilt nur sie (wie für die meisten Fotoprogramme und die Skripte) -
                // die eingebettete Bewertung ist nur Rückfall für Bilder ohne Sidecar
                // Nur in der Cloud liegende Dateien nicht öffnen, sonst lädt macOS sie herunter
                let cloudOnly = base[i].images.contains(where: CloudStorage.isPlaceholder)
                let canOpen = !base[i].isVideo && !cloudOnly
                let side = base[i].xmpSidecar.map { CloudStorage.isPlaceholder($0) ? (nil, nil) : Metadata.fields(xmpFile: $0) }
                let embedded = side == nil && canOpen ? Metadata.embeddedFields(image: base[i].primary) : (nil, nil)
                let raw = side.map(\.0) ?? embedded.0
                base[i].rating = raw == 0 ? nil : raw
                var label = side?.1 ?? embedded.1
                // Eine Sidecar, die nur Sterne enthält (legt die App beim Bewerten an), darf die Farbe im JPG nicht verdecken
                if label == nil, side != nil, canOpen, !FileKinds.isRaw(base[i].primary.pathExtension) {
                    label = Metadata.embeddedFields(image: base[i].primary).label
                }
                var color = ColorMarks(xmp: label.map(ColorMarks.isGreen(label:)))
                for q in Erweiterungen.farbquellen {
                    // Auf dem Netzlaufwerk kostet jede Datei Wartezeit: teure Quellen nur, wenn die XMP nichts sagt
                    if q.spaetAufNetzlaufwerken && !isLocal && label != nil {
                        if q.hatDaten(base[i]) { color.isComplete = false }
                    } else {
                        color.set(q.name, q.gruen(base[i]))
                    }
                }
                base[i].color = color
                if !cloudOnly { base[i].loadVideoTraits() }
            }
        }
        return sets
    }

    /// Liest die Farben nach, die beim Einlesen von Netzlaufwerken ausgelassen wurden - vor dem Filter
    /// „Grün markiert“ im Hintergrund aufrufen. Auf dem Mac ist nichts zu tun (`isComplete`).
    /// Ergebnis: Set-id -> vollständige Farbangaben, nur für die nachgelesenen Sets
    public static func completeColors(_ sets: [PhotoSet]) -> [String: ColorMarks] {
        let todo = sets.filter { !$0.color.isComplete }
        let lock = NSLock()
        var out: [String: ColorMarks] = [:]
        DispatchQueue.concurrentPerform(iterations: todo.count) { i in
            var c = todo[i].color
            for q in Erweiterungen.farbquellen where q.spaetAufNetzlaufwerken { c.set(q.name, q.gruen(todo[i])) }
            c.isComplete = true
            lock.lock(); out[todo[i].id] = c; lock.unlock()
        }
        return out
    }

    /// Set zu einer beliebigen Datei des Sets (Bild, Sidecar oder Datei in einem Begleitordner) - unabhängig vom
    /// geöffneten Ordner. Liegt die Datei in einem Begleitordner, wird auch der Ordner darüber durchsucht
    /// (wie `_find_set` in qwen-harness/photo_tools.py). nil = Datei oder Set fehlt.
    public static func set(containing file: URL) -> PhotoSet? {
        let real = file.resolvingSymlinksInPath().standardizedFileURL
        guard FileManager.default.fileExists(atPath: real.path) else { return nil }
        var candidates = [real.deletingLastPathComponent()]
        let comps = real.pathComponents
        for folder in Erweiterungen.begleitordner {
            if let i = comps.lastIndex(of: folder.name), i > 0 {
                candidates.append(URL(fileURLWithPath: NSString.path(withComponents: Array(comps[..<i]))))
            }
        }
        for dir in candidates {
            for s in scanDirectory(dir)
            where s.allFiles.contains(where: { $0.resolvingSymlinksInPath().standardizedFileURL.path == real.path }) {
                return s
            }
        }
        return nil
    }

    /// Kürzt `name` von hinten Endung für Endung, bis ein Schlüssel aus `dict` passt:
    /// "foo.NEF.dop" -> "foo.NEF" -> "foo".
    static func matchingKey<V>(for name: String, in dict: [String: V]) -> String? {
        var candidate = name
        while let dot = candidate.lastIndex(of: ".") {
            candidate = String(candidate[..<dot])
            if dict[candidate] != nil { return candidate }
        }
        return nil
    }
}
