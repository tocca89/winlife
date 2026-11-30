import AppKit

/// Live display information from `NSScreen`, plus convenience conversions that use the real primary display.
/// Never assumes `NSScreen.main` (that is the screen with the key window, not the primary one).
enum Displays {
    /// Height of the primary display (`NSScreen.screens[0]`, the one whose Cocoa origin is 0,0).
    static var primaryHeight: CGFloat {
        let screens = NSScreen.screens
        return (screens.first { $0.frame.origin == .zero } ?? screens.first)?.frame.height ?? 0
    }

    static var geometries: [DisplayGeometry] {
        NSScreen.screens.map { DisplayGeometry(frame: $0.frame, visibleFrame: $0.visibleFrame, scale: $0.backingScaleFactor) }
    }

    /// Screen under a Cocoa point (e.g. `NSEvent.mouseLocation`).
    static func screen(containing cocoaPoint: CGPoint) -> NSScreen? {
        let screens = NSScreen.screens
        return ScreenGeometry.displayIndex(containing: cocoaPoint, in: geometries).map { screens[$0] }
    }

    /// Screen the cursor is on.
    static var screenUnderCursor: NSScreen? { screen(containing: NSEvent.mouseLocation) }

    /// Screen a Cocoa rect overlaps most.
    static func screen(for cocoaRect: CGRect) -> NSScreen? {
        let screens = NSScreen.screens
        return ScreenGeometry.displayIndex(for: cocoaRect, in: geometries).map { screens[$0] }
    }

    /// Screen an AX rect (window frame from Accessibility / CGWindowList / SCWindow) overlaps most.
    static func screen(forAX axRect: CGRect) -> NSScreen? { screen(for: cocoaRect(fromAX: axRect)) }

    static func axRect(fromCocoa r: CGRect) -> CGRect { ScreenGeometry.axRect(fromCocoa: r, primaryHeight: primaryHeight) }
    static func cocoaRect(fromAX r: CGRect) -> CGRect { ScreenGeometry.cocoaRect(fromAX: r, primaryHeight: primaryHeight) }
    static func axPoint(fromCocoa p: CGPoint) -> CGPoint { ScreenGeometry.axPoint(fromCocoa: p, primaryHeight: primaryHeight) }
    static func cocoaPoint(fromAX p: CGPoint) -> CGPoint { ScreenGeometry.cocoaPoint(fromAX: p, primaryHeight: primaryHeight) }

    /// Cursor position in AX coordinates.
    static var axMouseLocation: CGPoint { axPoint(fromCocoa: NSEvent.mouseLocation) }
}
