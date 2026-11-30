import Testing
import Foundation
@testable import WinLife

private func cut(_ m: inout FinderCutMachine, count: Int = 10, copiedTo: Int = 11) {
    let r1 = m.handle(.cmdX, finderFrontmost: true, textFieldFocused: false, pasteboardChangeCount: count)
    #expect(r1 == .copyForCut)
    let r2 = m.copyFinished(pasteboardChangeCount: copiedTo)
    #expect(r2)
}

@Test func cutThenPasteMoves() {
    var m = FinderCutMachine()
    cut(&m)
    #expect(m.isPending)
    let r3 = m.handle(.cmdV, finderFrontmost: true, textFieldFocused: false, pasteboardChangeCount: 11)
    #expect(r3 == .moveHere)
    #expect(!m.isPending)
}

@Test func mismatchedChangeCountPastesNormally() {
    var m = FinderCutMachine()
    cut(&m)
    let r4 = m.handle(.cmdV, finderFrontmost: true, textFieldFocused: false, pasteboardChangeCount: 12)
    #expect(r4 == .passthrough)
    #expect(!m.isPending)
}

@Test func escClearsPending() {
    var m = FinderCutMachine()
    cut(&m)
    let r5 = m.handle(.esc, finderFrontmost: true, textFieldFocused: false, pasteboardChangeCount: 11)
    #expect(r5 == .passthrough)
    let r6 = m.handle(.cmdV, finderFrontmost: true, textFieldFocused: false, pasteboardChangeCount: 11)
    #expect(r6 == .passthrough)
}

@Test func newCopyClearsPending() {
    var m = FinderCutMachine()
    cut(&m)
    _ = m.handle(.cmdC, finderFrontmost: true, textFieldFocused: false, pasteboardChangeCount: 11)
    #expect(!m.isPending)
}

@Test func textFieldFocusPassesThrough() {
    var m = FinderCutMachine()
    let r7 = m.handle(.cmdX, finderFrontmost: true, textFieldFocused: true, pasteboardChangeCount: 1)
    #expect(r7 == .passthrough)
    cut(&m)
    let r8 = m.handle(.cmdV, finderFrontmost: true, textFieldFocused: true, pasteboardChangeCount: 11)
    #expect(r8 == .passthrough)
    #expect(m.isPending) // typing in a field doesn't cancel the cut
}

@Test func otherAppsAreIgnored() {
    var m = FinderCutMachine()
    let r9 = m.handle(.cmdX, finderFrontmost: false, textFieldFocused: false, pasteboardChangeCount: 1)
    #expect(r9 == .passthrough)
    cut(&m)
    let r10 = m.handle(.cmdV, finderFrontmost: false, textFieldFocused: false, pasteboardChangeCount: 11)
    #expect(r10 == .passthrough)
    #expect(m.isPending)
}

@Test func emptySelectionDoesNotStartCut() {
    var m = FinderCutMachine()
    _ = m.handle(.cmdX, finderFrontmost: true, textFieldFocused: false, pasteboardChangeCount: 5)
    let r11 = m.copyFinished(pasteboardChangeCount: 5)
    #expect(!r11)
    #expect(!m.isPending)
}

@Test func keyClassification() {
    #expect(CutKeyMap.classify(keyCode: 7, command: true, option: false, shift: false, control: false) == .cmdX)
    #expect(CutKeyMap.classify(keyCode: 9, command: true, option: false, shift: false, control: false) == .cmdV)
    #expect(CutKeyMap.classify(keyCode: 9, command: true, option: true, shift: false, control: false) == .other)
    #expect(CutKeyMap.classify(keyCode: 53, command: false, option: false, shift: false, control: false) == .esc)
    #expect(CutKeyMap.classify(keyCode: 8, command: true, option: false, shift: false, control: false) == .cmdC)
}

@Test func textRoles() {
    #expect(FinderCutMachine.isTextRole("AXTextField"))
    #expect(FinderCutMachine.isTextRole("AXSearchField"))
    #expect(!FinderCutMachine.isTextRole("AXOutline"))
    #expect(!FinderCutMachine.isTextRole(nil))
}
