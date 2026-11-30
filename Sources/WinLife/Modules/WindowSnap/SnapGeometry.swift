import CoreGraphics

// Snap zones, target frames and gaps: logic ported from Rectangle
// (https://github.com/rxhanson/Rectangle, MIT License, © 2019 Ryan Hanson):
// SnappingManager.snapAreaContainingCursor, the *Calculation classes and GapCalculation.
// All values in Cocoa coordinates (bottom-left origin, y up) unless stated otherwise.

/// What a snap does to a window.
nonisolated enum SnapAction: String, CaseIterable, Sendable {
    case leftHalf, rightHalf, topHalf, bottomHalf
    case topLeft, topRight, bottomLeft, bottomRight
    case maximize, center, restore
}

/// A hot zone at the edge of a display that snaps the dragged window.
nonisolated enum SnapArea: Equatable, Sendable {
    case left, right, top, topLeft, topRight, bottomLeft, bottomRight

    var action: SnapAction {
        switch self {
        case .left: .leftHalf
        case .right: .rightHalf
        case .top: .maximize
        case .topLeft: .topLeft
        case .topRight: .topRight
        case .bottomLeft: .bottomLeft
        case .bottomRight: .bottomRight
        }
    }
}

/// Sizes of the hot zones (Rectangle's defaults).
nonisolated struct SnapZoneConfig: Equatable, Sendable {
    /// How close to an edge the cursor must be (Rectangle: snapEdgeMargin* = 5).
    var edgeMargin: CGFloat = 5
    /// How far along an edge a corner zone extends, beyond the margin (Rectangle: cornerSnapAreaSize = 20).
    var cornerSize: CGFloat = 20
}

nonisolated enum SnapGeometry {
    /// The zone under `p` on a display whose full frame is `screenFrame`, or nil.
    /// Corner zones are (margin + cornerSize)-sided squares and win over the edges they touch.
    static func area(at p: CGPoint, screenFrame f: CGRect, config c: SnapZoneConfig = .init()) -> SnapArea? {
        let corner = c.edgeMargin + c.cornerSize
        let nearLeft = p.x <= f.minX + corner
        let nearRight = p.x >= f.maxX - corner
        let nearBottom = p.y <= f.minY + corner
        let nearTop = p.y >= f.maxY - corner
        if nearLeft && nearTop { return .topLeft }
        if nearLeft && nearBottom { return .bottomLeft }
        if nearRight && nearTop { return .topRight }
        if nearRight && nearBottom { return .bottomRight }
        if p.x <= f.minX + c.edgeMargin { return .left }
        if p.x >= f.maxX - c.edgeMargin { return .right }
        if p.y >= f.maxY - c.edgeMargin { return .top }
        return nil
    }

    /// Where `action` puts a window currently at `windowFrame`, on a display with `visibleFrame`.
    /// nil for `.restore` (that one comes from the remembered frame, not from geometry).
    static func target(_ action: SnapAction, visibleFrame v: CGRect, windowFrame w: CGRect, gap: CGFloat = 0) -> CGRect? {
        let halfW = v.width / 2, halfH = v.height / 2
        let raw: CGRect
        switch action {
        case .leftHalf: raw = CGRect(x: v.minX, y: v.minY, width: halfW, height: v.height)
        case .rightHalf: raw = CGRect(x: v.minX + halfW, y: v.minY, width: v.width - halfW, height: v.height)
        case .topHalf: raw = CGRect(x: v.minX, y: v.minY + halfH, width: v.width, height: v.height - halfH)
        case .bottomHalf: raw = CGRect(x: v.minX, y: v.minY, width: v.width, height: halfH)
        case .topLeft: raw = CGRect(x: v.minX, y: v.minY + halfH, width: halfW, height: v.height - halfH)
        case .topRight: raw = CGRect(x: v.minX + halfW, y: v.minY + halfH, width: v.width - halfW, height: v.height - halfH)
        case .bottomLeft: raw = CGRect(x: v.minX, y: v.minY, width: halfW, height: halfH)
        case .bottomRight: raw = CGRect(x: v.minX + halfW, y: v.minY, width: v.width - halfW, height: halfH)
        case .maximize: raw = v
        case .center:
            // Rectangle doesn't apply gaps to "center": keep the size (clamped to the display) and center it.
            let size = CGSize(width: min(w.width, v.width), height: min(w.height, v.height))
            return ScreenGeometry.integral(CGRect(x: v.midX - size.width / 2, y: v.midY - size.height / 2,
                                                  width: size.width, height: size.height))
        case .restore: return nil
        }
        return ScreenGeometry.integral(applyingGap(gap, to: raw, in: v))
    }

    /// Insets a tile so neighbouring tiles end up `gap` apart and `gap` from the display edges:
    /// edges lying on the visible frame's border move in by the full gap, inner (shared) edges by half.
    static func applyingGap(_ gap: CGFloat, to r: CGRect, in v: CGRect) -> CGRect {
        guard gap > 0 else { return r }
        func inset(_ edge: CGFloat, _ border: CGFloat) -> CGFloat { abs(edge - border) < 1 ? gap : gap / 2 }
        let left = inset(r.minX, v.minX), right = inset(r.maxX, v.maxX)
        let bottom = inset(r.minY, v.minY), top = inset(r.maxY, v.maxY)
        return CGRect(x: r.minX + left, y: r.minY + bottom,
                      width: max(1, r.width - left - right), height: max(1, r.height - bottom - top))
    }
}
