import AppKit

/// The editor's drawing surface and the scroll view's document view.
///
/// Its **bounds are image pixels** (top-left origin, flipped) and extend beyond the image on every side
/// (`CanvasGeometry.world`), so annotations can be drawn outside the screenshot as in Shottr. The frame is in points
/// (pixels / capture scale): magnification 1 shows 1 image pixel per device pixel on the capture's display.
final class EditorCanvas: NSView, NSTextFieldDelegate {
    let renderer: AnnotationRenderer
    /// Pixels per point of the source display (2 on Retina): used to size strokes and text consistently.
    let imageScale: CGFloat
    let world: CGRect
    private(set) var doc = AnnotationDocument()

    var tool: EditorTool = .arrow {
        didSet {
            endTextEditing()
            if tool != .select { selectedID = nil }
            measureLine = nil; span = nil; pendingCrop = nil
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }
    var color: ShotColor = .red
    /// Stroke width in points (converted to pixels with `imageScale`).
    var strokeWidth: CGFloat = 4
    /// Drop shadows on new annotations (popover toggle).
    var shadows = true
    var arrowStyle: ArrowStyle = .fat

    /// Called after every document change (toolbar state, autosave).
    var onChange: (() -> Void)?
    /// Called when the selection changes (the popover then edits the selected annotation).
    var onSelection: (() -> Void)?
    /// Pixel color under the cursor, nil when outside the image.
    var onHover: ((ColorValue?) -> Void)?
    /// Tab: copy the hovered pixel's color.
    var onTab: (() -> Void)?
    /// Esc with nothing selected or pending: the window closes (edits are autosaved).
    var onEscapeClose: (() -> Void)?
    /// A crop was applied or removed: the controller re-fits the view.
    var onCropApplied: (() -> Void)?

    private var inProgress: Annotation?
    private(set) var selectedID: UUID? { didSet { if selectedID != oldValue { onSelection?() } } }
    private var moveStart: CGPoint?
    private var moveDelta: CGVector = .zero
    private var handleDrag: (Handles.Handle, Annotation)?
    /// Crop rectangle being chosen (not applied yet: Return / double-click applies, Esc cancels).
    private(set) var pendingCrop: CGRect?
    private var cropAnchor: CGPoint?
    private var measureLine: (CGPoint, CGPoint)?
    private var span: Measure.Span?
    private var hover: CGPoint?
    private var textField: NSTextField?
    private var textOrigin: CGPoint = .zero
    /// Text annotation being edited again (double-click), replaced on commit.
    private var editingText: Annotation?
    private var bitmapCache: RGBABitmap?

    init(image: CGImage, scale: CGFloat) {
        renderer = AnnotationRenderer(base: image)
        imageScale = max(1, scale)
        world = CanvasGeometry.world(imageSize: CGSize(width: image.width, height: image.height), scale: imageScale)
        renderer.world = world
        super.init(frame: CGRect(x: 0, y: 0, width: world.width / imageScale, height: world.height / imageScale))
        bounds = world
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var imageRect: CGRect { CGRect(origin: .zero, size: renderer.imageSize) }
    /// What is visible / exported: the crop, else the image.
    var contentRect: CGRect { doc.crop ?? imageRect }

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

    func undo() { endTextEditing(); let c = doc.crop; doc.undo(); selectedID = nil; changed(cropWas: c) }
    func redo() { endTextEditing(); let c = doc.crop; doc.redo(); selectedID = nil; changed(cropWas: c) }

    func deleteSelection() {
        guard let id = selectedID else { return }
        doc.remove(id: id)
        selectedID = nil
        changed()
    }

    /// ⌘D: copy of the selection, slightly offset (markers get the next number).
    func duplicateSelection() {
        guard let a = selected else { return }
        var copy = a.moved(by: CGVector(dx: 20 * imageScale, dy: 20 * imageScale))
        copy.id = UUID()
        doc.add(copy)
        selectedID = doc.annotations.last?.id
        changed()
    }

    var selected: Annotation? { selectedID.flatMap { id in doc.annotations.first { $0.id == id } } }

    /// Applies the popover's style to the selected annotation (one undo step).
    func applyStyleToSelection(color: ShotColor, width: CGFloat, shadows: Bool, arrowStyle: ArrowStyle) {
        guard var a = selected else { return }
        a.color = color
        a.shadow = shadows
        a.arrowStyle = arrowStyle
        let px = width * imageScale
        switch a.kind {
        case .marker:
            let center = a.points.first ?? .zero
            a.size = Self.markerRadius(stroke: width, scale: imageScale)
            a.points = [center]
        case .text:
            a.size = Self.fontSize(stroke: width, scale: imageScale)
            a.textSize = AnnotationRenderer.measure(a.text, size: a.size)
        default: break
        }
        a.width = px
        doc.replace(a)
        changed()
    }

    /// Applies a document change (one undo step) and refreshes.
    func mutateDocument(_ body: (inout AnnotationDocument) -> Void) {
        endTextEditing()
        let c = doc.crop
        body(&doc)
        changed(cropWas: c)
    }

    func flattened() -> CGImage? {
        endTextEditing()
        return renderer.flatten(doc)
    }

    private func changed(cropWas: CGRect?? = .none) {
        needsDisplay = true
        onChange?()
        if case .some(let old) = cropWas, old != doc.crop { onCropApplied?() }
    }

    // MARK: Crop

    /// Return / double-click: crop to the pending selection.
    func applyPendingCrop() {
        guard let r = pendingCrop?.integral, r.width >= 2, r.height >= 2 else { return }
        pendingCrop = nil
        let old = doc.crop
        doc.setCrop(r)
        selectedID = nil
        changed(cropWas: old)
    }

    func cancelPendingCrop() {
        pendingCrop = nil
        cropAnchor = nil
        needsDisplay = true
    }

    // MARK: Drawing

    /// Light neutral (dark gray in Dark Mode) behind the screenshot.
    static let background = NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.13, alpha: 1) : NSColor(white: 0.96, alpha: 1)
    }
    private static let checker = NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.03) : NSColor(white: 0, alpha: 0.03)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let u = pixelsPerScreenPoint
        drawBackground(dirtyRect, u: u)
        let content = contentRect
        if doc.backdrop {
            let pad = AnnotationRenderer.backdropPadding(for: content.size)
            AnnotationRenderer.drawBackdropGradient(in: content.insetBy(dx: -pad, dy: -pad), ctx: ctx)
        }
        // Soft drop shadow under the screenshot.
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -3), blur: 18, color: NSColor.black.withAlphaComponent(0.28).cgColor)
        NSColor.white.setFill()
        ctx.fill(content)
        ctx.restoreGState()

        // 1 image pixel = 1 device pixel at 100 %. Exact or ≥ 2× zoom: no resampling (crisp pixels);
        // otherwise high-quality filtering for zoomed-out views.
        let devicePerImagePixel = (window?.backingScaleFactor ?? imageScale) / u
        ctx.saveGState()
        ctx.interpolationQuality = devicePerImagePixel >= 1.99 || abs(devicePerImagePixel - 1) < 0.01 ? .none : .high
        if doc.crop != nil { ctx.clip(to: content) }
        AnnotationRenderer.drawUpright(renderer.base, in: imageRect, ctx: ctx)
        ctx.interpolationQuality = .high
        var list = doc.annotations.map { a -> Annotation in
            guard a.id == selectedID else { return a }
            if let (h, original) = handleDrag, let p = hover { return Handles.apply(h, to: original, at: p) }
            return moveDelta != .zero ? a.moved(by: moveDelta) : a
        }
        if let id = editingText?.id { list.removeAll { $0.id == id } }
        if let a = inProgress {
            if a.kind == .pixelate || a.kind == .blur || a.kind == .erase { dashed(a.bounds, ctx) } else { list.append(a) }
        }
        renderer.drawAll(list, in: ctx)
        ctx.restoreGState()

        if let a = list.first(where: { $0.id == selectedID }) { drawSelection(a, ctx) }
        drawPendingCrop(ctx)
        drawMeasure(ctx)
        drawEyedropper(ctx)
    }

    private func drawBackground(_ r: CGRect, u: CGFloat) {
        Self.background.setFill()
        r.fill()
        let cell = 12 * u
        Self.checker.setFill()
        let x0 = Int((r.minX / cell).rounded(.down)), x1 = Int((r.maxX / cell).rounded(.up))
        let y0 = Int((r.minY / cell).rounded(.down)), y1 = Int((r.maxY / cell).rounded(.up))
        guard (x1 - x0) * (y1 - y0) < 40_000 else { return }
        for y in y0..<y1 { for x in x0..<x1 where (x + y) & 1 == 0 {
            CGRect(x: CGFloat(x) * cell, y: CGFloat(y) * cell, width: cell, height: cell).fill()
        } }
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

    private func drawSelection(_ a: Annotation, _ ctx: CGContext) {
        let u = pixelsPerScreenPoint
        let hs = Handles.handles(for: a)
        if hs.isEmpty || a.kind == .arrow || a.kind == .line {
            dashed(CanvasGeometry.extent(of: a).insetBy(dx: -2 * u, dy: -2 * u), ctx)
        } else {
            dashed(a.bounds, ctx)
        }
        for (_, p) in hs {
            let r = CGRect(x: p.x - 4.5 * u, y: p.y - 4.5 * u, width: 9 * u, height: 9 * u)
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fillEllipse(in: r)
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(1.5 * u)
            ctx.strokeEllipse(in: r)
        }
    }

    private func drawPendingCrop(_ ctx: CGContext) {
        guard let r = pendingCrop else { return }
        let u = pixelsPerScreenPoint
        ctx.saveGState()
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.45))
        ctx.addRect(contentRect); ctx.addRect(r)
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()
        dashed(r, ctx)
        badge(L("%d × %d px · Invio per ritagliare", Int(r.width), Int(r.height)), at: CGPoint(x: r.minX, y: r.maxY + 6 * u))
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
            for p in [h0, h1] { ctx.move(to: CGPoint(x: p.x, y: p.y - 5 * u)); ctx.addLine(to: CGPoint(x: p.x, y: p.y + 5 * u)) }
            for p in [v0, v1] { ctx.move(to: CGPoint(x: p.x - 5 * u, y: p.y)); ctx.addLine(to: CGPoint(x: p.x + 5 * u, y: p.y)) }
            ctx.strokePath()
            badge("\(s.width) × \(s.height) px", at: CGPoint(x: x + 8 * u, y: y + 8 * u))
        }
        ctx.restoreGState()
    }

    private func drawEyedropper(_ ctx: CGContext) {
        guard tool == .eyedropper, let p = hover, let c = color(at: p) else { return }
        let u = pixelsPerScreenPoint
        let sw = CGRect(x: p.x + 14 * u, y: p.y + 14 * u, width: 22 * u, height: 22 * u)
        ctx.setFillColor(CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1))
        ctx.fill(sw)
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 1)); ctx.setLineWidth(2 * u); ctx.stroke(sw)
        badge("\(c.hex())  \(Int(p.x)), \(Int(p.y))", at: CGPoint(x: sw.maxX + 6 * u, y: sw.minY + 2 * u))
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

    private func color(at p: CGPoint) -> ColorValue? {
        guard contentRect.contains(p), let bmp = bitmap else { return nil }
        let px = ShotGeometry.pixelIndex(fromPoint: p, scale: 1, width: bmp.width, height: bmp.height)
        return bmp.color(px.x, px.y)
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        hover = p
        onHover?(color(at: p))
        if tool == .eyedropper { needsDisplay = true }
    }

    override func mouseExited(with event: NSEvent) {
        hover = nil
        onHover?(nil)
        if tool == .eyedropper { needsDisplay = true }
    }

    /// Color of the pixel under the cursor.
    var hoveredColor: ColorValue? { hover.flatMap(color(at:)) }

    // MARK: Mouse

    private func point(_ e: NSEvent) -> CGPoint {
        let p = convert(e.locationInWindow, from: nil)
        return CGPoint(x: min(max(p.x, world.minX), world.maxX), y: min(max(p.y, world.minY), world.maxY))
    }

    private func clampedToContent(_ p: CGPoint) -> CGPoint {
        let c = contentRect
        return CGPoint(x: min(max(p.x, c.minX), c.maxX), y: min(max(p.y, c.minY), c.maxY))
    }

    private var pxWidth: CGFloat { strokeWidth * imageScale }

    /// Applies the current style options to a new annotation.
    private func styled(_ a: Annotation) -> Annotation {
        var a = a
        a.shadow = shadows
        a.arrowStyle = arrowStyle
        return a
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = point(event)
        hover = p
        if textField != nil { endTextEditing(); return }
        let tol = 5 * pixelsPerScreenPoint

        // Handles of the current selection win over everything (any tool).
        if let a = selected, let h = Handles.hit(p, on: a, radius: 7 * pixelsPerScreenPoint) {
            handleDrag = (h, a)
            return
        }
        if event.clickCount == 2 {
            if let r = pendingCrop, r.contains(p) { applyPendingCrop(); return }
            if let t = doc.hit(p, tolerance: tol), t.kind == .text, tool == .select || tool == .text {
                beginTextEditing(editing: t)
                return
            }
        }
        switch tool {
        case .select, .crop:
            if tool == .select, let hit = doc.hit(p, tolerance: tol) {
                selectedID = hit.id
                moveStart = p
                moveDelta = .zero
                pendingCrop = nil
            } else if let r = pendingCrop, r.contains(p) {
                // Click inside the pending crop: keep it (double-click applies).
            } else {
                selectedID = nil
                cropAnchor = clampedToContent(p)
                pendingCrop = nil
            }
        case .arrow, .line, .rectangle, .ellipse, .highlighter, .pixelate, .blur, .spotlight, .erase:
            selectedID = nil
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
            selectedID = nil
            inProgress = styled(Annotation(kind: .freehand, points: [p], color: color, width: pxWidth))
        case .marker:
            doc.add(styled(Annotation(kind: .marker, points: [p], color: color, width: pxWidth,
                                      size: Self.markerRadius(stroke: strokeWidth, scale: imageScale))))
            selectedID = nil
            changed()
        case .text:
            if let t = doc.hit(p, tolerance: tol), t.kind == .text { beginTextEditing(editing: t) } else { beginTextEditing(at: p) }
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
        hover = p
        if handleDrag != nil { needsDisplay = true; return }
        switch tool {
        case .select, .crop:
            if let s = moveStart {
                moveDelta = CGVector(dx: p.x - s.x, dy: p.y - s.y)
            } else if let a = cropAnchor {
                pendingCrop = ShotGeometry.selection(from: a, to: clampedToContent(p), clampedTo: contentRect)
            }
        case .freehand:
            inProgress?.points.append(p)
        case .measure:
            if let m = measureLine { measureLine = (m.0, p) }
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
        if let (h, original) = handleDrag {
            handleDrag = nil
            doc.replace(Handles.apply(h, to: original, at: point(event)))
            changed()
            return
        }
        switch tool {
        case .select, .crop:
            if let id = selectedID, moveDelta != .zero, let a = doc.annotations.first(where: { $0.id == id }) {
                doc.replace(a.moved(by: moveDelta))
                changed()
            }
            moveStart = nil
            moveDelta = .zero
            cropAnchor = nil
            if let r = pendingCrop, r.width < tiny || r.height < tiny { pendingCrop = nil }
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
        guard imageRect.contains(p), let bmp = bitmap else { return }
        let px = ShotGeometry.pixelIndex(fromPoint: p, scale: 1, width: bmp.width, height: bmp.height)
        span = Measure.autoSpan(in: bmp, x: px.x, y: px.y)
    }

    private func copyColor(at p: CGPoint) {
        guard let c = color(at: p) else { return }
        let hex = c.hex()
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
        case 36, 76: // Return / Enter: apply the pending crop
            if pendingCrop != nil { applyPendingCrop(); return }
        case 53: // Esc: cancel what's in progress; with nothing in progress, close the editor (like Shottr)
            if pendingCrop != nil { cancelPendingCrop(); return }
            if selectedID != nil || measureLine != nil || span != nil {
                selectedID = nil; measureLine = nil; span = nil; needsDisplay = true
                return
            }
            onEscapeClose?()
            return
        case 123...126: // arrows nudge the selection
            guard selectedID != nil, mods.isEmpty else { super.keyDown(with: event); return }
            let step: CGFloat = (event.modifierFlags.contains(.shift) ? 10 : 1) * imageScale
            let d: CGVector = switch Int(event.keyCode) {
            case 123: CGVector(dx: -step, dy: 0)
            case 124: CGVector(dx: step, dy: 0)
            case 125: CGVector(dx: 0, dy: step)
            default: CGVector(dx: 0, dy: -step)
            }
            if let a = selected { doc.replace(a.moved(by: d)); changed() }
            return
        default: break
        }
        guard mods.isEmpty, let ch = event.charactersIgnoringModifiers?.lowercased().first else {
            super.keyDown(with: event); return
        }
        if let t = Self.toolKeys.first(where: { $0.value == ch })?.key { tool = t; onChange?() } else { super.keyDown(with: event) }
    }

    /// Single-key tool shortcuts (shown in the tooltips).
    static let toolKeys: [EditorTool: Character] = [
        .select: "v", .text: "t", .measure: "m", .rectangle: "r", .spotlight: "s", .freehand: "f", .arrow: "a", .erase: "e",
        .blur: "b", .highlighter: "h", .pixelate: "p", .marker: "n", .ellipse: "o", .line: "l", .crop: "c", .eyedropper: "i",
    ]

    // MARK: Text

    static let defaultStroke: CGFloat = 4
    /// Marker radius in pixels for a stroke width in points.
    static func markerRadius(stroke: CGFloat, scale: CGFloat) -> CGFloat { (2 * stroke + 7) * scale }
    /// Text size in pixels for a stroke width in points.
    static func fontSize(stroke: CGFloat, scale: CGFloat) -> CGFloat { (10 + 2.5 * stroke) * scale }

    private var fontSize: CGFloat { Self.fontSize(stroke: strokeWidth, scale: imageScale) }

    private func beginTextEditing(at p: CGPoint, text: String = "", size: CGFloat? = nil, color c: ShotColor? = nil) {
        let fs = size ?? fontSize
        let col = c ?? color
        let f = NSTextField(string: text)
        let bold = NSFont.systemFont(ofSize: fs, weight: .bold)
        f.font = NSFont(descriptor: bold.fontDescriptor.withDesign(.rounded) ?? bold.fontDescriptor, size: fs) ?? bold
        f.textColor = NSColor(srgbRed: col.r, green: col.g, blue: col.b, alpha: 1)
        f.isBordered = true
        f.drawsBackground = true
        f.backgroundColor = NSColor.white.withAlphaComponent(0.85)
        f.focusRingType = .none
        f.placeholderString = L("Testo")
        f.delegate = self
        let w = max(fs * 10, AnnotationRenderer.measure(text, size: fs).width + fs * 2)
        f.frame = CGRect(x: p.x, y: p.y, width: w, height: fs * 1.5)
        addSubview(f)
        textField = f
        textOrigin = p
        window?.makeFirstResponder(f)
        needsDisplay = true
    }

    /// Double-click on a text annotation: edit it in place.
    private func beginTextEditing(editing t: Annotation) {
        editingText = t
        selectedID = nil
        beginTextEditing(at: t.points.first ?? .zero, text: t.text, size: t.size, color: t.color)
    }

    func controlTextDidEndEditing(_ obj: Notification) { endTextEditing() }

    func endTextEditing() {
        guard let f = textField else { return }
        textField = nil
        let s = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        f.removeFromSuperview()
        window?.makeFirstResponder(self)
        let original = editingText
        editingText = nil
        if var t = original {
            if s.isEmpty { doc.remove(id: t.id) } else if s != t.text {
                t.text = s
                t.textSize = AnnotationRenderer.measure(s, size: t.size)
                doc.replace(t)
            }
            changed()
            return
        }
        guard !s.isEmpty else { needsDisplay = true; return }
        doc.add(styled(Annotation(kind: .text, points: [textOrigin], color: color, width: pxWidth, text: s, size: fontSize,
                                  textSize: AnnotationRenderer.measure(s, size: fontSize))))
        changed()
    }
}
