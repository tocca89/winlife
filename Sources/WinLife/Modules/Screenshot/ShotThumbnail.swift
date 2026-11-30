import AppKit

/// macOS-style floating thumbnail after an area capture: slides in at the bottom-right of the screen with the
/// pointer. Click → editor; drag → drops the PNG into any app; hover → close / copy / pin / editor buttons.
/// Hides after the delay chosen in Settings (hovering pauses the countdown).
final class ShotThumbnail: NSPanel, NSDraggingSource {
    private static var visible: [ShotThumbnail] = []
    static let maxSize = CGSize(width: 220, height: 150)

    let image: CGImage
    let scale: CGFloat
    private(set) var fileURL: URL?
    private var countdown: ThumbnailTimer
    private var timer: Timer?
    private var hovering = false
    private let content: ThumbnailContent

    @discardableResult
    static func show(image: CGImage, scale: CGFloat, fileURL: URL?, hide: ThumbnailHide = ShotPrefs.thumbnailHide,
                     on screen: NSScreen? = Displays.screenUnderCursor ?? NSScreen.main, animated: Bool = true) -> ShotThumbnail {
        let t = ShotThumbnail(image: image, scale: scale, fileURL: fileURL, hide: hide)
        let vf = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        // Stack above the thumbnails already on this screen.
        let above = visible.filter { vf.intersects($0.frame) }.map(\.frame.maxY).max() ?? (vf.minY + 4)
        let size = t.frame.size
        let final = CGRect(x: vf.maxX - size.width - 16, y: above + 12, width: size.width, height: size.height)
        visible.append(t)
        if animated {
            t.setFrame(final.offsetBy(dx: size.width + 40, dy: 0), display: false)
            t.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.25
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                t.animator().setFrame(final, display: true)
            }
        } else {
            t.setFrame(final, display: false)
            t.orderFrontRegardless()
        }
        t.startTimer()
        return t
    }

    static func closeAll() { for t in visible { t.dismiss(animated: false) } }

    private init(image: CGImage, scale: CGFloat, fileURL: URL?, hide: ThumbnailHide) {
        self.image = image
        self.scale = max(1, scale)
        self.fileURL = fileURL
        countdown = ThumbnailTimer(hide)
        let pt = CGSize(width: CGFloat(image.width) / self.scale, height: CGFloat(image.height) / self.scale)
        let k = min(1, Self.maxSize.width / max(1, pt.width), Self.maxSize.height / max(1, pt.height))
        let size = CGSize(width: max(90, (pt.width * k).rounded()) + 12, height: max(60, (pt.height * k).rounded()) + 12)
        content = ThumbnailContent(frame: CGRect(origin: .zero, size: size))
        super.init(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        content.image = image
        content.owner = self
        contentView = content
    }

    // MARK: Countdown

    private func startTimer() {
        guard countdown.delay != nil else { return }
        timer = Timer.mainRepeating(every: 0.25) { [weak self] in
            guard let self else { return }
            if self.countdown.tick(0.25, hovering: self.hovering) { self.dismiss(animated: true) }
        }
    }

    fileprivate func setHovering(_ on: Bool) { hovering = on }

    // MARK: Actions

    fileprivate func openEditor() {
        let (img, s, url) = (image, scale, fileURL)
        dismiss(animated: false)
        EditorWindowController.show(image: img, scale: s, fileURL: url)
    }

    fileprivate func copyImage() {
        ShotOutput.copy(image, scale: scale)
        HUD.shared.success(L("Screenshot copiato"), urls: [])
    }

    fileprivate func pin() {
        PinWindow.show(image: image, scale: scale, near: frame)
        dismiss(animated: false)
    }

    func dismiss(animated: Bool) {
        timer?.invalidate()
        timer = nil
        Self.visible.removeAll { $0 === self }
        guard animated else { orderOut(nil); return }
        let away = frame.offsetBy(dx: frame.width + 40, dy: 0)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.2
            self.animator().setFrame(away, display: true)
        }, completionHandler: { [weak self] in
            // Completion handlers run on the main thread.
            MainActor.assumeIsolated { self?.orderOut(nil) }
        })
    }

    // MARK: Drag out

    fileprivate func fileForDragging() -> URL? {
        if let u = fileURL, FileManager.default.fileExists(atPath: u.path) { return u }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("WinLife Screenshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(ShotGeometry.fileName(for: Date()))
        do { try ShotOutput.write(image, scale: scale, to: url) } catch { return nil }
        return url
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if operation != [] { dismiss(animated: true) }
    }
}

/// Rounded image with a soft shadow; hover shows the buttons.
private final class ThumbnailContent: NSView {
    var image: CGImage?
    weak var owner: ShotThumbnail?
    private var buttons: [NSButton] = []
    private var downAt: CGPoint?
    private var dragged = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        let close = make("xmark", L("Chiudi"), #selector(closeTapped))
        let copy = make("doc.on.doc", L("Copia"), #selector(copyTapped))
        let pin = make("pin", L("Fissa sullo schermo"), #selector(pinTapped))
        let edit = make("pencil", L("Apri nell'editor"), #selector(editTapped))
        close.frame = CGRect(x: 12, y: bounds.height - 34, width: 22, height: 22)
        let bar = [copy, pin, edit]
        let total = CGFloat(bar.count) * 26 - 4
        for (i, b) in bar.enumerated() {
            b.frame = CGRect(x: (bounds.width - total) / 2 + CGFloat(i) * 26, y: 12, width: 22, height: 22)
        }
        buttons = [close] + bar
        for b in buttons { b.isHidden = true; addSubview(b) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func make(_ symbol: String, _ tip: String, _ action: Selector) -> NSButton {
        let b = NSButton()
        b.isBordered = false
        b.imagePosition = .imageOnly
        b.title = ""
        b.wantsLayer = true
        b.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.6).cgColor
        b.layer?.cornerRadius = 11
        b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
        b.contentTintColor = .white
        b.toolTip = tip
        b.target = self
        b.action = action
        return b
    }

    /// Shows the hover buttons (also used by the design snapshot).
    func setButtonsVisible(_ on: Bool) { for b in buttons { b.isHidden = !on } }

    @objc private func closeTapped() { owner?.dismiss(animated: true) }
    @objc private func copyTapped() { owner?.copyImage() }
    @objc private func pinTapped() { owner?.pin() }
    @objc private func editTapped() { owner?.openEditor() }

    override func mouseEntered(with event: NSEvent) { setButtonsVisible(true); owner?.setHovering(true) }
    override func mouseExited(with event: NSEvent) { setButtonsVisible(false); owner?.setHovering(false) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        downAt = event.locationInWindow
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let s = downAt, !dragged, hypot(event.locationInWindow.x - s.x, event.locationInWindow.y - s.y) > 4,
              let owner, let url = owner.fileForDragging(), let img = image else { return }
        dragged = true
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        item.setDraggingFrame(imageRect, contents: NSImage(cgImage: img, size: imageRect.size))
        beginDraggingSession(with: [item], event: event, source: owner)
    }

    override func mouseUp(with event: NSEvent) {
        defer { downAt = nil }
        if !dragged, downAt != nil { owner?.openEditor() }
    }

    private var imageRect: CGRect { bounds.insetBy(dx: 6, dy: 6) }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let image else { return }
        let r = imageRect
        let path = CGPath(roundedRect: r, cornerWidth: 6, cornerHeight: 6, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 6, color: CGColor(gray: 0, alpha: 0.4))
        ctx.addPath(path)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        ctx.interpolationQuality = .high
        ctx.draw(image, in: r)
        ctx.restoreGState()
        ctx.addPath(path)
        ctx.setStrokeColor(CGColor(gray: 0.5, alpha: 0.35))
        ctx.setLineWidth(1)
        ctx.strokePath()
    }
}

extension ShotThumbnail {
    /// Renders the thumbnail (with its hover buttons) for the design snapshot.
    func snapshotContent(hover: Bool) -> NSView {
        content.setButtonsVisible(hover)
        return content
    }
}
