import Foundation

/// Warteschlange für Vorschaubilder: Schnelles zuerst, von den großen Brocken nur wenige zugleich. Gibt man macOS alle Fotos der
/// Ansicht auf einmal, stehen auf einer langsamen Platte auch die kleinen minutenlang hinter TIFs mit mehreren 100 MB an.
public actor SmallFirst {
    /// Ab so vielen zu lesenden Bytes gilt eine Datei als groß
    public static let heavyBytes: Int64 = 25_000_000

    private struct Waiter {
        let id: Int, cost: Int64
        let resume: CheckedContinuation<Bool, Never>
    }

    private let slots: Int, heavySlots: Int
    private var light: [Waiter] = [], heavy: [Waiter] = []
    private var lightRunning = 0, heavyRunning = 0, nextID = 0

    public init(slots: Int = 8, heavySlots: Int = 2) {
        self.slots = slots
        self.heavySlots = heavySlots
    }

    /// Wie viel für ein kleines Bild etwa zu lesen ist: aus Videos und eingebetteten Vorschauen (`embedded`) wenig, sonst fast alles
    public static func cost(ext: String, size: Int64, embedded: Bool = false) -> Int64 {
        embedded || FileKinds.isVideo(ext) ? min(size, 5_000_000) : size
    }

    /// Wartet, bis die Datei dran ist. false = vorher abgebrochen (weitergescrollt); sonst danach `leave` aufrufen
    public func enter(_ cost: Int64) async -> Bool {
        let id = nextID
        nextID += 1
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                // Ein späterer Abbruch kommt erst nach dem Einreihen an die Reihe
                guard !Task.isCancelled else { c.resume(returning: false); return }
                let w = Waiter(id: id, cost: cost, resume: c)
                if cost < Self.heavyBytes { light.append(w) } else { heavy.insert(w, at: heavy.firstIndex { $0.cost > cost } ?? heavy.count) }
                start()
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    public func leave(_ cost: Int64) {
        if cost < Self.heavyBytes { lightRunning -= 1 } else { heavyRunning -= 1 }
        start()
    }

    var waiting: Int { light.count + heavy.count }

    private func start() {
        while !light.isEmpty, lightRunning + heavyRunning < slots {
            lightRunning += 1
            light.removeFirst().resume.resume(returning: true)
        }
        // Große nur, wenn nichts Kleines ansteht
        while light.isEmpty, !heavy.isEmpty, heavyRunning < heavySlots, lightRunning + heavyRunning < slots {
            heavyRunning += 1
            heavy.removeFirst().resume.resume(returning: true)
        }
    }

    private func cancel(_ id: Int) {
        if let i = light.firstIndex(where: { $0.id == id }) { light.remove(at: i).resume.resume(returning: false) }
        else if let i = heavy.firstIndex(where: { $0.id == id }) { heavy.remove(at: i).resume.resume(returning: false) }
    }
}
