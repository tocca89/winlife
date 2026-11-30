import Foundation

/// An sRGB color (components 0...1) and its text representations. Pure logic, no AppKit.
nonisolated struct ColorValue: Equatable, Sendable {
    var r: Double
    var g: Double
    var b: Double

    init(r: Double, g: Double, b: Double) {
        self.r = Self.clamp(r); self.g = Self.clamp(g); self.b = Self.clamp(b)
    }

    /// "#RRGGBB" or "RRGGBB".
    init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(r: Double((v >> 16) & 0xFF) / 255, g: Double((v >> 8) & 0xFF) / 255, b: Double(v & 0xFF) / 255)
    }

    private static func clamp(_ x: Double) -> Double { min(1, max(0, x)) }

    /// Rounded (never truncated) 0...255 components.
    var rgb8: (r: Int, g: Int, b: Int) {
        (Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }

    func hex(uppercase: Bool = true) -> String {
        let c = rgb8
        let s = String(format: "#%02X%02X%02X", c.r, c.g, c.b)
        return uppercase ? s : s.lowercased()
    }

    /// Hue 0..<360, saturation and lightness 0...100, all rounded to integers by `hslString`.
    var hsl: (h: Double, s: Double, l: Double) {
        let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn
        let l = (mx + mn) / 2
        guard d > 0 else { return (0, 0, l * 100) }
        let s = d / (1 - abs(2 * l - 1))
        var h: Double
        switch mx {
        case r: h = (g - b) / d + (g < b ? 6 : 0)
        case g: h = (b - r) / d + 2
        default: h = (r - g) / d + 4
        }
        h *= 60
        return (h, s * 100, l * 100)
    }

    /// sRGB → linear → OKLab → OKLCH (Björn Ottosson). L 0...1, C ≈ 0...0.4, H in degrees.
    var oklch: (l: Double, c: Double, h: Double) {
        func lin(_ x: Double) -> Double { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        let lr = lin(r), lg = lin(g), lb = lin(b)
        let l = cbrt(0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb)
        let m = cbrt(0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb)
        let s = cbrt(0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb)
        let L = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
        let a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        let bb = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        let c = hypot(a, bb)
        var h = atan2(bb, a) * 180 / .pi
        if h < 0 { h += 360 }
        return (L, c, c < 0.0001 ? 0 : h)
    }

    /// Percentages 0...100.
    var cmyk: (c: Double, m: Double, y: Double, k: Double) {
        let k = 1 - max(r, g, b)
        guard k < 1 else { return (0, 0, 0, 100) }
        return ((1 - r - k) / (1 - k) * 100, (1 - g - k) / (1 - k) * 100, (1 - b - k) / (1 - k) * 100, k * 100)
    }

    func string(_ format: ColorFormat, uppercaseHex: Bool = true) -> String {
        switch format {
        case .hex: return hex(uppercase: uppercaseHex)
        case .rgb:
            let c = rgb8
            return "rgb(\(c.r), \(c.g), \(c.b))"
        case .hsl:
            let v = hsl
            let h = Int(v.h.rounded()) % 360
            return "hsl(\(h), \(Int(v.s.rounded()))%, \(Int(v.l.rounded()))%)"
        case .oklch:
            let v = oklch
            return "oklch(\(String(format: "%.3f %.3f %.1f", v.l, v.c, v.h)))"
        case .cmyk:
            let v = cmyk
            return "cmyk(\(Int(v.c.rounded()))%, \(Int(v.m.rounded()))%, \(Int(v.y.rounded()))%, \(Int(v.k.rounded()))%)"
        case .swiftUI:
            return "Color(red: \(String(format: "%.3f", r)), green: \(String(format: "%.3f", g)), blue: \(String(format: "%.3f", b)))"
        case .nsColor:
            return "NSColor(red: \(String(format: "%.3f", r)), green: \(String(format: "%.3f", g)), blue: \(String(format: "%.3f", b)), alpha: 1)"
        }
    }
}

nonisolated enum ColorFormat: String, CaseIterable, Identifiable, Sendable {
    case hex, rgb, hsl, oklch, cmyk, swiftUI, nsColor
    var id: String { rawValue }

    var title: String {
        switch self {
        case .hex: "Hex"
        case .rgb: "RGB"
        case .hsl: "HSL"
        case .oklch: "OKLCH"
        case .cmyk: "CMYK"
        case .swiftUI: "SwiftUI"
        case .nsColor: "NSColor"
        }
    }
}
