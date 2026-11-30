import AppKit

/// Full-screen overlays (one borderless, non-activating panel per display) for picking what to capture.
/// - `.area`: shows the frozen screens, crosshair + magnifier, drag to select.
/// - `.live`: no freeze (instant): dims the live screens, drag to select; optionally a click picks a window.
/// - `.window`: live screens, highlights the window under the cursor, click to pick it.
///
/// The panels are `.nonactivatingPanel`: they get keyboard focus (Esc, Space, Return) without activating
/// WinLife, so the overlay can always be dismissed and the frontmost app keeps its focus.
final class CaptureOverlay {
    enum Mode: Equatable { case area, live(pickWindowOnClick: Bool), window }

    enum Result {
        /// Region of a frozen display. `pixelRect` in the display image's pixels, `pointRect` in display-local
        /// points (top-left origin).
        case region(DisplayShot, pixelRect: CGRect, pointRect: CGRect)
        case fullDisplay(DisplayShot)
        /// Region of a live display (to be captured now), display-local points.
        case liveRegion(displayID: CGDirectDisplayID, frame: CGRect, pointRect: CGRect)
        case window(WindowInfo)
        case cancelled
    }

    private static var current: CaptureOverlay?

    let mode: Mode
    private let completion: (Result) -> Void
    private var windows: [OverlayWindow] = []
    private var monitors: [Any] = []
    private var candidateWindows: [WindowInfo] = []

    // Drag state (view-local points of the view where the drag started).
    private(set) weak var dragView: OverlayView?
    private var anchor: CGPoint = .zero
    private var tip: CGPoint = .zero
    private var lastDrag: CGPoint = .zero
    private var spaceDown = false
    private(set) var hoveredWindow: WindowInfo?

    var isLive: Bool { if case .live = mode { true } else { false } }
    var picksWindows: Bool {
        switch mode {
        case .window: true
        case .live(let pick): pick
        case .area: false
        }
    }

    var selection: CGRect? {
        guard let v = dragView else { return nil }
        return ShotGeometry.selection(from: anchor, to: tip, clampedTo: v.bounds)
    }

    /// Starts an overlay; only one can be active.
    static func begin(mode: Mode, shots: [DisplayShot] = [], completion: @escaping (Result) -> Void) {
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
        if picksWindows {
            candidateWindows = WindowList.onScreen().filter { $0.pid != getpid() }
        }
        for screen in NSScreen.screens {
            let id = ScreenCapture.displayID(of: screen)
            let shot = shots.first { $0.displayID == id }
            if mode == .area && shot == nil { continue }
            let w = OverlayWindow(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
            w.level = .screenSaver
            w.isOpaque = mode == .area
            w.backgroundColor = mode == .area ? .black : .clear
            w.hasShadow = false
            w.ignoresMouseEvents = false
            w.acceptsMouseMovedEvents = true
            w.isReleasedWhenClosed = false
            w.hidesOnDeactivate = false
            w.becomesKeyOnlyIfNeeded = false
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            w.overlay = self
            let v = OverlayView(frame: CGRect(origin: .zero, size: screen.frame.size))
            v.shot = shot
            v.displayID = id ?? 0
            v.screenFrame = screen.frame
            v.overlay = self
            w.contentView = v
            w.setFrame(screen.frame, display: false)
            windows.append(w)
        }
        for w in windows { w.orderFrontRegardless() }
        (windows.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? windows.first)?.makeKey()
        // Local + global monitors: mouse-moved events reach us whether or not WinLife is active
        // (global mouse monitors need no permission).
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved], handler: { [weak self] e in
            self?.mouseMoved()
            return e
        }) { monitors.append(m) }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved], handler: { [weak self] _ in
            self?.mouseMoved()
        }) { monitors.append(m) }
        mouseMoved()
        escape.start(onEscape: { [weak self] in self?.finish(.cancelled) })
    }

    /// Esc works even when the overlay didn't get keyboard focus (WinLife stays in the background).
    private let escape = EscapeWatcher()

    func finish(_ r: Result) {
        escape.stop()
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors.removeAll()
        for w in windows { w.orderOut(nil); w.overlay = nil }
        windows.removeAll()
        if Self.current === self { Self.current = nil }
        completion(r)
    }

    // MARK: Events

    private func mouseMoved() {
        let m = NSEvent.mouseLocation
        if let w = windows.first(where: { NSMouseInRect(m, $0.frame, false) }), !w.isKeyWindow { w.makeKey() }
        if picksWindows, dragView == nil {
            let ax = Displays.axPoint(fromCocoa: m)
            hoveredWindow = candidateWindows.first { $0.frame.contains(ax) }
        }
        for w in windows { w.contentView?.needsDisplay = true }
    }

    func mouseDown(in v: OverlayView, at p: CGPoint) {
        if mode == .window {
            if let w = hoveredWindow { finish(.window(w)) } else { finish(.cancelled) }
            return
        }
        dragView = v
        anchor = p; tip = p; lastDrag = p
        v.needsDisplay = true
    }

    func mouseDragged(in v: OverlayView, at p: CGPoint) {
        guard mode != .window, let dv = dragView else { return }
        if spaceDown, let sel = selection {
            let moved = ShotGeometry.move(sel, by: CGVector(dx: p.x - lastDrag.x, dy: p.y - lastDrag.y), within: dv.bounds)
            let d = CGVector(dx: moved.minX - sel.minX, dy: moved.minY - sel.minY)
            anchor = CGPoint(x: anchor.x + d.dx, y: anchor.y + d.dy)
            tip = CGPoint(x: tip.x + d.dx, y: tip.y + d.dy)
        } else {
            tip = p
        }
        lastDrag = p
        for w in windows { w.contentView?.needsDisplay = true }
    }

    func mouseUp(in v: OverlayView) {
        guard mode != .window, let dv = dragView, let sel = selection else { return }
        if sel.width < 3 || sel.height < 3 {
            dragView = nil
            // A click (no drag) in scrolling mode picks the window under the cursor.
            if picksWindows, let w = hoveredWindow, let r = localRect(of: w, in: dv) {
                finish(.liveRegion(displayID: dv.displayID, frame: dv.screenFrame, pointRect: r))
                return
            }
            dv.needsDisplay = true
            return
        }
        if isLive {
            finish(.liveRegion(displayID: dv.displayID, frame: dv.screenFrame, pointRect: sel))
        } else if let shot = dv.shot {
            let px = ShotGeometry.pixelRect(fromPoints: sel, scale: shot.scale,
                                            imageSize: CGSize(width: shot.image.width, height: shot.image.height))
            finish(.region(shot, pixelRect: px, pointRect: sel))
        }
    }

    /// Window frame in a view's display-local points, clipped to that display.
    func localRect(of w: WindowInfo, in v: OverlayView) -> CGRect? {
        let cocoa = Displays.cocoaRect(fromAX: w.frame)
        let f = v.screenFrame
        let local = CGRect(x: cocoa.minX - f.minX, y: f.maxY - cocoa.maxY, width: cocoa.width, height: cocoa.height)
            .intersection(v.bounds)
        return local.isNull || local.width < 3 || local.height < 3 ? nil : local
    }

    /// Returns true when handled.
    func keyDown(_ e: NSEvent) -> Bool {
        switch Int(e.keyCode) {
        case 53: // Esc
            finish(.cancelled)
        case 49: // Space
            if !e.isARepeat { spaceDown = true }
        case 36, 76: // Return / Enter: full screen under the cursor
            guard mode != .window else { return true }
            let m = NSEvent.mouseLocation
            guard let v = windows.first(where: { NSMouseInRect(m, $0.frame, false) })?.contentView as? OverlayView else { return true }
            if isLive {
                finish(.liveRegion(displayID: v.displayID, frame: v.screenFrame, pointRect: v.bounds))
            } else if let shot = v.shot {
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

final class OverlayWindow: NSPanel {
    weak var overlay: CaptureOverlay?
    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) {
        if overlay?.keyDown(event) != true { super.keyDown(with: event) }
    }

    override func keyUp(with event: NSEvent) { overlay?.keyUp(event) }

    override func cancelOperation(_ sender: Any?) { overlay?.finish(.cancelled) }

    override func rightMouseDown(with event: NSEvent) { overlay?.finish(.cancelled) }
}

// MARK: - View

final class OverlayView: NSView {
    var shot: DisplayShot?
    var displayID: CGDirectDisplayID = 0
    var screenFrame: CGRect = .zero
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
        case .area, .live: drawSelectionMode(ctx, overlay)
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
        drawHoveredWindow(ctx, overlay)
    }

    private func drawHoveredWindow(_ ctx: CGContext, _ overlay: CaptureOverlay) {
        guard let hw = overlay.hoveredWindow, let win = window else { return }
        let r = convert(win.convertFromScreen(Displays.cocoaRect(fromAX: hw.frame)), from: nil)
        guard r.intersects(bounds) else { return }
        let accent = NSColor.controlAccentColor
        ctx.setFillColor(accent.withAlphaComponent(0.22).cgColor)
        ctx.fill(r)
        ctx.setStrokeColor(accent.cgColor)
        ctx.setLineWidth(3)
        ctx.stroke(r.insetBy(dx: 1.5, dy: 1.5))
        let name = [hw.ownerName, hw.title ?? ""].filter { !$0.isEmpty }.joined(separator: " — ")
        label(name, at: CGPoint(x: r.midX, y: r.midY), centered: true)
    }

    private func drawSelectionMode(_ ctx: CGContext, _ overlay: CaptureOverlay) {
        if let shot {
            AnnotationRenderer.drawUpright(shot.image, in: bounds, ctx: ctx)
        } else {
            ctx.clear(bounds)
        }
        let sel = overlay.dragView === self ? overlay.selection : nil
        // Dim everything except the selection.
        ctx.saveGState()
        ctx.setFillColor(CGColor(gray: 0, alpha: shot == nil ? 0.2 : 0.3))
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
        if sel == nil, overlay.picksWindows { drawHoveredWindow(ctx, overlay) }

        guard let c = cursorInView else { return }
        // Crosshair lines across the display.
        ctx.saveGState()
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.35))
        ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: bounds.minX, y: c.y.rounded() + 0.5)); ctx.addLine(to: CGPoint(x: bounds.maxX, y: c.y.rounded() + 0.5))
        ctx.move(to: CGPoint(x: c.x.rounded() + 0.5, y: bounds.minY)); ctx.addLine(to: CGPoint(x: c.x.rounded() + 0.5, y: bounds.maxY))
        ctx.strokePath()
        ctx.restoreGState()

        guard let shot else {
            // Live mode: no pixels to magnify, just the readout.
            var t = "\(Int(c.x)), \(Int(c.y))"
            if let sel { t += "   \(Int(sel.width)) × \(Int(sel.height)) pt" }
            label(t, at: CGPoint(x: c.x + 16, y: c.y + 16), centered: false)
            return
        }
        let px = ShotGeometry.pixelIndex(fromPoint: c, scale: shot.scale, width: shot.image.width, height: shot.image.height)
        var lines = ["\(Int(c.x)), \(Int(c.y)) pt · \(px.x), \(px.y) px"]
        if let sel {
            let p = ShotGeometry.pixelRect(fromPoints: sel, scale: shot.scale,
                                           imageSize: CGSize(width: shot.image.width, height: shot.image.height))
            lines.append("\(Int(p.width)) × \(Int(p.height)) px")
        }
        guard ShotPrefs.showMagnifier else {
            label(lines.joined(separator: "   "), at: CGPoint(x: c.x + 16, y: c.y + 16), centered: false)
            return
        }
        if let hex = Magnifier.hex(of: shot.image, x: px.x, y: px.y) { lines.append(hex) }
        Magnifier.draw(image: shot.image, pixel: px, cursor: c, viewBounds: bounds, lines: lines)
    }

    private func label(_ s: String, at p: CGPoint, centered: Bool) {
        guard !s.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                                                    .foregroundColor: NSColor.white]
        let size = (s as NSString).size(withAttributes: attrs)
        let o = centered ? CGPoint(x: p.x - size.width / 2, y: p.y - size.height / 2) : p
        let bg = CGRect(x: o.x - 8, y: o.y - 4, width: size.width + 16, height: size.height + 8)
        NSColor.black.withAlphaComponent(0.65).setFill()
        NSBezierPath(roundedRect: bg, xRadius: 6, yRadius: 6).fill()
        (s as NSString).draw(at: o, withAttributes: attrs)
    }
}
