import CoreGraphics

/// One display, in Cocoa coordinates (origin at the bottom-left of the primary display, y up).
/// A plain value so the geometry below can be unit-tested without real screens.
nonisolated struct DisplayGeometry: Equatable, Sendable {
    /// Whole display (`NSScreen.frame`).
    var frame: CGRect
    /// Display minus menu bar and Dock (`NSScreen.visibleFrame`).
    var visibleFrame: CGRect
    /// Pixels per point (`NSScreen.backingScaleFactor`).
    var scale: CGFloat = 1

    init(frame: CGRect, visibleFrame: CGRect? = nil, scale: CGFloat = 1) {
        self.frame = frame
        self.visibleFrame = visibleFrame ?? frame
        self.scale = scale
    }
}

/// Pure coordinate math shared by every window feature.
///
/// Two global coordinate systems exist on macOS:
/// - **Cocoa** (`NSScreen`, `NSWindow`, `NSEvent.mouseLocation`): origin at the bottom-left corner of the
///   primary display (the one with the menu bar, `NSScreen.screens[0]`), y grows **up**.
/// - **AX / Quartz** (Accessibility `AXPosition`, `CGWindowListCopyWindowInfo` bounds, `SCWindow.frame`,
///   `CGEvent.location`): origin at the **top-left** corner of the primary display, y grows **down**.
///
/// Both share the x axis; only y flips, around the primary display's height. Displays left of or above the
/// primary simply get negative coordinates in one system or the other: the formula is the same everywhere.
nonisolated enum ScreenGeometry {
    /// Cocoa rect → AX rect. `primaryHeight` is the height of `NSScreen.screens[0].frame`.
    static func axRect(fromCocoa r: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    /// AX rect → Cocoa rect (the flip is its own inverse).
    static func cocoaRect(fromAX r: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    static func axPoint(fromCocoa p: CGPoint, primaryHeight: CGFloat) -> CGPoint {
        CGPoint(x: p.x, y: primaryHeight - p.y)
    }

    static func cocoaPoint(fromAX p: CGPoint, primaryHeight: CGFloat) -> CGPoint {
        CGPoint(x: p.x, y: primaryHeight - p.y)
    }

    /// Index of the display containing a Cocoa point. The top/right edges are inclusive too, because
    /// `NSEvent.mouseLocation` reports y == frame.maxY when the cursor touches the top of a display.
    static func displayIndex(containing p: CGPoint, in displays: [DisplayGeometry]) -> Int? {
        if let i = displays.firstIndex(where: { $0.frame.contains(p) }) { return i }
        return displays.firstIndex { d in
            p.x >= d.frame.minX && p.x <= d.frame.maxX && p.y >= d.frame.minY && p.y <= d.frame.maxY
        }
    }

    /// Index of the display a window "belongs" to: the one it overlaps most (macOS's own rule), else the
    /// display nearest to the window's center. Both rects in the same coordinate system.
    static func displayIndex(for rect: CGRect, in displays: [DisplayGeometry]) -> Int? {
        guard !displays.isEmpty else { return nil }
        var best: Int?
        var bestArea: CGFloat = 0
        for (i, d) in displays.enumerated() {
            let inter = d.frame.intersection(rect)
            guard !inter.isNull else { continue }
            let area = inter.width * inter.height
            if area > bestArea { bestArea = area; best = i }
        }
        if let best { return best }
        let c = CGPoint(x: rect.midX, y: rect.midY)
        return displays.indices.min { distance(c, displays[$0].frame) < distance(c, displays[$1].frame) }
    }

    /// Distance from a point to the nearest point of a rect (0 when inside).
    static func distance(_ p: CGPoint, _ r: CGRect) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX)
        let dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return (dx * dx + dy * dy).squareRoot()
    }

    /// Rounds each **edge** to whole points (AX setters truncate fractions, which accumulates drift).
    /// Rounding edges rather than origin + size keeps adjacent tiles touching exactly, without 1 pt overlaps.
    static func integral(_ r: CGRect) -> CGRect {
        let x = r.minX.rounded(), y = r.minY.rounded()
        return CGRect(x: x, y: y, width: r.maxX.rounded() - x, height: r.maxY.rounded() - y)
    }

    /// True when two frames are the same within `tolerance` points on every edge.
    static func approximatelyEqual(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 2) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }
}
