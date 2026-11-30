import CoreGraphics

/// Screen edge the Dock sits on.
nonisolated enum DockEdge: Sendable, Equatable {
    case bottom, left, right
}

/// Where to put the preview panel next to a Dock item (pure, unit-tested). All rects in Cocoa coordinates.
nonisolated enum DockPlacement {
    /// The edge a Dock item is on: the screen edge it is closest to (works with an auto-hidden Dock too, and
    /// doesn't depend on reading the Dock's preferences).
    static func edge(item: CGRect, screen: CGRect) -> DockEdge {
        let bottom = item.minY - screen.minY
        let left = item.minX - screen.minX
        let right = screen.maxX - item.maxX
        if bottom <= left && bottom <= right { return .bottom }
        return left <= right ? .left : .right
    }

    /// Grid flow for an edge: a row along a horizontal Dock, a column along a vertical one.
    static func flow(for edge: DockEdge) -> ThumbnailGrid.Flow { edge == .bottom ? .rows : .columns }

    /// Largest panel that fits beside the Dock on that screen.
    static func maxPanelSize(edge: DockEdge, screen: CGRect, visible: CGRect, margin: CGFloat = 8) -> CGSize {
        switch edge {
        case .bottom: CGSize(width: screen.width - margin * 2, height: visible.height * 0.7)
        case .left, .right: CGSize(width: visible.width * 0.7, height: visible.height - margin * 2)
        }
    }

    /// Panel frame: centered on the item, `gap` points away from the Dock, kept `margin` points inside the screen.
    /// - Parameters:
    ///   - screen: the display's full frame (the Dock lies outside `visible`).
    ///   - visible: the display's visible frame (minus menu bar and Dock).
    static func frame(panel size: CGSize, item: CGRect, edge: DockEdge, screen: CGRect, visible: CGRect,
                      gap: CGFloat = 8, margin: CGFloat = 8) -> CGRect {
        var origin: CGPoint
        switch edge {
        case .bottom:
            origin = CGPoint(x: item.midX - size.width / 2, y: item.maxY + gap)
            origin.x = clamp(origin.x, screen.minX + margin, screen.maxX - size.width - margin)
            origin.y = min(origin.y, visible.maxY - size.height - margin)
        case .left:
            origin = CGPoint(x: item.maxX + gap, y: item.midY - size.height / 2)
            origin.y = clamp(origin.y, visible.minY + margin, visible.maxY - size.height - margin)
            origin.x = min(origin.x, screen.maxX - size.width - margin)
        case .right:
            origin = CGPoint(x: item.minX - gap - size.width, y: item.midY - size.height / 2)
            origin.y = clamp(origin.y, visible.minY + margin, visible.maxY - size.height - margin)
            origin.x = max(origin.x, screen.minX + margin)
        }
        return CGRect(origin: CGPoint(x: origin.x.rounded(), y: origin.y.rounded()), size: size)
    }

    /// Whether the pointer still "belongs" to the preview: over the panel, over the Dock item, or crossing the
    /// gap between them (the item grown by `gap` plus a little slack toward every side).
    static func keepsPreview(mouse: CGPoint, panel: CGRect, item: CGRect, gap: CGFloat = 8) -> Bool {
        panel.insetBy(dx: -6, dy: -6).contains(mouse) || item.insetBy(dx: -(gap + 6), dy: -(gap + 6)).contains(mouse)
    }

    /// Lower bound wins when the range is empty (panel larger than the screen: pin to the start).
    private static func clamp(_ v: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat { max(lo, min(v, hi)) }
}
