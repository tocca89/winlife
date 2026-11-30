import AppKit

/// A screenshot pinned on screen: borderless, always on top, draggable, scroll to zoom, Esc or × closes.
final class PinWindow: NSPanel {
    private static var pinned: [PinWindow] = []
    private let aspect: CGFloat
    private let naturalSize: CGSize

    static func show(image: CGImage, scale: CGFloat, near: CGRect? = nil) {
        let size = CGSize(width: CGFloat(image.width) / max(1, scale), height: CGFloat(image.height) / max(1, scale))
        let vf = (Displays.screenUnderCursor ?? NSScreen.main)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        // Start at most half the screen, keeping the aspect ratio.
        let k = min(1, vf.width * 0.5 / size.width, vf.height * 0.5 / size.height)
        let s = CGSize(width: size.width * k, height: size.height * k)
        let origin = near.map { CGPoint(x: $0.midX - s.width / 2, y: $0.midY - s.height / 2) }
            ?? CGPoint(x: vf.midX - s.width / 2, y: vf.midY - s.height / 2)
        let w = PinWindow(image: image, frame: CGRect(origin: origin, size: s), natural: size)
        pinned.append(w)
        w.orderFrontRegardless()
        w.makeKey()
    }

    static func closeAll() { for w in pinned { w.close() } }

    private init(image: CGImage, frame: CGRect, natural: CGSize) {
        aspect = natural.width / max(1, natural.height)
        naturalSize = natural
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating
        isFloatingPanel = true
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        hasShadow = true
        backgroundColor = .clear
        isOpaque = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let v = PinView(image: image)
        v.onClose = { [weak self] in self?.close() }
        contentView = v
    }

    override var canBecomeKey: Bool { true }

    override func close() {
        super.close()
        Self.pinned.removeAll { $0 === self }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { close() } else { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "w" { close(); return true }
        return super.performKeyEquivalent(with: event)
    }

    /// Scroll zooms around the cursor, between 10 % and 400 % of the natural size.
    override func scrollWheel(with event: NSEvent) {
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.01 : event.scrollingDeltaY * 0.08
        let f = frame
        let newW = min(max(f.width * (1 + delta), max(60, naturalSize.width * 0.1)), naturalSize.width * 4)
        let newH = newW / aspect
        let m = NSEvent.mouseLocation
        let rx = (m.x - f.minX) / max(1, f.width), ry = (m.y - f.minY) / max(1, f.height)
        setFrame(CGRect(x: m.x - rx * newW, y: m.y - ry * newH, width: newW, height: newH), display: true)
    }
}

private final class PinView: NSView {
    let image: CGImage
    var onClose: (() -> Void)?
    private let closeButton = NSButton()
    private var tracking: NSTrackingArea?

    init(image: CGImage) {
        self.image = image
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.black.withAlphaComponent(0.25).cgColor
        closeButton.bezelStyle = .circular
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: L("Chiudi"))
        closeButton.toolTip = L("Chiudi (Esc)")
        closeButton.target = self
        closeButton.action = #selector(closeTapped)
        closeButton.isHidden = true
        closeButton.frame = CGRect(x: 6, y: 6, width: 22, height: 22)
        addSubview(closeButton)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @objc private func closeTapped() { onClose?() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseEntered(with event: NSEvent) { closeButton.isHidden = false }
    override func mouseExited(with event: NSEvent) { closeButton.isHidden = true }

    override func mouseUp(with event: NSEvent) {
        if event.clickCount == 2 { onClose?() }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.interpolationQuality = .high
        AnnotationRenderer.drawUpright(image, in: bounds, ctx: ctx)
    }
}
