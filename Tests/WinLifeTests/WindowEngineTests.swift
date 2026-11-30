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

// MARK: Coordinate conversion and display lookup (WindowEngine)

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
        // Left half of that display's visible frame.
        let leftHalf = CGRect(x: -1920, y: 0, width: 960, height: 1055)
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
