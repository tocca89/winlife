import AppKit

/// Scrolling capture of a region, stitched vertically by `ScrollStitcher`.
/// - **Automatic** (Accessibility granted): WinLife posts scroll-wheel events inside the region, waits for the
///   content to settle, captures, and stops by itself at the bottom of the page, at the maximum height set in
///   Settings, or on Esc / Fine. The speed setting changes the step size and the settle wait.
/// - **Manual** (fallback): grabs the region ~10 times a second while the user scrolls.
final class ScrollingCapture {
    private static var current: ScrollingCapture?


    private let displayID: CGDirectDisplayID
    private let displayFrame: CGRect
    private let localRect: CGRect
    private let automatic: Bool
    private let completion: (CGImage?, CGFloat) -> Void
    private var frameWindow: NSWindow?
    private var panel: ScrollPanel?
    private var label: NSTextField?
    private var loop: Task<Void, Never>?
    private var running = true
    private var cancelled = false
    private var stitcher = ScrollStitcher()
    private var scale: CGFloat = 1
    private var savedCursor: CGPoint?

    /// `rect`: region in display-local points (top-left origin) of the display with `frame` (Cocoa).
    static func begin(display: CGDirectDisplayID, frame: CGRect, rect: CGRect, completion: @escaping (CGImage?, CGFloat) -> Void) {
        current?.stop(cancel: true)
        let c = ScrollingCapture(display: display, frame: frame, localRect: rect,
                                 automatic: Permission.accessibility.isGranted, completion: completion)
        current = c
        c.show()
        c.loop = Task { [weak c] in
            guard let c else { return }
            if c.automatic { await c.runAutomatic() } else { await c.runManual() }
            c.finish()
        }
    }

    static func cancelActive() { current?.stop(cancel: true) }
    static var isActive: Bool { current != nil }

    private init(display: CGDirectDisplayID, frame: CGRect, localRect: CGRect, automatic: Bool,
                 completion: @escaping (CGImage?, CGFloat) -> Void) {
        displayID = display
        displayFrame = frame
        self.localRect = localRect
        self.automatic = automatic
        self.completion = completion
    }

    private var cocoaRect: CGRect {
        CGRect(x: displayFrame.minX + localRect.minX, y: displayFrame.maxY - localRect.maxY,
               width: localRect.width, height: localRect.height)
    }

    // MARK: UI

    private func show() {
        let cocoa = cocoaRect
        // Click-through frame just outside the region (our windows are also excluded from the capture).
        let fw = NSWindow(contentRect: cocoa.insetBy(dx: -3, dy: -3), styleMask: [.borderless], backing: .buffered, defer: false)
        fw.isOpaque = false
        fw.backgroundColor = .clear
        fw.ignoresMouseEvents = true
        fw.level = .statusBar
        fw.hasShadow = false
        fw.isReleasedWhenClosed = false
        fw.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let border = NSView()
        border.wantsLayer = true
        border.layer?.borderColor = NSColor.systemRed.cgColor
        border.layer?.borderWidth = 2
        fw.contentView = border
        fw.orderFrontRegardless()
        frameWindow = fw

        let p = ScrollPanel(contentRect: CGRect(x: 0, y: 0, width: 420, height: 44),
                            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.isMovableByWindowBackground = true
        p.level = .statusBar
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.onCancel = { [weak self] in self?.stop(cancel: true) }
        let text = NSTextField(labelWithString: automatic ? L("Scorrimento automatico…")
                                                          : L("Scorri il contenuto… (concedi Accessibilità per lo scorrimento automatico)"))
        text.font = .systemFont(ofSize: 12)
        text.lineBreakMode = .byTruncatingTail
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let cancel = NSButton(title: L("Annulla"), target: self, action: #selector(cancelTapped))
        cancel.keyEquivalent = "\u{1b}"
        let done = NSButton(title: L("Fine"), target: self, action: #selector(doneTapped))
        done.keyEquivalent = "\r"
        let stack = NSStackView(views: [text, NSView(), cancel, done])
        stack.orientation = .horizontal
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 8)
        p.contentView = stack
        label = text
        // Below the region if there's room, otherwise above, otherwise inside at the bottom
        // (never over the region's center, where the scroll events go).
        let sf = displayFrame
        var origin = CGPoint(x: cocoa.midX - 210, y: cocoa.minY - 56)
        if origin.y < sf.minY + 8 { origin.y = cocoa.maxY + 12 }
        if origin.y + 44 > sf.maxY - 4 { origin.y = cocoa.minY + 12 }
        origin.x = min(max(origin.x, sf.minX + 8), sf.maxX - 428)
        p.setFrameOrigin(origin)
        p.orderFrontRegardless()
        p.makeKey()
        panel = p
        escape.start(onEscape: { [weak self] in self?.stop(cancel: true) },
                     onReturn: { [weak self] in self?.stop(cancel: false) })
    }

    private let escape = EscapeWatcher()

    private func setStatus(_ s: String) { label?.stringValue = s }

    @objc private func doneTapped() { stop(cancel: false) }
    @objc private func cancelTapped() { stop(cancel: true) }

    private func stop(cancel: Bool) {
        escape.stop()
        cancelled = cancel
        running = false
        frameWindow?.orderOut(nil)
        panel?.orderOut(nil)
    }

    // MARK: Loops

    private func capture() async -> CGImage? {
        do {
            let img = try await ScreenCapture.captureRegion(display: displayID, rect: localRect)
            if stitcher.frameCount == 0 { scale = ShotGeometry.scale(imagePixels: img.width, points: localRect.width) }
            return img
        } catch {
            Log.write("scrolling capture: \(error.localizedDescription)")
            return nil
        }
    }

    private func add(_ frame: CGImage) async {
        stitcher = await Self.process(stitcher, frame)
    }

    private func runManual() async {
        while running, !Task.isCancelled {
            if let img = await capture() {
                await add(img)
                setStatus(L("Scorri il contenuto… %d px catturati", stitcher.totalHeight))
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private func runAutomatic() async {
        let axCenter = Displays.axPoint(fromCocoa: CGPoint(x: cocoaRect.midX, y: cocoaRect.midY))
        // Scroll events go to the window under the pointer: park it in the region, restore it at the end.
        savedCursor = Displays.axMouseLocation
        CGWarpMouseCursorPosition(axCenter)
        defer { if let c = savedCursor { CGWarpMouseCursorPosition(c) } }
        let speed = ShotPrefs.scrollSpeed
        let step = localRect.height * ScrollSpeed.stepFraction(speed)
        let settle = ScrollSpeed.settleMilliseconds(speed)
        let maxHeight = ShotPrefs.scrollMaxHeight

        if ShotPrefs.scrollFromTop {
            setStatus(L("Torno all'inizio della pagina…"))
            var prev = await capture()
            for _ in 0..<40 where running {
                await AutoScroller.scroll(points: localRect.height * 3, at: axCenter)
                try? await Task.sleep(for: .milliseconds(220))
                let now = await capture()
                if let a = prev, let b = now, await Self.same(a, b) { break }
                prev = now
            }
        }

        guard running, var last = await settledCapture(after: nil, settle: settle) else { return }
        await add(last)
        var misses = 0
        while running, !Task.isCancelled {
            setStatus(L("Scorrimento automatico… %d px", stitcher.totalHeight))
            await AutoScroller.scroll(points: -step, at: axCenter)
            guard running, let frame = await settledCapture(after: last, settle: settle) else { break }
            if await Self.same(frame, last) { break }            // nothing moved: bottom of the page
            let before = stitcher.totalHeight
            await add(frame)
            if stitcher.totalHeight == before {
                misses += 1                                      // moved, but no reliable match
                if misses >= 2 { break }
            } else {
                misses = 0
            }
            if stitcher.totalHeight >= maxHeight { break }
            last = frame
        }
        running = false
    }

    /// Captures until two consecutive frames match (smooth scrolling and lazy loading have settled), max ~0.9 s.
    private func settledCapture(after previous: CGImage?, settle: Int) async -> CGImage? {
        try? await Task.sleep(for: .milliseconds(settle))
        guard var a = await capture() else { return nil }
        for _ in 0..<6 {
            try? await Task.sleep(for: .milliseconds(max(60, settle - 40)))
            guard let b = await capture() else { return a }
            if await Self.same(a, b) { return b }
            a = b
        }
        return a
    }

    @concurrent private static func same(_ a: CGImage, _ b: CGImage) async -> Bool { ScrollStitch.framesMatch(a, b) }

    @concurrent private static func process(_ s: ScrollStitcher, _ frame: CGImage) async -> ScrollStitcher {
        var s = s
        s.add(frame)
        return s
    }

    @concurrent private static func render(_ s: ScrollStitcher) async -> CGImage? { s.result() }

    private func finish() {
        loop = nil
        frameWindow?.orderOut(nil)
        panel?.orderOut(nil)
        frameWindow = nil
        panel = nil
        if Self.current === self { Self.current = nil }
        guard !cancelled else { completion(nil, scale); return }
        let s = stitcher, scale = scale
        Task {
            let img = await Self.render(s)
            completion(img, scale)
        }
    }
}

/// Synthetic scroll-wheel events (needs Accessibility).
enum AutoScroller {
    /// Positive `points` scroll up (towards the top of the page). Sent in small chunks: some apps ignore or
    /// clamp very large single deltas.
    static func scroll(points: CGFloat, at axPoint: CGPoint) async {
        var remaining = points
        while abs(remaining) >= 1 {
            let chunk = remaining > 0 ? min(remaining, 120) : max(remaining, -120)
            if let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                               wheel1: Int32(chunk.rounded()), wheel2: 0, wheel3: 0) {
                e.location = axPoint
                e.post(tap: .cghidEventTap)
            }
            remaining -= chunk
            try? await Task.sleep(for: .milliseconds(8))
        }
    }
}

private final class ScrollPanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}
