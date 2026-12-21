import Foundation

/// Findet ein Set in einer Liste über seine Id, ohne die ganze Liste zu durchsuchen - sonst friert das Bewerten
/// vieler Fotos in großen Ordnern die App ein. Nach dem Einfügen, Entfernen oder Umsortieren neu anlegen;
/// geänderte Bewertungen stören nicht.
public struct SetIndex: Sendable {
    private var positions: [String: Int]

    public init(_ sets: [PhotoSet] = []) {
        positions = Dictionary(sets.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public func position(of id: String, in sets: [PhotoSet]) -> Int? {
        guard let i = positions[id], sets.indices.contains(i), sets[i].id == id else { return nil }
        return i
    }
}
