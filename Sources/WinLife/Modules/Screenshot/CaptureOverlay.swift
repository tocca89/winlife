import AppKit

/// Full-screen overlays (one borderless window per display) for picking what to capture.
/// - `.area`: shows the frozen screens, crosshair + magnifier, drag to select.
/// - `.window`: live screens, highlights the window under the cursor, click to pick it.
final class CaptureOverlay {
    enum Mode { case area, window }

    enum Result {
        /// Region of a frozen display. `pixelRect` in the display image's pixels, `pointRect` in display-local
        /// points (top-left origin).
        case region(DisplayShot, pixelRect: CGRect, pointRect: CGRect)
        case fullDisplay(DisplayShot)
        case window(WindowInfo)
        case cancelled
    }

    private static var current: CaptureOverlay?

    let mode: Mode
    private let completion: (Result) -> Void
    private var windows: [OverlayWindow] = []
    private var monitor: Any?
    private var candidateWindows: [WindowInfo] = []

    // Drag state (view-local points of the view where the drag started).
    private(set) weak var dragView: OverlayView?
    private var anchor: CGPoint = .zero
    private var tip: CGPoint = .zero
    private var lastDrag: CGPoint = .zero
    private var spaceDown = false
    private(set) var hoveredWindow: WindowInfo?

    var selection: CGRect? {
        guard let v = dragView else { return nil }
        return ShotGeometry.selection(from: anchor, to: tip, clampedTo: v.bounds)
    }

    /// Starts an overlay; only one can be active.
    static func begin(mode: Mode, shots: [DisplayShot], completion: @escaping (Result) -> Void) {
        current?.finish(.cancelled)
        let o = CaptureOverlay(mode: mode, completion: completion)
        current = o
        o.show(shots: shots)
    }

    static var isActive: Bool { current != nil }
    static func cancelActive() { current?.finish(.cancelled) }

    private init(mode: Mode, completion: @escaping (Result) -> Void) {
        self.mode = mode
        self.completion = completion
    }

    private func show(shots: [DisplayShot]) {
        if mode == .window {
            candidateWindows = WindowList.onScreen().filter { $0.pid != getpid() }
        }
        for screen in NSScreen.screens {
            let id = ScreenCapture.displayID(of: screen)
            let shot = shots.first { $0.displayID == id }
            if mode == .area && shot == nil { continue }
            let w = OverlayWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            w.level = .screenSaver
            w.isOpaque = mode == .area
            w.backgroundColor = mode == .area ? .black : .clear
            w.hasShadow = false
            w.ignoresMouseEvents = false
            w.acceptsMouseMovedEvents = true
            w.isReleasedWhenClosed = false
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            w.overlay = self
            let v = OverlayView(frame: CGRect(origin: .zero, size: screen.frame.size))
            v.shot = shot
            v.overlay = self
            w.contentView = v
            w.setFrame(screen.frame, display: false)
            windows.append(w)
        }
        NSApp.activate(ignoringOtherApps: true)
        for w in windows { w.orderFrontRegardless() }
        (windows.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? windows.first)?.makeKey()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { [weak self] e in
            self?.mouseMoved()
            return e
        }
        mouseMoved()
    }

    func finish(_ r: Result) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        for w in windows { w.orderOut(nil); w.overlay = nil }
        windows.removeAll()
        if Self.current === self { Self.current = nil }
        completion(r)
    }

    // MARK: Events

    private func mouseMoved() {
        let m = NSEvent.mouseLocation
        if let w = windows.first(where: { NSMouseInRect(m, $0.frame, false) }), !w.isKeyWindow { w.makeKey() }
        if mode == .window {
            let ax = Displays.axPoint(fromCocoa: m)
            hoveredWindow = candidateWindows.first { $0.frame.contains(ax) }
        }
        for w in windows { w.contentView?.needsDisplay = true }
    }

    func mouseDown(in v: OverlayView, at p: CGPoint) {
        switch mode {
        case .window:
            if let w = hoveredWindow { finish(.window(w)) }
        case .area:
            dragView = v
            anchor = p; tip = p; lastDrag = p
            v.needsDisplay = true
        }
    }

    func mouseDragged(in v: OverlayView, at p: CGPoint) {
        guard mode == .area, let dv = dragView else { return }
        // Drags keep going to the view where they started; convert if the cursor left its display.
        let lp = v === dv ? p : dv.convert(dv.window?.mouseLocationOutsideOfEventStream ?? p, from: nil)
        if spaceDown, let sel = selection {
            let moved = ShotGeometry.move(sel, by: CGVector(dx: lp.x - lastDrag.x, dy: lp.y - lastDrag.y), within: dv.bounds)
            let d = CGVector(dx: moved.minX - sel.minX, dy: moved.minY - sel.minY)
            anchor = CGPoint(x: anchor.x + d.dx, y: anchor.y + d.dy)
            tip = CGPoint(x: tip.x + d.dx, y: tip.y + d.dy)
        } else {
            tip = lp
        }
        lastDrag = lp
        for w in windows { w.contentView?.needsDisplay = true }
    }

    func mouseUp(in v: OverlayView) {
        guard mode == .area, let dv = dragView, let shot = dv.shot, let sel = selection else { return }
        guard sel.width >= 3, sel.height >= 3 else {
            dragView = nil
            dv.needsDisplay = true
            return
        }
        let px = ShotGeometry.pixelRect(fromPoints: sel, scale: shot.scale,
                                        imageSize: CGSize(width: shot.image.width, height: shot.image.height))
        finish(.region(shot, pixelRect: px, pointRect: sel))
    }

    /// Returns true when handled.
    func keyDown(_ e: NSEvent) -> Bool {
        switch Int(e.keyCode) {
        case 53: // Esc
            finish(.cancelled)
        case 49: // Space
            if !e.isARepeat { spaceDown = true }
        case 36, 76: // Return / Enter: full screen under the cursor
            guard mode == .area else { return true }
            let m = NSEvent.mouseLocation
            if let v = windows.first(where: { NSMouseInRect(m, $0.frame, false) })?.contentView as? OverlayView,
               let shot = v.shot {
                finish(.fullDisplay(shot))
            }
        default:
            return false
        }
        return true
    }

    func keyUp(_ e: NSEvent) {
        if e.keyCode == 49 {
            spaceDown = false
            if let dv = dragView { tip = lastDrag; dv.needsDisplay = true }
        }
    }
}

// MARK: - Window

final class OverlayWindow: NSWindow {
    weak var overlay: CaptureOverlay?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func keyDown(with event: NSEvent) {
        if overlay?.keyDown(event) != true { super.keyDown(with: event) }
    }

    override func keyUp(with event: NSEvent) { overlay?.keyUp(event) }

    override func rightMouseDown(with event: NSEvent) { overlay?.finish(.cancelled) }
}

// MARK: - View

final class OverlayView: NSView {
    var shot: DisplayShot?
    weak var overlay: CaptureOverlay?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: overlay?.mode == .window ? .pointingHand : .crosshair)
    }

    private func local(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }
    override func mouseDown(with event: NSEvent) { overlay?.mouseDown(in: self, at: local(event)) }
    override func mouseDragged(with event: NSEvent) { overlay?.mouseDragged(in: self, at: local(event)) }
    override func mouseUp(with event: NSEvent) { overlay?.mouseUp(in: self) }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let overlay else { return }
        switch overlay.mode {
        case .window: drawWindowMode(ctx, overlay)
        case .area: drawAreaMode(ctx, overlay)
        }
    }

    private var cursorInView: CGPoint? {
        guard let w = window else { return nil }
        let m = NSEvent.mouseLocation
        guard NSMouseInRect(m, w.frame, false) else { return nil }
        return convert(w.convertPoint(fromScreen: m), from: nil)
    }

    private func drawWindowMode(_ ctx: CGContext, _ overlay: CaptureOverlay) {
        ctx.clear(bounds)
        // Nearly transparent fill so the window receives clicks everywhere.
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.02))
        ctx.fill(bounds)
        guard let hw = overlay.hoveredWindow, let win = window else { return }
        let cocoa = Displays.cocoaRect(fromAX: hw.frame)
        let r = convert(win.convertFromScreen(cocoa), from: nil)
        guard r.intersects(bounds) else { return }
        let accent = NSColor.controlAccentColor
        ctx.setFillColor(accent.withAlphaComponent(0.25).cgColor)
        ctx.fill(r)
        ctx.setStrokeColor(accent.cgColor)
        ctx.setLineWidth(3)
        ctx.stroke(r.insetBy(dx: 1.5, dy: 1.5))
        let name = [hw.ownerName, hw.title ?? ""].filter { !$0.isEmpty }.joined(separator: " — ")
        label(name, at: CGPoint(x: r.midX, y: r.midY), centered: true)
    }

    private func drawAreaMode(_ ctx: CGContext, _ overlay: CaptureOverlay) {
        guard let shot else { return }
        AnnotationRenderer.drawUpright(shot.image, in: bounds, ctx: ctx)
        let sel = overlay.dragView === self ? overlay.selection : nil
        // Dim everything except the selection.
        ctx.saveGState()
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.3))
        if let sel {
            ctx.addRect(bounds); ctx.addRect(sel)
            ctx.fillPath(using: .evenOdd)
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.9))
            ctx.setLineWidth(1)
            ctx.stroke(sel.insetBy(dx: -0.5, dy: -0.5))
        } else {
            ctx.fill(bounds)
        }
        ctx.restoreGState()

        guard let c = cursorInView else { return }
        // Crosshair lines across the display.
        ctx.saveGState()
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.35))
        ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: bounds.minX, y: c.y.rounded() + 0.5)); ctx.addLine(to: CGPoint(x: bounds.maxX, y: c.y.rounded() + 0.5))
        ctx.move(to: CGPoint(x: c.x.rounded() + 0.5, y: bounds.minY)); ctx.addLine(to: CGPoint(x: c.x.rounded() + 0.5, y: bounds.maxY))
        ctx.strokePath()
        ctx.restoreGState()

        let px = ShotGeometry.pixelIndex(fromPoint: c, scale: shot.scale, width: shot.image.width, height: shot.image.height)
        var lines = ["\(Int(c.x)), \(Int(c.y)) pt · \(px.x), \(px.y) px"]
        if let sel {
            let p = ShotGeometry.pixelRect(fromPoints: sel, scale: shot.scale,
                                           imageSize: CGSize(width: shot.image.width, height: shot.image.height))
            lines.append("\(Int(p.width)) × \(Int(p.height)) px")
        }
        if let hex = Magnifier.hex(of: shot.image, x: px.x, y: px.y) { lines.append(hex) }
        Magnifier.draw(image: shot.image, pixel: px, cursor: c, viewBounds: bounds, lines: lines)
    }

    private func label(_ s: String, at p: CGPoint, centered: Bool) {
        guard !s.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                                                    .foregroundColor: NSColor.white]
        let size = (s as NSString).size(withAttributes: attrs)
        let o = centered ? CGPoint(x: p.x - size.width / 2, y: p.y - size.height / 2) : p
        let bg = CGRect(x: o.x - 8, y: o.y - 4, width: size.width + 16, height: size.height + 8)
        NSColor.black.withAlphaComponent(0.65).setFill()
        NSBezierPath(roundedRect: bg, xRadius: 6, yRadius: 6).fill()
        (s as NSString).draw(at: o, withAttributes: attrs)
    }
}
