import CoreGraphics
import Testing
@testable import WinLife

// All rects in Cocoa coordinates. Panel 400×200.
private let panel = CGSize(width: 400, height: 200)

@Suite struct DockPlacementTests {
    // MacBook display, Dock at the bottom (64 pt tall).
    let laptop = CGRect(x: 0, y: 0, width: 1710, height: 1107)
    let laptopVisible = CGRect(x: 0, y: 70, width: 1710, height: 1004)
    // 1440×900 display with the Dock on the left / right (menu bar 25 pt).
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)

    @Test func detectsEdge() {
        #expect(DockPlacement.edge(item: CGRect(x: 800, y: 4, width: 60, height: 60), screen: laptop) == .bottom)
        #expect(DockPlacement.edge(item: CGRect(x: 4, y: 400, width: 60, height: 60), screen: screen) == .left)
        #expect(DockPlacement.edge(item: CGRect(x: 1376, y: 400, width: 60, height: 60), screen: screen) == .right)
        // First icon of a bottom Dock is close to the left edge too, but closer to the bottom.
        #expect(DockPlacement.edge(item: CGRect(x: 20, y: 4, width: 60, height: 60), screen: laptop) == .bottom)
        // External display left of the primary (negative x).
        let external = CGRect(x: -2560, y: 0, width: 2560, height: 1440)
        #expect(DockPlacement.edge(item: CGRect(x: -1300, y: 2, width: 58, height: 58), screen: external) == .bottom)
        #expect(DockPlacement.edge(item: CGRect(x: -2556, y: 700, width: 58, height: 58), screen: external) == .left)
    }

    @Test func bottomDockCentersAboveItem() {
        let f = DockPlacement.frame(panel: panel, item: CGRect(x: 800, y: 4, width: 60, height: 60), edge: .bottom,
                                    screen: laptop, visible: laptopVisible)
        #expect(f == CGRect(x: 630, y: 72, width: 400, height: 200))
    }

    @Test func bottomDockClampsToScreenEdges() {
        let left = DockPlacement.frame(panel: panel, item: CGRect(x: 10, y: 4, width: 60, height: 60), edge: .bottom,
                                       screen: laptop, visible: laptopVisible)
        #expect(left.minX == 8)
        let right = DockPlacement.frame(panel: panel, item: CGRect(x: 1640, y: 4, width: 60, height: 60), edge: .bottom,
                                        screen: laptop, visible: laptopVisible)
        #expect(right.maxX == 1702)
    }

    @Test func leftDock() {
        let visible = CGRect(x: 70, y: 0, width: 1370, height: 875)
        let f = DockPlacement.frame(panel: panel, item: CGRect(x: 4, y: 400, width: 60, height: 60), edge: .left,
                                    screen: screen, visible: visible)
        #expect(f == CGRect(x: 72, y: 330, width: 400, height: 200))
        // Near the top: kept below the menu bar.
        let top = DockPlacement.frame(panel: panel, item: CGRect(x: 4, y: 820, width: 60, height: 60), edge: .left,
                                      screen: screen, visible: visible)
        #expect(top.maxY == 867)
    }

    @Test func rightDock() {
        let visible = CGRect(x: 0, y: 0, width: 1370, height: 875)
        let f = DockPlacement.frame(panel: panel, item: CGRect(x: 1376, y: 400, width: 60, height: 60), edge: .right,
                                    screen: screen, visible: visible)
        #expect(f == CGRect(x: 968, y: 330, width: 400, height: 200))
        let bottom = DockPlacement.frame(panel: panel, item: CGRect(x: 1376, y: 0, width: 60, height: 60), edge: .right,
                                         screen: screen, visible: visible)
        #expect(bottom.minY == 8)
    }

    @Test func externalDisplayLeftOfPrimary() {
        let external = CGRect(x: -2560, y: 0, width: 2560, height: 1440)
        let visible = CGRect(x: -2560, y: 63, width: 2560, height: 1377)
        let f = DockPlacement.frame(panel: panel, item: CGRect(x: -1300, y: 2, width: 58, height: 58), edge: .bottom,
                                    screen: external, visible: visible)
        #expect(f == CGRect(x: -1471, y: 68, width: 400, height: 200))
        // First icon near the display's left edge: clamped inside that display, not the primary.
        let edge = DockPlacement.frame(panel: panel, item: CGRect(x: -2550, y: 2, width: 58, height: 58), edge: .bottom,
                                       screen: external, visible: visible)
        #expect(edge.minX == -2552)
    }

    @Test func flowAndMaxSize() {
        #expect(DockPlacement.flow(for: .bottom) == .rows)
        #expect(DockPlacement.flow(for: .left) == .columns)
        let m = DockPlacement.maxPanelSize(edge: .bottom, screen: laptop, visible: laptopVisible)
        #expect(m.width == 1694)
        let s = DockPlacement.maxPanelSize(edge: .right, screen: screen, visible: CGRect(x: 0, y: 0, width: 1370, height: 875))
        #expect(s.height == 859)
    }

    @Test func pointerTracking() {
        let item = CGRect(x: 800, y: 4, width: 60, height: 60)
        let p = CGRect(x: 630, y: 72, width: 400, height: 200)
        #expect(DockPlacement.keepsPreview(mouse: CGPoint(x: 830, y: 30), panel: p, item: item))  // on the item
        #expect(DockPlacement.keepsPreview(mouse: CGPoint(x: 830, y: 68), panel: p, item: item))  // in the gap
        #expect(DockPlacement.keepsPreview(mouse: CGPoint(x: 1000, y: 200), panel: p, item: item)) // on the panel
        #expect(!DockPlacement.keepsPreview(mouse: CGPoint(x: 1200, y: 30), panel: p, item: item)) // elsewhere on the Dock
        #expect(!DockPlacement.keepsPreview(mouse: CGPoint(x: 830, y: 500), panel: p, item: item)) // above the panel
    }
}
