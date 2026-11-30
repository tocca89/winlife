import CoreGraphics
import Foundation

/// Canvas / export geometry of the editor (image pixels, y down). Pure, unit-tested.
nonisolated enum CanvasGeometry {
    /// The editable area around the image: annotations may extend into it (Shottr grows the canvas).
    static func world(imageSize s: CGSize, scale: CGFloat) -> CGRect {
        let m = max(240 * scale, max(s.width, s.height) * 0.4).rounded()
        return CGRect(x: -m, y: -m, width: s.width + 2 * m, height: s.height + 2 * m)
    }

    /// Area an annotation actually paints (stroke, arrow head, marker tail, shadow).
    static func extent(of a: Annotation) -> CGRect {
        var r = a.bounds
        guard !r.isNull else { return .null }
        switch a.kind {
        case .arrow where a.arrowStyle == .fat && a.points.count >= 2:
            let len = hypot(a.points[1].x - a.points[0].x, a.points[1].y - a.points[0].y)
            let w = ShapeGeometry.fatArrowWidths(stroke: a.width, length: len)
            r = r.insetBy(dx: -w.head / 2, dy: -w.head / 2)
        case .marker:
            r = r.insetBy(dx: -a.size * 0.45, dy: -a.size * 0.45)
        case .text:
            r = r.insetBy(dx: -a.size * 0.15, dy: -a.size * 0.15)
        default:
            r = r.insetBy(dx: -a.width * 1.5, dy: -a.width * 1.5)
        }
        if a.shadow { r = r.insetBy(dx: -max(1, a.width / 4) * 8, dy: -max(1, a.width / 4) * 8) }
        return r
    }

    /// What gets exported: the crop when set (it clips everything), otherwise the image plus every annotation
    /// that reaches outside it, limited to the world.
    static func exportRect(imageSize s: CGSize, crop: CGRect?, annotations: [Annotation], world: CGRect? = nil) -> CGRect {
        let image = CGRect(origin: .zero, size: s)
        if let c = crop?.intersection(image), !c.isNull, c.width >= 1, c.height >= 1 { return c.integral }
        let marks: Set<Annotation.Kind> = [.arrow, .line, .rectangle, .ellipse, .freehand, .text, .marker]
        var r = image
        for a in annotations where marks.contains(a.kind) {
            let e = extent(of: a)
            if !e.isNull { r = r.union(e) }
        }
        if let world { r = r.intersection(world) }
        return r.integral
    }
}

/// Resize handles of a selected annotation.
nonisolated enum Handles {
    enum Handle: Equatable, Sendable {
        /// Arrow / line endpoint (index into `points`).
        case endpoint(Int)
        /// Box corner: 0 top-left, 1 top-right, 2 bottom-right, 3 bottom-left.
        case corner(Int)
    }

    static let boxKinds: Set<Annotation.Kind> = [.rectangle, .ellipse, .highlighter, .pixelate, .blur, .spotlight, .erase]

    static func handles(for a: Annotation) -> [(Handle, CGPoint)] {
        switch a.kind {
        case .arrow, .line:
            return a.points.prefix(2).enumerated().map { (.endpoint($0.offset), $0.element) }
        case _ where boxKinds.contains(a.kind):
            let r = a.bounds
            guard !r.isNull else { return [] }
            return [(.corner(0), CGPoint(x: r.minX, y: r.minY)), (.corner(1), CGPoint(x: r.maxX, y: r.minY)),
                    (.corner(2), CGPoint(x: r.maxX, y: r.maxY)), (.corner(3), CGPoint(x: r.minX, y: r.maxY))]
        default:
            return []
        }
    }

    /// Handle under `p` (within `radius`).
    static func hit(_ p: CGPoint, on a: Annotation, radius: CGFloat) -> Handle? {
        handles(for: a).first { hypot($0.1.x - p.x, $0.1.y - p.y) <= radius }?.0
    }

    /// The annotation with handle `h` dragged to `p` (the opposite corner / endpoint stays put).
    static func apply(_ h: Handle, to a: Annotation, at p: CGPoint) -> Annotation {
        var a = a
        switch h {
        case .endpoint(let i):
            if a.points.indices.contains(i) { a.points[i] = p }
        case .corner(let i):
            let r = a.bounds
            let corners = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                           CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
            a.points = [corners[(i + 2) % 4], p]
        }
        return a
    }
}

/// Automatic saving of captures and edits.
nonisolated enum AutoSave {
    enum ManualSave: Equatable, Sendable {
        /// Nothing changed since the last write.
        case alreadySaved(URL)
        /// Rewrite the existing file.
        case overwrite(URL)
        /// No file yet: create one in the screenshot folder.
        case createNew
    }

    /// What ⌘S does.
    static func manualSave(fileURL: URL?, dirty: Bool) -> ManualSave {
        guard let u = fileURL else { return .createNew }
        return dirty ? .overwrite(u) : .alreadySaved(u)
    }

    /// Whether an edit should be written back to the capture's file automatically.
    static func shouldAutoWrite(fileURL: URL?, dirty: Bool, enabled: Bool) -> Bool {
        enabled && dirty && fileURL != nil
    }
}

/// Finds personal data in recognized text (for "Nascondi dati personali").
nonisolated enum PersonalInfo {
    private static let patterns: [String] = [
        #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#,                 // e-mail
        #"\b[A-Z]{2}\d{2}(?:[ ]?[A-Z0-9]{4}){2,7}(?:[ ]?[A-Z0-9]{1,4})?\b"#,   // IBAN
        #"(?<!\d)(?:\d[ \-]?){12,18}\d(?!\d)"#,                               // card numbers
        #"(?<![\w.])\+?\d[\d \-().]{7,}\d(?![\w.])"#,                          // phone numbers
        #"\b(?:\d{1,3}\.){3}\d{1,3}\b"#,                                     // IPv4
    ]

    /// Ranges to hide, merged when they overlap.
    static func matches(in s: String) -> [Range<String.Index>] {
        var found: [Range<String.Index>] = []
        for (i, p) in patterns.enumerated() {
            guard let re = try? NSRegularExpression(pattern: p) else { continue }
            for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
                guard let r = Range(m.range, in: s) else { continue }
                // Card / phone patterns: at least 8 digits, so dates, times and prices don't match.
                if i == 2 || i == 3, s[r].filter(\.isNumber).count < 8 { continue }
                found.append(r)
            }
        }
        found.sort { $0.lowerBound < $1.lowerBound }
        var merged: [Range<String.Index>] = []
        for r in found {
            if let last = merged.last, r.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, r.upperBound)
            } else {
                merged.append(r)
            }
        }
        return merged
    }
}
