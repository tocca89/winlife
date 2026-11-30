import AppKit

/// The editor's drawing surface. Its **bounds are image pixels** (top-left origin, flipped) while its frame is in
/// points, so the scroll view's magnification zooms and every mouse location is already an image pixel.
final class EditorCanvas: NSView, NSTextFieldDelegate {
    let renderer: AnnotationRenderer
    /// Pixels per point of the source display (2 on Retina): used to size strokes and text consistently.
    let imageScale: CGFloat
    private(set) var doc = AnnotationDocument()

    var tool: EditorTool = .arrow { didSet { endTextEditing(); selectedID = nil; measureLine = nil; span = nil; needsDisplay = true; window?.invalidateCursorRects(for: self) } }
    var color: ShotColor = .red
    /// Stroke width in points (converted to pixels with `imageScale`).
    var strokeWidth: CGFloat = 4
    /// Drop shadows on new annotations (popover toggle).
    var shadows = true
    var arrowStyle: ArrowStyle = .fat

    /// Applies the current style options to a new annotation.
    private func styled(_ a: Annotation) -> Annotation {
        var a = a
        a.shadow = shadows
        a.arrowStyle = arrowStyle
        return a
    }

    /// Called after every document change (toolbar state, title).
    var onChange: (() -> Void)?
    /// Readout for the status bar (measurements, eyedropper, zoom).
    var onStatus: ((String) -> Void)?
    /// Pixel under the cursor (image pixel coordinates and its sRGB color), nil when outside.
    var onHover: ((ColorValue?) -> Void)?
    /// Tab: copy the hovered pixel's color.
    var onTab: (() -> Void)?

    private var inProgress: Annotation?
    private var selectedID: UUID?
    private var moveStart: CGPoint?
    private var moveDelta: CGVector = .zero
    private var cropDrag: (CGPoint, CGPoint)?
    private var measureLine: (CGPoint, CGPoint)?
    private var span: Measure.Span?
    private var hover: CGPoint?
    private var textField: NSTextField?
    private var textOrigin: CGPoint = .zero
    private var bitmapCache: RGBABitmap?

    init(image: CGImage, scale: CGFloat) {
        renderer = AnnotationRenderer(base: image)
        imageScale = max(1, scale)
        let px = CGSize(width: image.width, height: image.height)
        super.init(frame: CGRect(x: 0, y: 0, width: px.width / imageScale, height: px.height / imageScale))
        bounds = CGRect(origin: .zero, size: px)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var bitmap: RGBABitmap? {
        if bitmapCache == nil { bitmapCache = RGBABitmap(image: renderer.base) }
        return bitmapCache
    }

    /// Image pixels per on-screen point at the current zoom (for hit tolerance and label sizes).
    var pixelsPerScreenPoint: CGFloat {
        let mag = enclosingScrollView?.magnification ?? 1
        return (bounds.width / max(1, frame.width)) / max(0.01, mag)
    }

    // MARK: Document

    func undo() { endTextEditing(); doc.undo(); selectedID = nil; changed() }
    func redo() { endTextEditing(); doc.redo(); selectedID = nil; changed() }

    func deleteSelection() {
        guard let id = selectedID else { return }
        doc.remove(id: id)
        selectedID = nil
        changed()
    }

    /// Applies a document change (one undo step) and refreshes.
    func mutateDocument(_ body: (inout AnnotationDocument) -> Void) {
        endTextEditing()
        body(&doc)
        changed()
    }

    func flattened() -> CGImage? {
        endTextEditing()
        return renderer.flatten(doc)
    }

    private func changed() {
        needsDisplay = true
        onChange?()
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        // 1 image pixel = 1 device pixel at 100 % (canvas frame = pixels / capture scale). Exact or ≥ 2× zoom: no
        // resampling (crisp pixels); otherwise high-quality filtering for zoomed-out views.
        let devicePerImagePixel = (window?.backingScaleFactor ?? imageScale) / pixelsPerScreenPoint
        ctx.interpolationQuality = devicePerImagePixel >= 1.99 || abs(devicePerImagePixel - 1) < 0.01 ? .none : .high
        AnnotationRenderer.drawUpright(renderer.base, in: bounds, ctx: ctx)
        var list = doc.annotations.map { $0.id == selectedID && moveDelta != .zero ? $0.moved(by: moveDelta) : $0 }
        if let a = inProgress {
            if a.kind == .pixelate || a.kind == .blur || a.kind == .erase { dashed(a.bounds, ctx) } else { list.append(a) }
        }
        renderer.drawAll(list, in: ctx)
        if let id = selectedID, let a = doc.annotations.first(where: { $0.id == id }) {
            dashed(a.moved(by: moveDelta).bounds.insetBy(dx: -4 * pixelsPerScreenPoint, dy: -4 * pixelsPerScreenPoint), ctx)
        }
        drawCrop(ctx)
        drawMeasure(ctx)
        drawEyedropper(ctx)
    }

    private func dashed(_ r: CGRect, _ ctx: CGContext) {
        let u = pixelsPerScreenPoint
        ctx.saveGState()
        ctx.setLineWidth(1.5 * u)
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
        ctx.stroke(r)
        ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
        ctx.setLineDash(phase: 0, lengths: [5 * u, 4 * u])
        ctx.stroke(r)
        ctx.restoreGState()
    }

    private func drawCrop(_ ctx: CGContext) {
        let r: CGRect? = cropDrag.map { ShotGeometry.selection(from: $0.0, to: $0.1, clampedTo: bounds) } ?? doc.crop
        guard let r else { return }
        ctx.saveGState()
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.5))
        ctx.addRect(bounds); ctx.addRect(r)
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()
        dashed(r, ctx)
        if cropDrag != nil { badge("\(Int(r.width)) × \(Int(r.height)) px", at: CGPoint(x: r.minX, y: r.maxY + 6 * pixelsPerScreenPoint)) }
    }

    private func drawMeasure(_ ctx: CGContext) {
        let u = pixelsPerScreenPoint
        ctx.saveGState()
        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 0.1, blue: 0.6, alpha: 1))
        ctx.setLineWidth(1.5 * u)
        if let (a, b) = measureLine {
            ctx.move(to: a); ctx.addLine(to: b); ctx.strokePath()
            for p in [a, b] { ctx.strokeEllipse(in: CGRect(x: p.x - 3 * u, y: p.y - 3 * u, width: 6 * u, height: 6 * u)) }
            badge(Measure.distance(a, b).label, at: CGPoint(x: (a.x + b.x) / 2 + 8 * u, y: (a.y + b.y) / 2 + 8 * u))
        }
        if let s = span {
            let y = CGFloat(s.top + s.bottom + 1) / 2, x = CGFloat(s.left + s.right + 1) / 2
            let h0 = CGPoint(x: CGFloat(s.left), y: y), h1 = CGPoint(x: CGFloat(s.right + 1), y: y)
            let v0 = CGPoint(x: x, y: CGFloat(s.top)), v1 = CGPoint(x: x, y: CGFloat(s.bottom + 1))
            ctx.move(to: h0); ctx.addLine(to: h1)
            ctx.move(to: v0); ctx.addLine(to: v1)
            // End ticks
            for p in [h0, h1] { ctx.move(to: CGPoint(x: p.x, y: p.y - 5 * u)); ctx.addLine(to: CGPoint(x: p.x, y: p.y + 5 * u)) }
            for p in [v0, v1] { ctx.move(to: CGPoint(x: p.x - 5 * u, y: p.y)); ctx.addLine(to: CGPoint(x: p.x + 5 * u, y: p.y)) }
            ctx.strokePath()
            badge("\(s.width) × \(s.height) px", at: CGPoint(x: x + 8 * u, y: y + 8 * u))
        }
        ctx.restoreGState()
    }

    private func drawEyedropper(_ ctx: CGContext) {
        guard tool == .eyedropper, let p = hover, let bmp = bitmap else { return }
        let px = ShotGeometry.pixelIndex(fromPoint: p, scale: 1, width: bmp.width, height: bmp.height)
        let c = bmp.color(px.x, px.y)
        let u = pixelsPerScreenPoint
        let sw = CGRect(x: p.x + 14 * u, y: p.y + 14 * u, width: 22 * u, height: 22 * u)
        ctx.setFillColor(CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1))
        ctx.fill(sw)
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 1)); ctx.setLineWidth(2 * u); ctx.stroke(sw)
        badge("\(c.hex())  \(px.x), \(px.y)", at: CGPoint(x: sw.maxX + 6 * u, y: sw.minY + 2 * u))
    }

    /// Text label with a dark background, constant on-screen size whatever the zoom.
    private func badge(_ s: String, at p: CGPoint) {
        let u = pixelsPerScreenPoint
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11 * u, weight: .semibold),
                                                    .foregroundColor: NSColor.white]
        let size = (s as NSString).size(withAttributes: attrs)
        let bg = CGRect(x: p.x, y: p.y, width: size.width + 10 * u, height: size.height + 4 * u)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: bg, xRadius: 4 * u, yRadius: 4 * u).fill()
        (s as NSString).draw(at: CGPoint(x: p.x + 5 * u, y: p.y + 2 * u), withAttributes: attrs)
    }

    // MARK: Cursor & hover

    override func resetCursorRects() {
        let c: NSCursor = switch tool {
        case .select: .arrow
        case .text: .iBeam
        default: .crosshair
        }
        addCursorRect(visibleRect, cursor: c)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for t in trackingAreas { removeTrackingArea(t) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard bounds.contains(p), let bmp = bitmap else { mouseExited(with: event); return }
        hover = p
        let px = ShotGeometry.pixelIndex(fromPoint: p, scale: 1, width: bmp.width, height: bmp.height)
        onHover?(bmp.color(px.x, px.y))
        if tool == .eyedropper { needsDisplay = true }
    }

    override func mouseExited(with event: NSEvent) {
        hover = nil
        onHover?(nil)
        if tool == .eyedropper { needsDisplay = true }
    }

    /// Color of the pixel under the cursor.
    var hoveredColor: ColorValue? {
        guard let p = hover, let bmp = bitmap else { return nil }
        let px = ShotGeometry.pixelIndex(fromPoint: p, scale: 1, width: bmp.width, height: bmp.height)
        return bmp.color(px.x, px.y)
    }

    // MARK: Mouse

    private func point(_ e: NSEvent) -> CGPoint {
        let p = convert(e.locationInWindow, from: nil)
        return CGPoint(x: min(max(p.x, 0), bounds.width), y: min(max(p.y, 0), bounds.height))
    }

    private var pxWidth: CGFloat { strokeWidth * imageScale }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = point(event)
        if textField != nil { endTextEditing(); return }
        switch tool {
        case .select:
            let hit = doc.hit(p, tolerance: 5 * pixelsPerScreenPoint)
            selectedID = hit?.id
            moveStart = hit == nil ? nil : p
            moveDelta = .zero
        case .arrow, .line, .rectangle, .ellipse, .highlighter, .pixelate, .blur, .spotlight, .erase:
            let kind: Annotation.Kind = switch tool {
            case .arrow: .arrow
            case .line: .line
            case .rectangle: .rectangle
            case .ellipse: .ellipse
            case .highlighter: .highlighter
            case .pixelate: .pixelate
            case .spotlight: .spotlight
            case .erase: .erase
            default: .blur
            }
            inProgress = styled(Annotation(kind: kind, points: [p, p], color: tool == .highlighter && color == .red ? .yellow : color,
                                           width: pxWidth))
        case .freehand:
            inProgress = styled(Annotation(kind: .freehand, points: [p], color: color, width: pxWidth))
        case .marker:
            doc.add(styled(Annotation(kind: .marker, points: [p], color: color, width: pxWidth,
                                      size: Self.markerRadius(stroke: strokeWidth, scale: imageScale))))
            changed()
        case .text:
            beginTextEditing(at: p)
        case .crop:
            cropDrag = (p, p)
        case .measure:
            measureLine = (p, p)
            span = nil
        case .eyedropper:
            copyColor(at: p)
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let p = point(event)
        switch tool {
        case .select:
            if let s = moveStart { moveDelta = CGVector(dx: p.x - s.x, dy: p.y - s.y) }
        case .freehand:
            inProgress?.points.append(p)
        case .crop:
            if let c = cropDrag { cropDrag = (c.0, p) }
        case .measure:
            if let m = measureLine {
                measureLine = (m.0, p)
                onStatus?(Measure.distance(m.0, p).label)
            }
        default:
            if var a = inProgress, a.points.count >= 2 {
                a.points[1] = event.modifierFlags.contains(.shift) ? constrained(from: a.points[0], to: p, kind: a.kind) : p
                inProgress = a
            }
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let tiny = 3 * pixelsPerScreenPoint
        switch tool {
        case .select:
            if let id = selectedID, moveDelta != .zero, let a = doc.annotations.first(where: { $0.id == id }) {
                doc.replace(a.moved(by: moveDelta))
                changed()
            }
            moveStart = nil
            moveDelta = .zero
        case .crop:
            if let c = cropDrag {
                let r = ShotGeometry.selection(from: c.0, to: c.1, clampedTo: bounds).integral
                doc.setCrop(r.width > tiny && r.height > tiny ? r : nil)
                changed()
            }
            cropDrag = nil
        case .measure:
            if let m = measureLine, hypot(m.1.x - m.0.x, m.1.y - m.0.y) < tiny {
                measureLine = nil
                autoMeasure(at: m.0)
            }
        default:
            if var a = inProgress {
                let b = a.bounds
                let big = a.kind == .freehand || max(b.width, b.height) > tiny
                if a.kind == .arrow || a.kind == .line { a.points = Array(a.points.prefix(2)) }
                if big { doc.add(a); changed() }
            }
            inProgress = nil
        }
        needsDisplay = true
    }

    /// Shift: lines snap to 45°, boxes become squares.
    private func constrained(from s: CGPoint, to p: CGPoint, kind: Annotation.Kind) -> CGPoint {
        let dx = p.x - s.x, dy = p.y - s.y
        switch kind {
        case .arrow, .line:
            let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
            let len = hypot(dx, dy)
            return CGPoint(x: s.x + cos(angle) * len, y: s.y + sin(angle) * len)
        default:
            let m = max(abs(dx), abs(dy))
            return CGPoint(x: s.x + (dx < 0 ? -m : m), y: s.y + (dy < 0 ? -m : m))
        }
    }

    private func autoMeasure(at p: CGPoint) {
        guard let bmp = bitmap else { return }
        let px = ShotGeometry.pixelIndex(fromPoint: p, scale: 1, width: bmp.width, height: bmp.height)
        span = Measure.autoSpan(in: bmp, x: px.x, y: px.y)
        if let s = span { onStatus?(L("Misura automatica: %d × %d px", s.width, s.height)) }
    }

    private func copyColor(at p: CGPoint) {
        guard let bmp = bitmap else { return }
        let px = ShotGeometry.pixelIndex(fromPoint: p, scale: 1, width: bmp.width, height: bmp.height)
        let hex = bmp.color(px.x, px.y).hex()
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(hex, forType: .string)
        HUD.shared.success(L("Copiato: %@", hex), urls: [])
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        switch Int(event.keyCode) {
        case 51, 117: // Delete, Forward delete
            deleteSelection()
            return
        case 48: // Tab
            onTab?()
            return
        case 53: // Esc
            selectedID = nil; measureLine = nil; span = nil; needsDisplay = true
            return
        default: break
        }
        guard mods.isEmpty, let ch = event.charactersIgnoringModifiers?.lowercased().first else {
            super.keyDown(with: event); return
        }
        let map: [Character: EditorTool] = ["v": .select, "a": .arrow, "l": .line, "r": .rectangle, "o": .ellipse,
                                            "f": .freehand, "t": .text, "n": .marker, "h": .highlighter, "p": .pixelate,
                                            "b": .blur, "c": .crop, "m": .measure, "i": .eyedropper, "s": .spotlight,
                                            "e": .erase]
        if let t = map[ch] { tool = t; onChange?() } else { super.keyDown(with: event) }
    }

    // MARK: Text

    static let defaultStroke: CGFloat = 4
    /// Marker radius in pixels for a stroke width in points.
    static func markerRadius(stroke: CGFloat, scale: CGFloat) -> CGFloat { (2 * stroke + 7) * scale }
    /// Text size in pixels for a stroke width in points.
    static func fontSize(stroke: CGFloat, scale: CGFloat) -> CGFloat { (10 + 2.5 * stroke) * scale }

    private var fontSize: CGFloat { Self.fontSize(stroke: strokeWidth, scale: imageScale) }

    private func beginTextEditing(at p: CGPoint) {
        let f = NSTextField(string: "")
        let bold = NSFont.systemFont(ofSize: fontSize, weight: .bold)
        f.font = NSFont(descriptor: bold.fontDescriptor.withDesign(.rounded) ?? bold.fontDescriptor, size: fontSize) ?? bold
        f.textColor = NSColor(srgbRed: color.r, green: color.g, blue: color.b, alpha: 1)
        f.isBordered = true
        f.drawsBackground = true
        f.backgroundColor = NSColor.white.withAlphaComponent(0.85)
        f.focusRingType = .none
        f.placeholderString = L("Testo")
        f.delegate = self
        f.frame = CGRect(x: p.x, y: p.y, width: max(fontSize * 10, 200), height: fontSize * 1.5)
        addSubview(f)
        textField = f
        textOrigin = p
        window?.makeFirstResponder(f)
    }

    func controlTextDidEndEditing(_ obj: Notification) { endTextEditing() }

    func endTextEditing() {
        guard let f = textField else { return }
        textField = nil
        let s = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        f.removeFromSuperview()
        window?.makeFirstResponder(self)
        guard !s.isEmpty else { return }
        doc.add(styled(Annotation(kind: .text, points: [textOrigin], color: color, width: pxWidth, text: s, size: fontSize,
                                  textSize: AnnotationRenderer.measure(s, size: fontSize))))
        changed()
    }
}
