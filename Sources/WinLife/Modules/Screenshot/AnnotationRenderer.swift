import AppKit
import CoreImage
import CoreText

/// Draws annotations into a CGContext whose user space is image pixels with y pointing **down**.
/// The same code paints the editor canvas and the full-resolution flattened PNG.
final class AnnotationRenderer {
    let base: CGImage
    private let ci = CIContext(options: [.useSoftwareRenderer: false])
    /// Pixelate/blur results, keyed by kind + rect (they only depend on the base image).
    private var effectCache: [String: CGImage] = [:]

    init(base: CGImage) { self.base = base }

    var imageSize: CGSize { CGSize(width: base.width, height: base.height) }

    // MARK: Whole image

    /// Base image + annotations at full resolution, cropped to `doc.crop`, with the backdrop if enabled.
    func flatten(_ doc: AnnotationDocument) -> CGImage? {
        guard let img = flattenContent(doc) else { return nil }
        return doc.backdrop ? Self.addBackdrop(to: img) ?? img : img
    }

    /// Backdrop margin in pixels for an image of the given size.
    static func backdropPadding(for size: CGSize) -> CGFloat { (max(size.width, size.height) * 0.06).rounded() }

    /// Backdrop gradient colors (top-left → bottom-right).
    static let backdropColors = [CGColor(srgbRed: 0.55, green: 0.71, blue: 1.0, alpha: 1),
                                 CGColor(srgbRed: 0.80, green: 0.62, blue: 0.98, alpha: 1)]

    static func drawBackdropGradient(in r: CGRect, ctx: CGContext) {
        guard let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: backdropColors as CFArray,
                                 locations: [0, 1]) else { return }
        ctx.saveGState()
        ctx.clip(to: r)
        ctx.drawLinearGradient(g, start: CGPoint(x: r.minX, y: r.minY), end: CGPoint(x: r.maxX, y: r.maxY), options: [])
        ctx.restoreGState()
    }

    /// Gradient margin, rounded corners and a soft shadow around `img`.
    static func addBackdrop(to img: CGImage) -> CGImage? {
        let size = CGSize(width: img.width, height: img.height)
        let p = backdropPadding(for: size)
        let w = Int(size.width + 2 * p), h = Int(size.height + 2 * p)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let full = CGRect(x: 0, y: 0, width: w, height: h)
        drawBackdropGradient(in: full, ctx: ctx)
        let r = CGRect(x: p, y: p, width: size.width, height: size.height)
        let radius = max(4, max(size.width, size.height) * 0.008)
        let path = CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -p * 0.12), blur: p * 0.5, color: CGColor(gray: 0, alpha: 0.35))
        ctx.addPath(path)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fillPath()
        ctx.restoreGState()
        ctx.addPath(path)
        ctx.clip()
        ctx.draw(img, in: r)
        return ctx.makeImage()
    }

    /// The canvas area annotations may use (see `CanvasGeometry.world`); set by the editor.
    var world: CGRect?

    private func flattenContent(_ doc: AnnotationDocument) -> CGImage? {
        let rect = CanvasGeometry.exportRect(imageSize: imageSize, crop: doc.crop, annotations: doc.annotations, world: world)
        let w = Int(rect.width), h = Int(rect.height)
        guard w > 0, h > 0 else { return nil }
        // Keep the capture's color space (Display P3 etc.); fall back to sRGB if a context can't use it.
        // Areas outside the image (annotations drawn beyond it) stay transparent.
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        let spaces = [base.colorSpace, CGColorSpace(name: CGColorSpace.sRGB)].compactMap { $0 }
        guard let ctx = spaces.lazy.compactMap({
            CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: $0, bitmapInfo: info)
        }).first else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        ctx.translateBy(x: -rect.minX, y: -rect.minY)
        Self.drawUpright(base, in: CGRect(origin: .zero, size: imageSize), ctx: ctx)
        drawAll(doc.annotations, in: ctx)
        return ctx.makeImage()
    }

    /// CGContext.draw flips images in a y-down context: undo that locally.
    static func drawUpright(_ img: CGImage, in r: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: r.minX, y: r.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: r.width, height: r.height))
        ctx.restoreGState()
    }

    // MARK: Annotations

    /// Image edits (pixelate, blur, erase, highlighter) first, then the spotlight dimming, then the marks
    /// (arrows, shapes, markers, text) on top so they stay bright. Order is kept within each layer.
    func drawAll(_ list: [Annotation], in ctx: CGContext) {
        let edits: Set<Annotation.Kind> = [.pixelate, .blur, .erase, .highlighter]
        for a in list where edits.contains(a.kind) { draw(a, in: ctx) }
        let holes = list.filter { $0.kind == .spotlight }.map(\.bounds)
        if !holes.isEmpty {
            ctx.saveGState()
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.45))
            ctx.addRect(CGRect(origin: .zero, size: imageSize))
            for r in holes {
                let rad = min(12, min(r.width, r.height) / 4)
                ctx.addPath(CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil))
            }
            ctx.fillPath(using: .evenOdd)
            ctx.restoreGState()
        }
        for a in list where !edits.contains(a.kind) && a.kind != .spotlight { draw(a, in: ctx) }
    }

    /// Device pixels per user-space unit (on screen this follows the zoom, so shadows keep their proportions).
    private static func deviceScale(_ ctx: CGContext) -> CGFloat {
        let m = ctx.userSpaceToDeviceSpaceTransform
        return max(0.01, hypot(m.a, m.b))
    }

    /// Soft shadow sized relative to the annotation (`unit` ≈ one point in image pixels).
    private static func setShadow(_ ctx: CGContext, unit: CGFloat, strength: CGFloat = 1) {
        let k = deviceScale(ctx) * unit
        // Shadow offsets are in device space, which is y-up: negative height = downwards.
        ctx.setShadow(offset: CGSize(width: 0, height: -1.5 * k), blur: 5 * k * strength,
                      color: CGColor(gray: 0, alpha: 0.35))
    }

    private static func fill(_ pts: [CGPoint], _ ctx: CGContext) {
        guard let f = pts.first else { return }
        ctx.move(to: f)
        for p in pts.dropFirst() { ctx.addLine(to: p) }
        ctx.closePath()
        ctx.fillPath()
    }

    func draw(_ a: Annotation, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setStrokeColor(a.color.cgColor)
        ctx.setFillColor(a.color.cgColor)
        ctx.setLineWidth(a.width)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        // ~1 pt in image pixels: strokes are created as points × scale, the default stroke is 4 pt.
        let unit = max(1, a.width / 4)
        let shadowed: Set<Annotation.Kind> = [.arrow, .line, .rectangle, .ellipse, .freehand, .marker, .text]
        if a.shadow, shadowed.contains(a.kind) { Self.setShadow(ctx, unit: unit) }
        switch a.kind {
        case .line:
            guard a.points.count >= 2 else { return }
            ctx.move(to: a.points[0]); ctx.addLine(to: a.points[1]); ctx.strokePath()
        case .arrow:
            guard a.points.count >= 2 else { return }
            if a.arrowStyle == .fat {
                ctx.setLineWidth(max(1, a.width * 0.3))
                let pts = ShapeGeometry.fatArrow(from: a.points[0], to: a.points[1], stroke: a.width)
                guard let f = pts.first else { return }
                // Fill + a thin stroke of the same color rounds the corners slightly.
                ctx.move(to: f)
                for p in pts.dropFirst() { ctx.addLine(to: p) }
                ctx.closePath()
                ctx.drawPath(using: .fillStroke)
            } else {
                drawThinArrow(from: a.points[0], to: a.points[1], width: a.width, ctx: ctx)
            }
        case .rectangle:
            let r = a.bounds
            let rad = min(a.width * 1.5 + 2, min(r.width, r.height) / 2)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil))
            ctx.strokePath()
        case .ellipse:
            ctx.strokeEllipse(in: a.bounds)
        case .freehand:
            guard let f = a.points.first else { return }
            ctx.move(to: f)
            for p in a.points.dropFirst() { ctx.addLine(to: p) }
            if a.points.count == 1 { ctx.addLine(to: f) }
            ctx.strokePath()
        case .highlighter:
            ctx.setBlendMode(.multiply)
            ctx.setFillColor(a.color.cgColor.copy(alpha: 0.5) ?? a.color.cgColor)
            let r = a.bounds
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: min(unit * 2, r.height / 2), cornerHeight: min(unit * 2, r.height / 2), transform: nil))
            ctx.fillPath()
        case .spotlight:
            // Drawn by `drawAll`; a lone spotlight (in-progress preview) just dims around itself.
            drawAll([a], in: ctx)
        case .erase:
            let r = a.bounds.integral.intersection(CGRect(origin: .zero, size: imageSize))
            guard r.width >= 1, r.height >= 1 else { return }
            ctx.setFillColor(surroundingColor(of: r))
            ctx.fill(r)
        case .pixelate, .blur:
            let r = a.bounds.integral.intersection(CGRect(origin: .zero, size: imageSize))
            guard r.width >= 2, r.height >= 2, let img = effect(a.kind, rect: r) else { return }
            ctx.interpolationQuality = .none
            Self.drawUpright(img, in: r, ctx: ctx)
        case .text:
            guard let p = a.points.first else { return }
            drawText(a.text, at: p, size: a.size, color: a.color, outline: true, ctx: ctx)
        case .marker:
            guard let c = a.points.first else { return }
            Self.fill(ShapeGeometry.markerPin(center: c, radius: a.size), ctx)
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            let label = "\(a.number)"
            let fs = a.size * (label.count > 1 ? 1.0 : 1.2)
            let sz = Self.measure(label, size: fs, bold: true)
            drawText(label, at: CGPoint(x: c.x - sz.width / 2, y: c.y - sz.height / 2), size: fs,
                     color: ShotColor(r: 1, g: 1, b: 1), outline: false, ctx: ctx)
        }
    }

    private func drawThinArrow(from s: CGPoint, to e: CGPoint, width: CGFloat, ctx: CGContext) {
        let angle = atan2(e.y - s.y, e.x - s.x)
        let len = hypot(e.x - s.x, e.y - s.y)
        let head = min(max(width * 4, 12), len * 0.6)
        let spread: CGFloat = .pi / 7
        let back = CGPoint(x: e.x - cos(angle) * head * 0.8, y: e.y - sin(angle) * head * 0.8)
        ctx.move(to: s); ctx.addLine(to: back); ctx.strokePath()
        ctx.move(to: e)
        ctx.addLine(to: CGPoint(x: e.x - cos(angle - spread) * head, y: e.y - sin(angle - spread) * head))
        ctx.addLine(to: CGPoint(x: e.x - cos(angle + spread) * head, y: e.y - sin(angle + spread) * head))
        ctx.closePath()
        ctx.fillPath()
    }

    // MARK: Text

    /// Bold, rounded system font (SF Pro Rounded) used for text annotations and marker numbers.
    private static func font(_ size: CGFloat, bold: Bool) -> CTFont {
        let base = NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
        let desc = base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor
        return (NSFont(descriptor: desc, size: size) ?? base) as CTFont
    }

    private static func line(_ s: String, size: CGFloat, bold: Bool, color: CGColor, strokeWidth: CGFloat = 0) -> CTLine {
        var attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font(size, bold: bold),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ]
        if strokeWidth > 0 {
            attrs[NSAttributedString.Key(kCTStrokeWidthAttributeName as String)] = strokeWidth
            attrs[NSAttributedString.Key(kCTStrokeColorAttributeName as String)] = color
        }
        return CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs))
    }

    /// Size of (possibly multi-line) text, used for layout and hit-testing.
    static func measure(_ text: String, size: CGFloat, bold: Bool = true) -> CGSize {
        let lines = text.components(separatedBy: "\n")
        var w: CGFloat = 0
        for l in lines {
            w = max(w, CGFloat(CTLineGetTypographicBounds(line(l, size: size, bold: bold, color: CGColor(gray: 0, alpha: 1)), nil, nil, nil)))
        }
        return CGSize(width: ceil(w), height: ceil(lineHeight(size, bold: bold) * CGFloat(lines.count)))
    }

    private static func lineHeight(_ size: CGFloat, bold: Bool) -> CGFloat {
        let f = font(size, bold: bold)
        return CTFontGetAscent(f) + CTFontGetDescent(f) + CTFontGetLeading(f)
    }

    /// Text in bold rounded type; `outline` adds a contrasting halo so it reads on any background.
    private func drawText(_ text: String, at p: CGPoint, size: CGFloat, color: ShotColor, outline: Bool, ctx: CGContext) {
        let f = Self.font(size, bold: true)
        let lh = Self.lineHeight(size, bold: true)
        let luminance = 0.299 * color.r + 0.587 * color.g + 0.114 * color.b
        let halo = luminance > 0.6 ? CGColor(gray: 0, alpha: 0.85) : CGColor(gray: 1, alpha: 1)
        ctx.saveGState()
        // Glyphs are drawn y-up: flip the text matrix for our y-down space.
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for (i, l) in text.components(separatedBy: "\n").enumerated() {
            let pos = CGPoint(x: p.x, y: p.y + CGFloat(i) * lh + CTFontGetAscent(f))
            if outline {
                // Stroke width is a percentage of the font size; the halo sits under the fill.
                ctx.textPosition = pos
                CTLineDraw(Self.line(l, size: size, bold: true, color: halo, strokeWidth: 22), ctx)
                ctx.setShadow(offset: .zero, blur: 0, color: nil)
            }
            ctx.textPosition = pos
            CTLineDraw(Self.line(l, size: size, bold: true, color: color.cgColor), ctx)
        }
        ctx.restoreGState()
    }

    // MARK: Effects

    private var eraseCache: [String: CGColor] = [:]

    /// Average color of the 2-px ring around `r` in the base image (Shottr's "smart erase" fill).
    private func surroundingColor(of r: CGRect) -> CGColor {
        let key = "\(r.minX),\(r.minY),\(r.width),\(r.height)"
        if let c = eraseCache[key] { return c }
        let outer = r.insetBy(dx: -2, dy: -2).intersection(CGRect(origin: .zero, size: imageSize))
        var color = CGColor(gray: 1, alpha: 1)
        if let crop = base.cropping(to: outer), let bmp = RGBABitmap(image: crop) {
            let inner = r.offsetBy(dx: -outer.minX, dy: -outer.minY)
            var sum = (0, 0, 0), n = 0
            for y in 0..<bmp.height {
                for x in 0..<bmp.width where !inner.contains(CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)) {
                    let c = bmp.rgb(x, y)
                    sum.0 += Int(c.r); sum.1 += Int(c.g); sum.2 += Int(c.b); n += 1
                }
            }
            if n > 0 {
                color = CGColor(srgbRed: CGFloat(sum.0) / CGFloat(n) / 255, green: CGFloat(sum.1) / CGFloat(n) / 255,
                                blue: CGFloat(sum.2) / CGFloat(n) / 255, alpha: 1)
            }
        }
        if eraseCache.count > 64 { eraseCache.removeAll() }
        eraseCache[key] = color
        return color
    }

    private func pixelated(_ r: CGRect) -> CGImage? {
        let block = ShapeGeometry.pixelBlock(for: r)
        let cols = max(1, Int((r.width / block).rounded(.up))), rows = max(1, Int((r.height / block).rounded(.up)))
        guard let crop = base.cropping(to: r), let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let small = CGContext(data: nil, width: cols, height: rows, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        small.interpolationQuality = .high
        small.draw(crop, in: CGRect(x: 0, y: 0, width: cols, height: rows))
        return small.makeImage()
    }

    private func effect(_ kind: Annotation.Kind, rect r: CGRect) -> CGImage? {
        let key = "\(kind.rawValue)|\(r.minX),\(r.minY),\(r.width),\(r.height)"
        if let c = effectCache[key] { return c }
        let h = CGFloat(base.height)
        // Core Image is y-up.
        let ciRect = CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
        let input = CIImage(cgImage: base).clampedToExtent()
        let output: CIImage?
        if kind == .pixelate {
            // Average each block (downscale), then show it with hard edges: unlike CIPixellate, which samples
            // one pixel per block, the result has no stray sharp details and text is unreadable.
            guard let img = pixelated(r) else { return nil }
            if effectCache.count > 64 { effectCache.removeAll() }
            effectCache[key] = img
            return img
        } else {
            let f = CIFilter(name: "CIGaussianBlur")
            f?.setValue(input, forKey: kCIInputImageKey)
            f?.setValue(max(8, min(r.width, r.height) / 12), forKey: kCIInputRadiusKey)
            output = f?.outputImage
        }
        guard let out = output, let img = ci.createCGImage(out.cropped(to: ciRect), from: ciRect) else { return nil }
        if effectCache.count > 64 { effectCache.removeAll() }
        effectCache[key] = img
        return img
    }
}
