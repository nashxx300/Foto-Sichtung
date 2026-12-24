import Foundation

/// Wo die App ihre eigenen Daten ablegt. Alles, was sie sich merkt, geht über diese beiden Ordner.
enum AppFolders {
    /// Listen und Entscheidungen, die bleiben sollen
    static let support = base(.applicationSupportDirectory)
    /// Zwischenspeicher: darf jederzeit gelöscht werden, dann liest die App neu
    static let caches = base(.cachesDirectory)

    private static func base(_ place: FileManager.SearchPathDirectory) -> URL {
        #if DEBUG
        if let test = testFolder { return test.appendingPathComponent(place == .cachesDirectory ? "Caches" : "Support", isDirectory: true) }
        #endif
        return FileManager.default.urls(for: place, in: .userDomainMask)[0].appendingPathComponent("Foto-Sichtung", isDirectory: true)
    }

    #if DEBUG
    /// Temp-Ordner, wenn gerade die Tests laufen (`swift test` oder Xcode), sonst nil. Wird hier erkannt und nicht von den Tests
    /// gesetzt: Ein vergessener Aufruf schriebe sonst in die echten Daten der App.
    static let testFolder: URL? = {
        guard ["swiftpm-testing-helper", "xctest"].contains(ProcessInfo.processInfo.processName) else { return nil }
        return FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("AppTests-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
    }()
    #endif
}
