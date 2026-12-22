import Foundation
import Testing
@testable import FotoSichtungCore

private func photo(_ path: String, rating: Int? = nil, green: Bool = false, bytes: Int64 = 1) -> PhotoSet {
    let u = URL(fileURLWithPath: path)
    var s = PhotoSet(dir: u.deletingLastPathComponent(), stem: u.deletingPathExtension().lastPathComponent, images: [u], sidecars: [],
                     rating: rating, primarySize: bytes, totalSize: bytes, modified: .distantPast)
    s.color = ColorMarks(xmp: green ? true : nil)
    return s
}

@Test func sessionTrashesAreGroupedLargestFirst() {
    let sets = [photo("/A/S1/Capture/a.NEF", bytes: 100), photo("/A/S1/Trash/b.NEF", bytes: 2), photo("/A/S1/Trash/Tag 1/c.NEF", bytes: 3),
                photo("/A/2024/S2/Trash/d.NEF", bytes: 9), photo("/A/_Trash_Sichtung/e.NEF"), photo("/A/Trash alt/f.NEF")]
    let all = SessionTrash.all(in: sets)
    #expect(all.map(\.id) == ["/A/2024/S2/Trash", "/A/S1/Trash"])
    #expect(all.map(\.total) == [StorageTotal(count: 1, bytes: 9), StorageTotal(count: 2, bytes: 5)])
    #expect(all.map(\.session.lastPathComponent) == ["S2", "S1"])
    #expect(SessionTrash.folder(of: URL(fileURLWithPath: "/A/S1/Capture")) == nil)
}

@Test func starredAndGreenPhotosStayInSessionTrash() {
    #expect([nil, -1, 0, 1].allSatisfy { !SessionTrash.keeps(photo("/A/Trash/a.NEF", rating: $0)) })
    #expect((2...5).allSatisfy { SessionTrash.keeps(photo("/A/Trash/a.NEF", rating: $0)) })
    #expect(SessionTrash.keeps(photo("/A/Trash/a.NEF", rating: 1, green: true)))
}
