import AppKit

/// Best-effort scrolling capture: grabs the selected region ~10 times a second while the user scrolls,
/// and stitches the frames vertically (see `ScrollStitcher`).
final class ScrollingCapture {
    private static var current: ScrollingCapture?

    private let displayID: CGDirectDisplayID
    private let localRect: CGRect
    private let completion: (CGImage?, CGFloat) -> Void
    private var frameWindow: NSWindow?
    private var panel: ScrollPanel?
    private var label: NSTextField?
    private var loop: Task<Void, Never>?
    private var running = true
    private var cancelled = false
    private var stitcher = ScrollStitcher()
    private var scale: CGFloat = 1

    /// `rect`: region in display-local points (top-left origin) of the display with `frame` (Cocoa).
    static func begin(display: CGDirectDisplayID, frame: CGRect, rect: CGRect, completion: @escaping (CGImage?, CGFloat) -> Void) {
        current?.stop(cancel: true)
        let c = ScrollingCapture(display: display, localRect: rect, completion: completion)
        current = c
        c.show(displayFrame: frame)
        c.start()
    }

    static func cancelActive() { current?.stop(cancel: true) }
    static var isActive: Bool { current != nil }

    private init(display: CGDirectDisplayID, localRect: CGRect, completion: @escaping (CGImage?, CGFloat) -> Void) {
        displayID = display
        self.localRect = localRect
        self.completion = completion
    }

    private func show(displayFrame: CGRect) {
        let cocoa = CGRect(x: displayFrame.minX + localRect.minX, y: displayFrame.maxY - localRect.maxY,
                           width: localRect.width, height: localRect.height)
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

        let p = ScrollPanel(contentRect: CGRect(x: 0, y: 0, width: 360, height: 44), styleMask: [.titled, .fullSizeContentView],
                            backing: .buffered, defer: false)
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.isMovableByWindowBackground = true
        p.level = .statusBar
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.onCancel = { [weak self] in self?.stop(cancel: true) }
        let text = NSTextField(labelWithString: L("Scorri il contenuto…"))
        text.font = .systemFont(ofSize: 12)
        text.lineBreakMode = .byTruncatingTail
        let cancel = NSButton(title: L("Annulla"), target: self, action: #selector(cancelTapped))
        cancel.keyEquivalent = "\u{1b}"
        let done = NSButton(title: L("Fine"), target: self, action: #selector(doneTapped))
        done.keyEquivalent = "\r"
        let stack = NSStackView(views: [text, NSView(), cancel, done])
        stack.orientation = .horizontal
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 8)
        p.contentView = stack
        label = text
        // Below the region if there's room, otherwise above / inside.
        let screenFrame = displayFrame
        var origin = CGPoint(x: cocoa.midX - 180, y: cocoa.minY - 56)
        if origin.y < screenFrame.minY + 8 { origin.y = min(cocoa.maxY + 12, screenFrame.maxY - 60) }
        origin.x = min(max(origin.x, screenFrame.minX + 8), screenFrame.maxX - 368)
        p.setFrameOrigin(origin)
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
        panel = p
    }

    private func start() {
        loop = Task { [weak self] in
            while let self, self.running, !Task.isCancelled {
                do {
                    let img = try await ScreenCapture.captureRegion(display: self.displayID, rect: self.localRect)
                    if self.stitcher.frameCount == 0 {
                        self.scale = ShotGeometry.scale(imagePixels: img.width, points: self.localRect.width)
                    }
                    self.stitcher = await Self.process(self.stitcher, img)
                    self.label?.stringValue = L("Scorri il contenuto… %d px catturati", self.stitcher.totalHeight)
                } catch {
                    Log.write("scrolling capture: \(error.localizedDescription)")
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            self?.finish()
        }
    }

    @concurrent private static func process(_ s: ScrollStitcher, _ frame: CGImage) async -> ScrollStitcher {
        var s = s
        s.add(frame)
        return s
    }

    @concurrent private static func render(_ s: ScrollStitcher) async -> CGImage? { s.result() }

    @objc private func doneTapped() { stop(cancel: false) }
    @objc private func cancelTapped() { stop(cancel: true) }

    private func stop(cancel: Bool) {
        cancelled = cancel
        running = false
        frameWindow?.orderOut(nil)
        panel?.orderOut(nil)
        if loop == nil { finish() }
    }

    private func finish() {
        loop = nil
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

private final class ScrollPanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}
