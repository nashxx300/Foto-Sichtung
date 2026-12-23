import Foundation
import Testing
@testable import FotoSichtungCore

@Test func standardKeysAreAllowedAndUnique() {
    let b = KeyBindings()
    for a in ShortcutAction.allCases {
        #expect(b.problem(a.standard, for: a) == nil, "\(a)")
        #expect(KeyStroke(code: a.standard.code) == a.standard)
        #expect(b.action(for: a.standard) == a)
    }
    #expect(b.isStandard && b.saved.isEmpty)
    #expect(ShortcutAction.rejectGroup.standard.label == "⇧X" && ShortcutAction.showInFinder.standard.label == "⇧⌘R" && ShortcutAction.pathBar.standard.label == "⌥⌘P")
}

@Test func assignSwapsInsteadOfLeavingAnActionWithoutKey() {
    var b = KeyBindings()
    #expect(b.problem(KeyStroke("v"), for: .reject) == .taken(.keep))
    let swapped = b.assign(KeyStroke("v"), to: .reject)
    #expect(swapped)
    #expect(b[.reject] == KeyStroke("v") && b[.keep] == KeyStroke("x"))
    #expect(b.action(for: KeyStroke("x")) == .keep)
    #expect(KeyBindings(saved: b.saved) == b)
    // Zurücksetzen tauscht ebenso
    b.reset(.reject)
    #expect(b.isStandard)
    b.assign(KeyStroke("d"), to: .reject)
    #expect(b.saved == ["reject": "d"] && b.action(for: KeyStroke("x")) == nil && !b.isStandard(.reject))
    b.resetAll()
    #expect(b == KeyBindings())
}

@Test func reservedKeysAreRefused() {
    var b = KeyBindings()
    #expect(b.problem(KeyStroke("3"), for: .reject) == .reserved && b.problem(KeyStroke("+"), for: .keep) == .reserved)
    #expect(b.problem(KeyStroke("d", command: true), for: .reject) == .needsPlainKey)
    #expect(b.problem(KeyStroke("g"), for: .grid) == .needsCommand)
    for c in "zqwac" { #expect(b.problem(KeyStroke(c, command: true), for: .grid) == .reserved) }
    let refused = !b.assign(KeyStroke("z", command: true), to: .grid)
    #expect(refused && b.isStandard)
    #expect(b.problem(KeyStroke("7"), for: .reject) == nil && b.problem(KeyStroke("ö"), for: .reject) == nil)
}

@Test func savedKeysSurviveNonsenseAndClashes() {
    let b = KeyBindings(saved: ["reject": "v", "gibtsnicht": "q", "keep": "cmd+z", "grid": "", "pairs": "cmd+g", "loupe": "+"])
    // „v“ gehört weiter zu „Behalten“, dessen eigene Angabe ungültig war
    #expect(b[.reject] == KeyStroke("x") && b[.keep] == KeyStroke("v") && b[.pairs] == KeyStroke("g", command: true))
    #expect(Set(ShortcutAction.allCases.map { b[$0] }).count == ShortcutAction.allCases.count)
}

@Test func shiftOnlyMattersWhereItMeansSomething() {
    let b = KeyBindings(), typed = KeyStroke("X", shift: true)
    #expect(b.action(for: typed) == .rejectGroup)
    #expect(b.action(for: typed, where: { $0 != .rejectGroup }) == .reject)
    // Feststelltaste: großes Zeichen ohne ⇧
    #expect(b.action(for: KeyStroke("X")) == .reject)
    #expect(b.action(for: KeyStroke("r", shift: true, command: true), where: { $0 != .showInFinder }) == nil)
}
