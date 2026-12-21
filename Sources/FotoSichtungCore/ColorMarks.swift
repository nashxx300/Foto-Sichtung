import Foundation

/// Grüne Markierung eines Sets, getrennt nach der Quelle, aus der sie stammt. Die App liest sie nur.
/// `true` = grün, `false` = ausdrücklich keine oder eine andere Farbe, nil = keine Aussage.
public struct ColorMarks: Hashable, Sendable, Codable {
    public struct Aussage: Hashable, Sendable, Codable {
        public let quelle: String
        public let gruen: Bool
    }

    /// `xmp:Label` aus der Sidecar, sonst aus dem Bild selbst
    public var xmp: Bool?
    /// Aussagen der `Erweiterungen.farbquellen`, nur wo es eine gibt
    public private(set) var weitere: [Aussage] = []
    /// false = eine Quelle wurde nicht gelesen (Netzlaufwerk, siehe `Scanner.completeColors`)
    public var isComplete = true

    public init(xmp: Bool? = nil) {
        self.xmp = xmp
    }

    /// Aussage einer weiteren Quelle setzen oder (nil) entfernen
    public mutating func set(_ quelle: String, _ gruen: Bool?) {
        weitere.removeAll { $0.quelle == quelle }
        if let gruen { weitere.append(Aussage(quelle: quelle, gruen: gruen)) }
    }

    public func aussage(_ quelle: String) -> Bool? { weitere.first { $0.quelle == quelle }?.gruen }

    private var statements: [Aussage] { (xmp.map { [Aussage(quelle: "XMP", gruen: $0)] } ?? []) + weitere }

    /// Grün, sobald es eine Quelle sagt
    public var isGreen: Bool { statements.contains(where: \.gruen) }

    /// „Grün in XMP und …, nicht in …“ - nil, wenn sich die Quellen einig sind
    public var conflict: String? {
        let yes = statements.filter(\.gruen).map(\.quelle), no = statements.filter { !$0.gruen }.map(\.quelle)
        guard !yes.isEmpty, !no.isEmpty else { return nil }
        return String(localized: "Grün in \(joinedWithAnd(yes)), nicht in \(joinedWithAnd(no))")
    }

    static func isGreen(label: String) -> Bool {
        ["green", "grün"].contains(label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }
}
