import CoreGraphics
import Foundation

/// Ruler math for the editor (all values in image pixels). Pure, unit-tested.
nonisolated enum Measure {
    struct Distance: Equatable, Sendable {
        var dx: CGFloat
        var dy: CGFloat
        var length: CGFloat { (dx * dx + dy * dy).squareRoot() }

        var label: String {
            String(format: "%.0f px  (Δx %.0f, Δy %.0f)", length, abs(dx), abs(dy))
        }
    }

    static func distance(_ a: CGPoint, _ b: CGPoint) -> Distance {
        Distance(dx: b.x - a.x, dy: b.y - a.y)
    }

    /// Result of Shottr's "auto measure": the run of same-colored pixels through a point.
    struct Span: Equatable, Sendable {
        /// First and last pixel (inclusive) of the run on each axis.
        var left: Int, right: Int, top: Int, bottom: Int
        var width: Int { right - left + 1 }
        var height: Int { bottom - top + 1 }
    }

    /// Expands from `(x, y)` left/right/up/down while each channel stays within `tolerance` of the start color.
    static func autoSpan(in bmp: RGBABitmap, x: Int, y: Int, tolerance: Int = 12) -> Span? {
        guard x >= 0, y >= 0, x < bmp.width, y < bmp.height else { return nil }
        let ref = bmp.rgb(x, y)
        func same(_ px: Int, _ py: Int) -> Bool {
            let c = bmp.rgb(px, py)
            return abs(Int(c.r) - Int(ref.r)) <= tolerance && abs(Int(c.g) - Int(ref.g)) <= tolerance
                && abs(Int(c.b) - Int(ref.b)) <= tolerance
        }
        var l = x, r = x, t = y, b = y
        while l > 0, same(l - 1, y) { l -= 1 }
        while r < bmp.width - 1, same(r + 1, y) { r += 1 }
        while t > 0, same(x, t - 1) { t -= 1 }
        while b < bmp.height - 1, same(x, b + 1) { b += 1 }
        return Span(left: l, right: r, top: t, bottom: b)
    }
}
