import Carbon
import CoreGraphics
import Testing
@testable import WinLife

// MARK: MRU ordering (WindowEngine)

@Suite struct MRUTests {
    @Test func touchMovesToFrontAndDeduplicates() {
        var m = MRUList<Int>()
        m.touch(1); m.touch(2); m.touch(3); m.touch(1)
        #expect(m.keys == [1, 3, 2])
        m.remove(3)
        #expect(m.keys == [1, 2])
        #expect(m.rank(of: 2) == 1)
        #expect(m.rank(of: 9) == nil)
    }

    @Test func capacityDropsOldest() {
        var m = MRUList<Int>(capacity: 3)
        for i in 1...5 { m.touch(i) }
        #expect(m.keys == [5, 4, 3])
    }

    @Test func sortedPutsTrackedFirstAndKeepsUntrackedOrder() {
        var m = MRUList<String>()
        m.touch("c"); m.touch("a") // a most recent, then c
        let items = ["x", "a", "y", "c", "z"]
        #expect(m.sorted(items) { $0 } == ["a", "c", "x", "y", "z"])
    }

    @Test func arrangePutsMinimizedAndHiddenLast() {
        struct W { let key: WindowKey; let visible: Bool }
        var m = MRUList<WindowKey>()
        // Minimized window 3 was focused most recently, but still goes after the visible ones.
        m.touch(.window(2)); m.touch(.window(1)); m.touch(.window(3))
        let items = [W(key: .window(1), visible: true), W(key: .window(2), visible: true),
                     W(key: .window(3), visible: false), W(key: .ax(pid: 7, title: "Doc"), visible: false),
                     W(key: .window(4), visible: true)]
        let out = WindowOrdering.arrange(items, mru: m, key: \.key, isVisible: \.visible).map(\.key)
        #expect(out == [.window(1), .window(2), .window(4), .window(3), .ax(pid: 7, title: "Doc")])
    }

    @Test func frameDistance() {
        #expect(WindowOrdering.frameDistance(CGRect(x: 0, y: 0, width: 10, height: 10), CGRect(x: 1, y: 2, width: 13, height: 6)) == 10)
    }
}

// MARK: Switcher keys

@Suite struct SwitcherKeyTests {
    private func down(_ key: Int, _ m: ModifierSet) -> KeyInput { KeyInput(kind: .down, keyCode: key, modifiers: m) }
    private func flags(_ m: ModifierSet) -> KeyInput { KeyInput(kind: .flagsChanged, keyCode: 0, modifiers: m) }

    @Test func optionTabOpensAndReleaseConfirms() {
        var k = SwitcherKeyMachine()
        #expect(k.handle(flags(.option), shortcut: .optionTab) == (false, nil))
        #expect(k.handle(down(kVK_Tab, .option), shortcut: .optionTab) == (true, .open(reverse: false)))
        #expect(k.isActive)
        #expect(k.handle(down(kVK_Tab, .option), shortcut: .optionTab) == (true, .step(1)))
        #expect(k.handle(down(kVK_Tab, [.option, .shift]), shortcut: .optionTab) == (true, .step(-1)))
        #expect(k.handle(KeyInput(kind: .up, keyCode: kVK_Tab, modifiers: .option), shortcut: .optionTab) == (true, nil))
        #expect(k.handle(flags([]), shortcut: .optionTab) == (false, .confirm))
        #expect(!k.isActive)
    }

    @Test func plainTabAndOtherCombosPassThrough() {
        var k = SwitcherKeyMachine()
        #expect(k.handle(down(kVK_Tab, []), shortcut: .optionTab) == (false, nil))
        #expect(k.handle(down(kVK_Tab, [.option, .command]), shortcut: .optionTab) == (false, nil))
        #expect(k.handle(down(kVK_ANSI_A, .option), shortcut: .optionTab) == (false, nil))
        #expect(k.handle(down(kVK_Tab, .option), shortcut: .controlTab) == (false, nil))
        #expect(!k.isActive)
    }

    @Test func quickTapSwallowsTheLateKeyUp() {
        var k = SwitcherKeyMachine()
        _ = k.handle(down(kVK_Tab, .option), shortcut: .optionTab)
        #expect(k.handle(flags([]), shortcut: .optionTab) == (false, .confirm))
        // Tab released after ⌥: its keyDown was swallowed, so its keyUp is too, once.
        #expect(k.handle(KeyInput(kind: .up, keyCode: kVK_Tab, modifiers: []), shortcut: .optionTab) == (true, nil))
        #expect(k.handle(KeyInput(kind: .up, keyCode: kVK_Tab, modifiers: []), shortcut: .optionTab) == (false, nil))
    }

    @Test func shiftOpensReversed() {
        var k = SwitcherKeyMachine()
        #expect(k.handle(down(kVK_Tab, [.option, .shift]), shortcut: .optionTab) == (true, .open(reverse: true)))
    }

    @Test func actionKeysWhileOpen() {
        var k = SwitcherKeyMachine()
        _ = k.handle(down(kVK_ANSI_Grave, .option), shortcut: .optionGrave)
        #expect(k.handle(down(kVK_ANSI_W, .option), shortcut: .optionGrave) == (true, .closeWindow))
        #expect(k.handle(down(kVK_ANSI_M, .option), shortcut: .optionGrave) == (true, .minimizeWindow))
        #expect(k.handle(down(kVK_ANSI_Q, .option), shortcut: .optionGrave) == (true, .quitApp))
        #expect(k.handle(down(kVK_ANSI_H, .option), shortcut: .optionGrave) == (true, .hideApp))
        #expect(k.handle(down(kVK_RightArrow, .option), shortcut: .optionGrave) == (true, .arrow(.right)))
        #expect(k.handle(down(kVK_ANSI_X, .option), shortcut: .optionGrave) == (true, nil)) // swallowed, nothing
        #expect(k.handle(down(kVK_Escape, .option), shortcut: .optionGrave) == (true, .cancel))
        #expect(!k.isActive)
    }

    @Test func missedReleaseIsDetectedOnNextKey() {
        var k = SwitcherKeyMachine()
        _ = k.handle(down(kVK_Tab, .control), shortcut: .controlTab)
        #expect(k.handle(down(kVK_ANSI_A, []), shortcut: .controlTab) == (false, .confirm))
        #expect(!k.isActive)
    }
}

// MARK: Selection and timing

@Suite struct SwitcherSelectionTests {
    @Test func stepWrapsAround() {
        #expect(SwitcherSelection.step(4, by: 1, count: 5) == 0)
        #expect(SwitcherSelection.step(0, by: -1, count: 5) == 4)
        #expect(SwitcherSelection.step(2, by: 7, count: 5) == 4)
        #expect(SwitcherSelection.step(0, by: 1, count: 0) == 0)
    }

    @Test func initialSelection() {
        #expect(SwitcherSelection.initial(count: 5, firstIsFocused: true, reverse: false) == 1)
        #expect(SwitcherSelection.initial(count: 5, firstIsFocused: false, reverse: false) == 0)
        #expect(SwitcherSelection.initial(count: 1, firstIsFocused: true, reverse: false) == 0)
        #expect(SwitcherSelection.initial(count: 5, firstIsFocused: true, reverse: true) == 4)
    }

    @Test func arrowsInGrid() {
        // 7 items in 3 columns:  0 1 2 / 3 4 5 / 6
        #expect(SwitcherSelection.move(1, .down, columns: 3, count: 7) == 4)
        #expect(SwitcherSelection.move(4, .down, columns: 3, count: 7) == 1) // no cell below → first row
        #expect(SwitcherSelection.move(0, .up, columns: 3, count: 7) == 6)   // wraps to last row
        #expect(SwitcherSelection.move(2, .up, columns: 3, count: 7) == 5)   // last row has no column 2
        #expect(SwitcherSelection.move(6, .right, columns: 3, count: 7) == 0)
        #expect(SwitcherSelection.move(0, .left, columns: 3, count: 7) == 6)
    }

    @Test func quickTapTiming() {
        #expect(SwitcherTiming.isQuickTap(openedAt: 10, releasedAt: 10.1))
        #expect(!SwitcherTiming.isQuickTap(openedAt: 10, releasedAt: 10.2))
        #expect(!SwitcherTiming.shouldShowPanel(openedAt: 10, now: 10.149))
        #expect(SwitcherTiming.shouldShowPanel(openedAt: 10, now: 10.15))
        #expect(SwitcherTiming.shouldShowPanel(openedAt: 10, now: 10.3, delay: 0.25))
    }
}

// MARK: Grid layout and thumbnail sizing (WindowEngine)

@Suite struct ThumbnailGridTests {
    let tile = CGSize(width: 100, height: 80)

    @Test func singleRowWhenItFits() {
        let g = ThumbnailGrid.layout(count: 3, tile: tile, spacing: 10, padding: 20, maxSize: CGSize(width: 1000, height: 600), flow: .rows)
        #expect(g.columns == 3 && g.rows == 1)
        #expect(g.panelSize == CGSize(width: 20 * 2 + 300 + 20, height: 20 * 2 + 80))
        #expect(g.origin(of: 2) == CGPoint(x: 20 + 2 * 110, y: 20))
    }

    @Test func wrapsIntoRows() {
        // Width 500 fits (500 - 40 + 10) / 110 = 4 columns.
        let g = ThumbnailGrid.layout(count: 10, tile: tile, spacing: 10, padding: 20, maxSize: CGSize(width: 500, height: 1000), flow: .rows)
        #expect(g.columns == 4 && g.rows == 3)
        #expect(g.cell(5) == (column: 1, row: 1))
        #expect(g.panelSize.width <= 500)
    }

    @Test func columnFlowForSideDock() {
        // Height 300 fits (300 - 40 + 10) / 90 = 3 rows.
        let g = ThumbnailGrid.layout(count: 5, tile: tile, spacing: 10, padding: 20, maxSize: CGSize(width: 1000, height: 300), flow: .columns)
        #expect(g.rows == 3 && g.columns == 2)
        #expect(g.cell(4) == (column: 1, row: 1))
        #expect(g.origin(of: 3) == CGPoint(x: 20 + 110, y: 20))
    }

    @Test func shrinksTilesWhenTooMany() {
        let g = ThumbnailGrid.layout(count: 40, tile: tile, spacing: 10, padding: 20, maxSize: CGSize(width: 600, height: 400), flow: .rows)
        #expect(g.tile.width < 100)
        #expect(g.panelSize.width <= 600 && g.panelSize.height <= 400)
        #expect(g.columns * g.rows >= 40)
    }

    @Test func emptyGrid() {
        let g = ThumbnailGrid.layout(count: 0, tile: tile, maxSize: CGSize(width: 600, height: 400), flow: .rows)
        #expect(g.count == 0 && g.columns == 1 && g.rows == 1)
    }

    @Test func thumbnailFitAndPixels() {
        #expect(ThumbnailSizing.fit(CGSize(width: 1600, height: 900), in: CGSize(width: 320, height: 200)) == CGSize(width: 320, height: 180))
        #expect(ThumbnailSizing.fit(CGSize(width: 500, height: 1000), in: CGSize(width: 320, height: 200)) == CGSize(width: 100, height: 200))
        #expect(ThumbnailSizing.fit(CGSize(width: 100, height: 50), in: CGSize(width: 320, height: 200)) == CGSize(width: 100, height: 50))
        #expect(ThumbnailSizing.pixelSize(window: CGSize(width: 1600, height: 900), box: CGSize(width: 320, height: 200), scale: 2)
                == CGSize(width: 640, height: 360))
        #expect(ThumbnailSizing.fit(.zero, in: CGSize(width: 10, height: 10)) == .zero)
    }
}
