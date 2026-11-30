import Testing
import Foundation
@testable import WinLife

@Test func categoryDetection() {
    #expect(FileKinds.category(URL(fileURLWithPath: "/tmp/a.png")) == .image)
    #expect(FileKinds.category(URL(fileURLWithPath: "/tmp/a.mp3")) == .audio)
    #expect(FileKinds.category(URL(fileURLWithPath: "/tmp/a.pdf")) == .pdf)
}

@Test func keyComboDisplayUsesAppleOrder() {
    let c = KeyCombo(15, [.command, .shift, .option, .control], "R")
    #expect(c.display == "⌃⌥⇧⌘R")
}

@Test func hotkeyConflictInsideWinLifeIsRejected() {
    let hk = HotkeyManager.shared
    // ⌃⌥⇧⌘F12: unlikely to be taken by anything else on the machine.
    let combo = KeyCombo(111, [.control, .option, .shift, .command], "F12")
    #expect(hk.register(id: "test.a", owner: "test", title: "A", combo: combo) {} == nil)
    #expect(hk.register(id: "test.b", owner: "test", title: "B", combo: combo) {} == .usedInWinLife("A"))
    hk.unregisterAll(owner: "test")
    #expect(hk.bindings.isEmpty)
}
