import AppKit
import UniformTypeIdentifiers

/// Shottr-like editor: toolbar, zoomable canvas, status bar, Copy / Save / Save As / Pin.
final class EditorWindowController: NSObject, NSWindowDelegate {
    private static var open: [EditorWindowController] = []

    let window: EditorWindow
    let canvas: EditorCanvas
    private let scrollView = ZoomScrollView()
    private let toolControl = NSSegmentedControl()
    private let colorWell = NSColorWell(style: .minimal)
    private let widthPopup = NSPopUpButton()
    private let undoButton = NSButton()
    private let redoButton = NSButton()
    private let status = NSTextField(labelWithString: "")
    private let scale: CGFloat
    private var statusOverride: String?

    static let widths: [CGFloat] = [2, 4, 6, 10, 16]

    @discardableResult
    static func show(image: CGImage, scale: CGFloat) -> EditorWindowController {
        let c = EditorWindowController(image: image, scale: scale)
        open.append(c)
        NSApp.activate(ignoringOtherApps: true)
        c.window.makeKeyAndOrderFront(nil)
        c.window.makeFirstResponder(c.canvas)
        c.window.layoutIfNeeded()
        c.zoomToFit()
        return c
    }

    static func closeAll() { for c in open { c.window.close() } }

    private init(image: CGImage, scale: CGFloat) {
        self.scale = max(1, scale)
        canvas = EditorCanvas(image: image, scale: scale)
        window = EditorWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 640),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        super.init()
        window.title = L("Screenshot")
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.controller = self
        window.minSize = CGSize(width: 640, height: 360)
        buildUI()
        sizeWindow()
        canvas.onChange = { [weak self] in self?.refresh() }
        canvas.onStatus = { [weak self] s in self?.statusOverride = s; self?.refresh() }
        refresh()
    }

    // MARK: Layout

    private func buildUI() {
        toolControl.segmentCount = EditorTool.allCases.count
        toolControl.trackingMode = .selectOne
        for (i, t) in EditorTool.allCases.enumerated() {
            toolControl.setImage(NSImage(systemSymbolName: t.symbol, accessibilityDescription: t.title), forSegment: i)
            toolControl.setToolTip(t.title, forSegment: i)
            toolControl.setWidth(30, forSegment: i)
        }
        toolControl.selectedSegment = EditorTool.allCases.firstIndex(of: canvas.tool) ?? 0
        toolControl.target = self
        toolControl.action = #selector(toolChanged)

        colorWell.color = NSColor(srgbRed: ShotColor.red.r, green: ShotColor.red.g, blue: ShotColor.red.b, alpha: 1)
        colorWell.target = self
        colorWell.action = #selector(colorChanged)
        colorWell.toolTip = L("Colore")

        for w in Self.widths { widthPopup.addItem(withTitle: "\(Int(w)) pt") }
        widthPopup.selectItem(at: 1)
        widthPopup.target = self
        widthPopup.action = #selector(widthChanged)
        widthPopup.toolTip = L("Spessore")
        widthPopup.controlSize = .small

        func iconButton(_ symbol: String, _ tip: String, _ action: Selector, _ b: NSButton = NSButton()) -> NSButton {
            b.bezelStyle = .texturedRounded
            b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
            b.toolTip = tip
            b.target = self
            b.action = action
            return b
        }
        func textButton(_ title: String, _ action: Selector) -> NSButton {
            let b = NSButton(title: title, target: self, action: action)
            b.bezelStyle = .texturedRounded
            return b
        }

        let bar = NSStackView(views: [
            toolControl, colorWell, widthPopup,
            iconButton("arrow.uturn.backward", L("Annulla (⌘Z)"), #selector(undo), undoButton),
            iconButton("arrow.uturn.forward", L("Ripeti (⇧⌘Z)"), #selector(redo), redoButton),
            NSView(),
            iconButton("pin", L("Fissa sullo schermo"), #selector(pin)),
            textButton(L("Copia"), #selector(copyImage)),
            textButton(L("Salva"), #selector(save)),
            textButton(L("Salva come…"), #selector(saveAs)),
        ])
        bar.orientation = .horizontal
        bar.spacing = 6
        bar.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        bar.setHuggingPriority(.defaultLow, for: .horizontal)
        bar.views[5].setContentHuggingPriority(.init(1), for: .horizontal)
        colorWell.widthAnchor.constraint(equalToConstant: 38).isActive = true

        scrollView.documentView = canvas
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.allowsMagnification = true
        scrollView.minMagnification = 0.05
        scrollView.maxMagnification = 32
        scrollView.backgroundColor = NSColor.underPageBackgroundColor
        scrollView.drawsBackground = true
        scrollView.onZoom = { [weak self] in self?.refresh() }

        status.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail

        let root = NSView()
        for v in [bar, scrollView, status] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: bar.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            status.topAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: 4),
            status.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            status.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            status.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -5),
        ])
        window.contentView = root
    }

    /// Window as large as the image at 100 %, up to 85 % of the screen.
    private func sizeWindow() {
        let screen = Displays.screenUnderCursor ?? NSScreen.main
        guard let vf = screen?.visibleFrame else { window.center(); return }
        let img = canvas.frame.size
        let w = min(max(img.width + 40, 720), vf.width * 0.85)
        let h = min(max(img.height + 110, 420), vf.height * 0.85)
        window.setFrame(CGRect(x: vf.midX - w / 2, y: vf.midY - h / 2, width: w, height: h), display: false)
    }

    private func refresh() {
        undoButton.isEnabled = canvas.doc.canUndo
        redoButton.isEnabled = canvas.doc.canRedo
        if let i = EditorTool.allCases.firstIndex(of: canvas.tool), toolControl.selectedSegment != i { toolControl.selectedSegment = i }
        let img = canvas.renderer.imageSize
        var parts = ["\(Int(img.width)) × \(Int(img.height)) px", "\(Int((scrollView.magnification * 100).rounded())) %"]
        if let c = canvas.doc.crop { parts.append(L("ritaglio %d × %d", Int(c.width), Int(c.height))) }
        if let s = statusOverride { parts.append(s) }
        parts.append(canvas.tool.title)
        status.stringValue = parts.joined(separator: "   ·   ")
    }

    // MARK: Toolbar actions

    @objc private func toolChanged() {
        let i = toolControl.selectedSegment
        guard EditorTool.allCases.indices.contains(i) else { return }
        canvas.tool = EditorTool.allCases[i]
        statusOverride = nil
        window.makeFirstResponder(canvas)
        refresh()
    }

    @objc private func colorChanged() {
        guard let c = colorWell.color.usingColorSpace(.sRGB) else { return }
        canvas.color = ShotColor(r: c.redComponent, g: c.greenComponent, b: c.blueComponent)
    }

    @objc private func widthChanged() {
        let i = widthPopup.indexOfSelectedItem
        if Self.widths.indices.contains(i) { canvas.strokeWidth = Self.widths[i] }
    }

    @objc func undo() { canvas.undo() }
    @objc func redo() { canvas.redo() }

    @objc func copyImage() {
        guard let img = canvas.flattened() else { return }
        ShotOutput.copy(img, scale: scale)
        HUD.shared.success(L("Screenshot copiato"), urls: [])
    }

    @objc func save() {
        guard let img = canvas.flattened(), let url = ShotOutput.saveToFolder(img, scale: scale) else { return }
        window.representedURL = url
        window.title = url.lastPathComponent
        HUD.shared.success(L("Salvato in %@", url.deletingLastPathComponent().lastPathComponent), urls: [url])
    }

    @objc func saveAs() {
        guard let img = canvas.flattened() else { return }
        let p = NSSavePanel()
        p.allowedContentTypes = [.png]
        p.nameFieldStringValue = ShotGeometry.fileName(for: Date())
        p.directoryURL = ShotPrefs.folder
        p.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .OK, let url = p.url, let self else { return }
            do {
                try ShotOutput.write(img, scale: self.scale, to: url)
                self.window.title = url.lastPathComponent
                HUD.shared.success(L("Salvato"), urls: [url])
            } catch {
                HUD.shared.failure(L("Impossibile salvare lo screenshot: %@", error.localizedDescription))
            }
        }
    }

    @objc func pin() {
        guard let img = canvas.flattened() else { return }
        PinWindow.show(image: img, scale: scale, near: window.frame)
    }

    // MARK: Zoom

    func zoomToFit() {
        let clip = scrollView.contentView.bounds.size
        let doc = canvas.frame.size
        guard doc.width > 0, doc.height > 0, clip.width > 0 else { return }
        let m = min(1, min(clip.width * scrollView.magnification / doc.width, clip.height * scrollView.magnification / doc.height))
        scrollView.magnification = max(scrollView.minMagnification, m)
        refresh()
    }

    func zoom(by factor: CGFloat) {
        let center = CGPoint(x: canvas.visibleRect.midX, y: canvas.visibleRect.midY)
        scrollView.setMagnification(scrollView.magnification * factor, centeredAt: center)
        refresh()
    }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        canvas.endTextEditing()
        Self.open.removeAll { $0 === self }
    }

    func windowDidResize(_ notification: Notification) { refresh() }
}

// MARK: - Window with editor shortcuts

final class EditorWindow: NSWindow {
    weak var controller: EditorWindowController?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // While typing a text annotation, let the field editor handle ⌘C/⌘V/⌘Z.
        if firstResponder is NSTextView { return super.performKeyEquivalent(with: event) }
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard mods.contains(.command), let c = controller else { return super.performKeyEquivalent(with: event) }
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let shift = mods.contains(.shift)
        switch key {
        case "c": c.copyImage()
        case "s": shift ? c.saveAs() : c.save()
        case "z": shift ? c.redo() : c.undo()
        case "p": c.pin()
        case "w": close()
        case "+", "=": c.zoom(by: 1.25)
        case "-": c.zoom(by: 0.8)
        case "0": c.zoomToFit()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}

// MARK: - Scroll view: centered document, ⌘/⌥-scroll zoom

final class ZoomScrollView: NSScrollView {
    var onZoom: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        contentView = CenteringClipView()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func scrollWheel(with event: NSEvent) {
        let mods = event.modifierFlags
        guard mods.contains(.command) || mods.contains(.option), let doc = documentView else {
            super.scrollWheel(with: event); return
        }
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.01 : event.scrollingDeltaY * 0.1
        let p = doc.convert(event.locationInWindow, from: nil)
        setMagnification(magnification * (1 + delta), centeredAt: p)
        onZoom?()
    }

    override func magnify(with event: NSEvent) {
        super.magnify(with: event)
        onZoom?()
    }
}

/// Keeps a document smaller than the viewport centered.
final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var r = super.constrainBoundsRect(proposedBounds)
        guard let doc = documentView else { return r }
        let f = doc.frame
        if r.width > f.width { r.origin.x = (f.width - r.width) / 2 }
        if r.height > f.height { r.origin.y = (f.height - r.height) / 2 }
        return r
    }
}
