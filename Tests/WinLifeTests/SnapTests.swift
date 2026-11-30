import CoreGraphics
import Testing
@testable import WinLife

// Primary display 1440×900 (Cocoa origin 0,0), menu bar 25 pt, Dock 70 pt at the bottom.
private let primary = DisplayGeometry(frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                      visibleFrame: CGRect(x: 0, y: 70, width: 1440, height: 805), scale: 2)
// 1920×1080 display left of the primary, top edges NOT aligned (taller).
private let leftDisplay = DisplayGeometry(frame: CGRect(x: -1920, y: 0, width: 1920, height: 1080),
                                          visibleFrame: CGRect(x: -1920, y: 0, width: 1920, height: 1055))
// 1920×1080 display above the primary.
private let aboveDisplay = DisplayGeometry(frame: CGRect(x: -240, y: 900, width: 1920, height: 1080),
                                           visibleFrame: CGRect(x: -240, y: 900, width: 1920, height: 1055))

// MARK: Zones

@Suite struct SnapZoneTests {
    let f = primary.frame

    @Test(arguments: [
        (CGPoint(x: 0, y: 450), SnapArea.left),
        (CGPoint(x: 5, y: 450), SnapArea.left),
        (CGPoint(x: 1439, y: 450), SnapArea.right),
        (CGPoint(x: 1435, y: 450), SnapArea.right),
        (CGPoint(x: 720, y: 900), SnapArea.top),
        (CGPoint(x: 720, y: 896), SnapArea.top),
        (CGPoint(x: 0, y: 900), SnapArea.topLeft),
        (CGPoint(x: 25, y: 875), SnapArea.topLeft),
        (CGPoint(x: 1439, y: 899), SnapArea.topRight),
        (CGPoint(x: 0, y: 0), SnapArea.bottomLeft),
        (CGPoint(x: 20, y: 24), SnapArea.bottomLeft),
        (CGPoint(x: 1439, y: 1), SnapArea.bottomRight),
    ])
    func zoneAt(_ p: CGPoint, _ expected: SnapArea) {
        #expect(SnapGeometry.area(at: p, screenFrame: f) == expected)
    }

    @Test(arguments: [
        CGPoint(x: 720, y: 450),   // middle
        CGPoint(x: 6, y: 450),     // just past the left margin
        CGPoint(x: 720, y: 894),   // just below the top margin
        CGPoint(x: 720, y: 0),     // bottom edge: no zone (as in Rectangle's defaults here)
        CGPoint(x: 26, y: 874),    // just outside the top-left corner square
    ])
    func noZone(_ p: CGPoint) {
        #expect(SnapGeometry.area(at: p, screenFrame: f) == nil)
    }

    @Test func zonesUseTheGivenDisplayOffsets() {
        // Left edge of a display left of the primary, at negative x.
        #expect(SnapGeometry.area(at: CGPoint(x: -1920, y: 500), screenFrame: leftDisplay.frame) == .left)
        #expect(SnapGeometry.area(at: CGPoint(x: -1, y: 500), screenFrame: leftDisplay.frame) == .right)
        #expect(SnapGeometry.area(at: CGPoint(x: -1000, y: 1080), screenFrame: leftDisplay.frame) == .top)
        // Display above: its bottom is y = 900, its top y = 1980.
        #expect(SnapGeometry.area(at: CGPoint(x: 700, y: 1980), screenFrame: aboveDisplay.frame) == .top)
        #expect(SnapGeometry.area(at: CGPoint(x: -240, y: 901), screenFrame: aboveDisplay.frame) == .bottomLeft)
    }

    @Test func zoneConfigIsRespected() {
        let wide = SnapZoneConfig(edgeMargin: 20, cornerSize: 50)
        #expect(SnapGeometry.area(at: CGPoint(x: 15, y: 450), screenFrame: f, config: wide) == .left)
        #expect(SnapGeometry.area(at: CGPoint(x: 60, y: 860), screenFrame: f, config: wide) == .topLeft)
    }

    @Test func areaActions() {
        #expect(SnapArea.left.action == .leftHalf)
        #expect(SnapArea.right.action == .rightHalf)
        #expect(SnapArea.top.action == .maximize)
        #expect(SnapArea.topLeft.action == .topLeft)
        #expect(SnapArea.bottomRight.action == .bottomRight)
    }
}

// MARK: Target frames

@Suite struct SnapTargetTests {
    let v = primary.visibleFrame // x 0…1440, y 70…875
    let w = CGRect(x: 100, y: 200, width: 600, height: 400)

    func t(_ a: SnapAction, _ visible: CGRect? = nil, gap: CGFloat = 0) -> CGRect? {
        SnapGeometry.target(a, visibleFrame: visible ?? v, windowFrame: w, gap: gap)
    }

    @Test func halves() {
        #expect(t(.leftHalf) == CGRect(x: 0, y: 70, width: 720, height: 805))
        #expect(t(.rightHalf) == CGRect(x: 720, y: 70, width: 720, height: 805))
        #expect(t(.bottomHalf) == CGRect(x: 0, y: 70, width: 1440, height: 403)) // 402.5 rounded
        #expect(t(.topHalf) == CGRect(x: 0, y: 473, width: 1440, height: 402)) // edges rounded: tiles don't overlap
    }

    @Test func quarters() {
        #expect(t(.topLeft) == CGRect(x: 0, y: 473, width: 720, height: 402))
        #expect(t(.topRight) == CGRect(x: 720, y: 473, width: 720, height: 402))
        #expect(t(.bottomLeft) == CGRect(x: 0, y: 70, width: 720, height: 403))
        #expect(t(.bottomRight) == CGRect(x: 720, y: 70, width: 720, height: 403))
    }

    @Test func maximizeCenterRestore() {
        #expect(t(.maximize) == v)
        #expect(t(.center) == CGRect(x: 420, y: 273, width: 600, height: 400)) // 272.5 rounded
        #expect(t(.restore) == nil)
        // A window bigger than the display is clamped to it.
        let huge = SnapGeometry.target(.center, visibleFrame: v, windowFrame: CGRect(x: 0, y: 0, width: 3000, height: 2000))
        #expect(huge == v)
    }

    @Test func targetsOnSecondaryDisplays() {
        #expect(t(.leftHalf, leftDisplay.visibleFrame) == CGRect(x: -1920, y: 0, width: 960, height: 1055))
        #expect(t(.rightHalf, leftDisplay.visibleFrame) == CGRect(x: -960, y: 0, width: 960, height: 1055))
        #expect(t(.topRight, aboveDisplay.visibleFrame) == CGRect(x: 720, y: 1428, width: 960, height: 527)) // 1427.5…1955 → 1428…1955
        #expect(t(.maximize, aboveDisplay.visibleFrame) == aboveDisplay.visibleFrame)
    }

    @Test func halvesTileTheVisibleFrame() {
        for (a, b) in [(SnapAction.leftHalf, SnapAction.rightHalf), (.bottomHalf, .topHalf)] {
            let ra = t(a)!, rb = t(b)!
            #expect(ra.union(rb) == v)
            #expect(ra.intersection(rb).width * ra.intersection(rb).height == 0)
        }
        // Quarters too.
        let q = [SnapAction.topLeft, .topRight, .bottomLeft, .bottomRight].map { t($0)! }
        #expect(q.dropFirst().reduce(q[0]) { $0.union($1) } == v)
        #expect(q.map { $0.width * $0.height }.reduce(0, +) == v.width * v.height)
    }
}

// MARK: Gaps

@Suite struct SnapGapTests {
    let v = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let w = CGRect(x: 0, y: 0, width: 300, height: 300)

    @Test func fullGapAtDisplayEdgesHalfGapBetweenWindows() {
        let left = SnapGeometry.target(.leftHalf, visibleFrame: v, windowFrame: w, gap: 10)!
        let right = SnapGeometry.target(.rightHalf, visibleFrame: v, windowFrame: w, gap: 10)!
        #expect(left == CGRect(x: 10, y: 10, width: 485, height: 780))
        #expect(right == CGRect(x: 505, y: 10, width: 485, height: 780))
        #expect(right.minX - left.maxX == 10) // windows exactly `gap` apart
    }

    @Test func quarterGaps() {
        let tl = SnapGeometry.target(.topLeft, visibleFrame: v, windowFrame: w, gap: 20)!
        let br = SnapGeometry.target(.bottomRight, visibleFrame: v, windowFrame: w, gap: 20)!
        #expect(tl == CGRect(x: 20, y: 410, width: 470, height: 370))
        #expect(br == CGRect(x: 510, y: 20, width: 470, height: 370))
        #expect(br.minX - tl.maxX == 20)
        #expect(tl.minY - br.maxY == 20)
    }

    @Test func maximizeGetsGapOnEverySideCenterGetsNone() {
        #expect(SnapGeometry.target(.maximize, visibleFrame: v, windowFrame: w, gap: 8) == CGRect(x: 8, y: 8, width: 984, height: 784))
        #expect(SnapGeometry.target(.center, visibleFrame: v, windowFrame: w, gap: 8) == CGRect(x: 350, y: 250, width: 300, height: 300))
    }

    @Test func zeroGapIsIdentityAndOffsetsAreRespected() {
        let r = CGRect(x: 10, y: 10, width: 100, height: 100)
        #expect(SnapGeometry.applyingGap(0, to: r, in: v) == r)
        let off = CGRect(x: -1920, y: 0, width: 1920, height: 1055)
        let left = SnapGeometry.target(.leftHalf, visibleFrame: off, windowFrame: w, gap: 10)!
        #expect(left == CGRect(x: -1910, y: 10, width: 945, height: 1035))
    }
}

// MARK: Coordinates and displays

@Suite struct ScreenGeometryTests {
    let h: CGFloat = 900 // primary display height

    @Test func flipOnPrimary() {
        // A window whose top-left is 25 pt below the top of the primary (just under the menu bar).
        let cocoa = CGRect(x: 100, y: 475, width: 400, height: 400)
        let ax = ScreenGeometry.axRect(fromCocoa: cocoa, primaryHeight: h)
        #expect(ax == CGRect(x: 100, y: 25, width: 400, height: 400))
        #expect(ScreenGeometry.cocoaRect(fromAX: ax, primaryHeight: h) == cocoa)
        #expect(ScreenGeometry.axPoint(fromCocoa: CGPoint(x: 5, y: 900), primaryHeight: h) == CGPoint(x: 5, y: 0))
        #expect(ScreenGeometry.cocoaPoint(fromAX: CGPoint(x: 5, y: 900), primaryHeight: h) == CGPoint(x: 5, y: 0))
    }

    @Test func flipOnDisplayLeftOfPrimary() {
        // Taller display to the left: its top is 180 pt above the primary's top → negative AX y.
        let ax = ScreenGeometry.axRect(fromCocoa: leftDisplay.frame, primaryHeight: h)
        #expect(ax == CGRect(x: -1920, y: -180, width: 1920, height: 1080))
        let leftHalf = SnapGeometry.target(.leftHalf, visibleFrame: leftDisplay.visibleFrame, windowFrame: .zero)!
        #expect(ScreenGeometry.axRect(fromCocoa: leftHalf, primaryHeight: h) == CGRect(x: -1920, y: -155, width: 960, height: 1055))
    }

    @Test func flipOnDisplayAbovePrimary() {
        let ax = ScreenGeometry.axRect(fromCocoa: aboveDisplay.frame, primaryHeight: h)
        #expect(ax == CGRect(x: -240, y: -1080, width: 1920, height: 1080))
        #expect(ScreenGeometry.cocoaRect(fromAX: ax, primaryHeight: h) == aboveDisplay.frame)
    }

    @Test func roundTripIsIdentity() {
        for r in [CGRect(x: -500, y: 1200, width: 333, height: 222), CGRect(x: 3000, y: -50, width: 10, height: 10)] {
            #expect(ScreenGeometry.cocoaRect(fromAX: ScreenGeometry.axRect(fromCocoa: r, primaryHeight: h), primaryHeight: h) == r)
        }
    }

    @Test func displayContainingPoint() {
        let displays = [primary, leftDisplay, aboveDisplay]
        #expect(ScreenGeometry.displayIndex(containing: CGPoint(x: 700, y: 400), in: displays) == 0)
        #expect(ScreenGeometry.displayIndex(containing: CGPoint(x: -10, y: 1000), in: displays) == 1)
        #expect(ScreenGeometry.displayIndex(containing: CGPoint(x: 100, y: 1500), in: displays) == 2)
        // Top edge of the topmost display (inclusive maxY, as NSEvent.mouseLocation reports it).
        #expect(ScreenGeometry.displayIndex(containing: CGPoint(x: 100, y: 1980), in: displays) == 2)
        #expect(ScreenGeometry.displayIndex(containing: CGPoint(x: 5000, y: 5000), in: displays) == nil)
    }

    @Test func displayForWindow() {
        let displays = [primary, leftDisplay, aboveDisplay]
        // Mostly on the left display.
        #expect(ScreenGeometry.displayIndex(for: CGRect(x: -600, y: 100, width: 800, height: 300), in: displays) == 1)
        // Mostly on the primary.
        #expect(ScreenGeometry.displayIndex(for: CGRect(x: -100, y: 100, width: 800, height: 300), in: displays) == 0)
        // Straddling primary/above, more above.
        #expect(ScreenGeometry.displayIndex(for: CGRect(x: 100, y: 800, width: 400, height: 400), in: displays) == 2)
        // Off every display: nearest one.
        #expect(ScreenGeometry.displayIndex(for: CGRect(x: 2000, y: 100, width: 100, height: 100), in: displays) == 0)
        #expect(ScreenGeometry.displayIndex(for: .zero, in: []) == nil)
    }

    @Test func approximateEqualityAndRounding() {
        #expect(ScreenGeometry.approximatelyEqual(CGRect(x: 0, y: 0, width: 100, height: 100), CGRect(x: 1, y: 2, width: 99, height: 101)))
        #expect(!ScreenGeometry.approximatelyEqual(CGRect(x: 0, y: 0, width: 100, height: 100), CGRect(x: 3, y: 0, width: 100, height: 100)))
        #expect(ScreenGeometry.integral(CGRect(x: 0.4, y: 0.6, width: 10.5, height: 9.49)) == CGRect(x: 0, y: 1, width: 11, height: 9))
    }
}

@Test func snapShortcutsAreRectangleDefaultsAndUnique() {
    let combos = SnapAction.allCases.map(\.defaultCombo)
    #expect(Set(combos).count == combos.count)
    #expect(combos.allSatisfy { $0.flags == [.control, .option] })
    #expect(SnapAction.leftHalf.defaultCombo.display == "⌃⌥←")
    #expect(SnapAction.restore.defaultCombo.display == "⌃⌥⌫")
    #expect(AlwaysOnTopModule.hotKey.display == "⌥⌘T")
    #expect(!combos.contains(AlwaysOnTopModule.hotKey))
}
