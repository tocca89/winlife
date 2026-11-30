import AppKit
import UniformTypeIdentifiers

/// Shottr-like editor: one compact row of icon buttons in the title bar (actions, tools, style), live pixel
/// color / file / image size / zoom on the right, and the screenshot centered with a shadow on a large neutral
/// canvas where annotations may extend beyond the image.
final class EditorWindowController: NSObject, NSWindowDelegate, NSToolbarDelegate {
    private static var open: [EditorWindowController] = []

    let window: EditorWindow
    let canvas: EditorCanvas
    private let scrollView = ZoomScrollView()
    private let scale: CGFloat
    private var toolButtons: [EditorTool: ToolButton] = [:]
    private let backdropButton = ToolButton()
    private let styleButton = StyleDotButton()
    private let dragButton = DragOutButton()
    private let hoverSwatch = SwatchView()
    private let hoverLabel = InfoLabel()
    private let fileLabel = InfoLabel()
    private let sizeLabel = InfoLabel()
    private let zoomLabel = InfoLabel()
    private var popover: NSPopover?
    private var tips: [HoverTipTracker] = []

    /// The capture's file (auto-saved) — rewritten after edits.
    private(set) var fileURL: URL?
    /// Edits not yet written to `fileURL`.
    private var dirty = false
    private var everEdited = false
    private var autosaveWork: DispatchWorkItem?

    private static let leftItem = NSToolbarItem.Identifier("winlife.editor.left")
    private static let infoItem = NSToolbarItem.Identifier("winlife.editor.info")

    @discardableResult
    static func show(image: CGImage, scale: CGFloat, fileURL: URL? = nil) -> EditorWindowController {
        let c = EditorWindowController(image: image, scale: scale, fileURL: fileURL)
        open.append(c)
        NSApp.activate(ignoringOtherApps: true)
        c.window.makeKeyAndOrderFront(nil)
        c.window.makeFirstResponder(c.canvas)
        c.window.layoutIfNeeded()
        c.zoomToInitial()
        return c
    }

    static func closeAll() { for c in open { c.window.close() } }

    /// Builds the editor without showing it (design snapshots, `--snapshot-editor`).
    static func makeOffscreen(image: CGImage, scale: CGFloat, fileURL: URL? = nil) -> EditorWindowController {
        let c = EditorWindowController(image: image, scale: scale, fileURL: fileURL)
        c.window.layoutIfNeeded()
        c.zoomToFit()
        return c
    }

    private init(image: CGImage, scale: CGFloat, fileURL: URL?) {
        self.scale = max(1, scale)
        self.fileURL = fileURL
        canvas = EditorCanvas(image: image, scale: scale)
        window = EditorWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 640),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        super.init()
        window.title = fileURL?.lastPathComponent ?? L("Screenshot")
        window.representedURL = fileURL
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.controller = self
        window.minSize = CGSize(width: 960, height: 360)
        buildToolbar()
        buildContent()
        sizeWindow()
        canvas.shadows = UserDefaults.standard.object(forKey: StylePopoverController.shadowsKey) as? Bool ?? true
        canvas.arrowStyle = ArrowStyle(rawValue: UserDefaults.standard.string(forKey: StylePopoverController.arrowKey) ?? "") ?? .fat
        canvas.onChange = { [weak self] in self?.documentChanged() }
        canvas.onHover = { [weak self] c in self?.showHover(c) }
        canvas.onTab = { [weak self] in self?.copyHoverColor() }
        canvas.onEscapeClose = { [weak self] in self?.window.performClose(nil) }
        canvas.onCropApplied = { [weak self] in self?.zoomToFit() }
        canvas.onSelection = { [weak self] in self?.refresh() }
        showHover(nil)
        refresh()
    }

    // MARK: Toolbar

    private func buildToolbar() {
        let tb = NSToolbar(identifier: "winlife.editor")
        tb.delegate = self
        tb.displayMode = .iconOnly
        tb.allowsUserCustomization = false
        tb.showsBaselineSeparator = false
        window.toolbar = tb
        window.toolbarStyle = .unifiedCompact
        window.titlebarSeparatorStyle = .none
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.leftItem, .flexibleSpace, Self.infoItem]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.leftItem, .flexibleSpace, Self.infoItem]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        item.view = id == Self.leftItem ? leftRow() : infoRow()
        return item
    }

    private func tip(_ v: NSView, _ title: String, _ shortcut: String? = nil) {
        tips.append(HoverTipTracker(view: v, title: title, shortcut: shortcut))
    }

    private func leftRow() -> NSView {
        func action(_ symbol: String, _ title: String, _ shortcut: String?, _ sel: Selector, _ b: ToolButton = ToolButton()) -> ToolButton {
            b.configure(symbol: symbol, tip: title, target: self, action: sel)
            tip(b, title, shortcut)
            return b
        }
        dragButton.fileProvider = { [weak self] in self?.fileForDragging() }
        dragButton.thumbnail = { [weak self] in
            guard let self, let img = self.canvas.flattened() else { return nil }
            return NSImage(cgImage: img, size: CGSize(width: CGFloat(img.width) / self.scale, height: CGFloat(img.height) / self.scale))
        }
        var views: [NSView] = [
            action("doc.on.doc", L("Copia"), "⌘C", #selector(copyImage)),
            action("square.and.arrow.down", L("Salva"), "⌘S", #selector(save)),
            ToolbarSeparator(),
            action("pin", L("Fissa sullo schermo"), "⌘P", #selector(pin)),
            action("hand.draw", L("Trascina l'immagine in un'altra app"), nil, #selector(noop), dragButton),
            action("eye.slash", L("Nascondi dati personali"), nil, #selector(redactPersonalInfo)),
            ToolbarSeparator(),
        ]
        for t in EditorTool.allCases {
            let b = ToolButton()
            b.configure(symbol: t.symbol, tip: t.title, target: self, action: #selector(toolTapped(_:)))
            b.tag = EditorTool.allCases.firstIndex(of: t) ?? 0
            tip(b, t.title, EditorCanvas.toolKeys[t].map { String($0).uppercased() })
            toolButtons[t] = b
            views.append(b)
        }
        backdropButton.configure(symbol: "photo.artframe", tip: L("Sfondo e margine"), target: self, action: #selector(toggleBackdrop))
        tip(backdropButton, L("Sfondo e margine"))
        styleButton.target = self
        styleButton.action = #selector(showStyle(_:))
        tip(styleButton, L("Colore, spessore e stile"))
        views += [ToolbarSeparator(), backdropButton, styleButton]
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.spacing = 2
        return row
    }

    private func infoRow() -> NSView {
        hoverLabel.set(top: "#000000", bottom: L("Tab per copiare"))
        fileLabel.set(top: "", bottom: "")
        sizeLabel.set(top: "", bottom: L("Dimensioni"))
        zoomLabel.set(top: "", bottom: L("Zoom"))
        fileLabel.lineBreakMode = .byTruncatingMiddle
        fileLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 170).isActive = true
        let hover = NSStackView(views: [hoverSwatch, hoverLabel])
        hover.spacing = 6
        tip(hover, L("Colore sotto il cursore"), L("Tab per copiare"))
        tip(fileLabel, L("File salvato: clic per mostrarlo nel Finder"))
        tip(sizeLabel, L("Dimensioni dell'immagine"))
        tip(zoomLabel, L("Zoom: clic per alternare adatta / 100 %"), "⌘0 · ⌘1")
        fileLabel.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(revealFile)))
        zoomLabel.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(toggleZoom)))
        let row = NSStackView(views: [hover, ToolbarSeparator(), fileLabel, ToolbarSeparator(), sizeLabel, ToolbarSeparator(), zoomLabel])
        row.orientation = .horizontal
        row.spacing = 10
        return row
    }

    // MARK: Content

    private func buildContent() {
        scrollView.documentView = canvas
        // Like Shottr: no scroll bars, the canvas pans with the trackpad / scroll wheel.
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.allowsMagnification = true
        scrollView.minMagnification = 0.05
        scrollView.maxMagnification = 32
        scrollView.drawsBackground = true
        scrollView.backgroundColor = EditorCanvas.background
        scrollView.automaticallyAdjustsContentInsets = true
        scrollView.onZoom = { [weak self] in self?.recenterIfFits(); self?.refresh() }
        // After a trackpad pinch AppKit keeps showing the bitmap drawn at the old zoom, just scaled: text turns
        // ragged. Redraw the canvas at the new zoom when the gesture ends (refresh() marks it dirty).
        NotificationCenter.default.addMainObserver(forName: NSScrollView.didEndLiveMagnifyNotification, object: scrollView) { [weak self] _ in
            self?.recenterIfFits()
            self?.refresh()
        }
        // While the pinch is in progress, scale that bitmap with mipmaps instead of plain bilinear sampling.
        canvas.wantsLayer = true
        canvas.layer?.minificationFilter = .trilinear
        window.contentView = scrollView
    }

    /// Window sized to the image (plus margins) at 100 %, up to 85 % of the screen.
    /// Zoom the editor opens at (like Shottr: a bit smaller than 100 %, so the whole capture is in view).
    static let initialZoom: CGFloat = 0.7
    /// Room around the image when the window opens (points).
    private static let openMargin: CGFloat = 36
    /// The title-bar toolbar needs this width to show every tool without the overflow menu.
    private static let minWindowWidth: CGFloat = 1120

    /// Window sized snugly around the image at `initialZoom` (smaller if the screen is smaller), centered.
    private func sizeWindow() {
        let screen = Displays.screenUnderCursor ?? NSScreen.main
        guard let vf = screen?.visibleFrame else { window.center(); return }
        let img = CGSize(width: canvas.imageRect.width / scale, height: canvas.imageRect.height / scale)
        let maxW = vf.width * 0.9, maxH = vf.height * 0.9
        let titleBar = window.frame.height - window.contentLayoutRect.height
        let zoom = min(Self.initialZoom, (maxW - 2 * Self.openMargin) / max(1, img.width),
                       (maxH - titleBar - 2 * Self.openMargin) / max(1, img.height))
        let w = min(maxW, max(Self.minWindowWidth, img.width * zoom + 2 * Self.openMargin))
        let h = min(maxH, max(360, img.height * zoom + 2 * Self.openMargin + titleBar))
        window.setFrame(CGRect(x: vf.midX - w / 2, y: vf.midY - h / 2, width: w, height: h).integral, display: false)
    }

    /// Opening zoom: `initialZoom`, or less if the image doesn't fit the window at that zoom. Centered.
    func zoomToInitial() {
        let clip = scrollView.contentView
        let insets = clip.contentInsets
        let mag = scrollView.magnification
        let availW = clip.bounds.width * mag - insets.left - insets.right - 2 * Self.openMargin
        let availH = clip.bounds.height * mag - insets.top - insets.bottom - 2 * Self.openMargin
        let target = canvas.contentRect
        let sizePt = CGSize(width: target.width / scale, height: target.height / scale)
        guard sizePt.width > 0, sizePt.height > 0, availW > 0, availH > 0 else { zoomToFit(); return }
        let m = min(Self.initialZoom, availW / sizePt.width, availH / sizePt.height)
        scrollView.magnification = max(scrollView.minMagnification, m)
        center(on: CGPoint(x: target.midX, y: target.midY))
        refresh()
    }

    /// After a zoom: if the whole image is visible, put it in the middle of the window (zooming around the
    /// cursor or the old visible center otherwise leaves it off to one side).
    private func recenterIfFits() {
        let clip = scrollView.contentView
        let mag = max(0.01, scrollView.magnification)
        let insets = clip.contentInsets
        let visW = clip.bounds.width - (insets.left + insets.right) / mag
        let visH = clip.bounds.height - (insets.top + insets.bottom) / mag
        let c = canvas.contentRect
        guard c.width <= visW + 0.5, c.height <= visH + 0.5 else { return }
        center(on: CGPoint(x: c.midX, y: c.midY))
    }

    private func refresh() {
        canvas.needsDisplay = true // redraw at the current zoom (see didEndLiveMagnify above)
        for (t, b) in toolButtons { b.isActive = t == canvas.tool }
        backdropButton.isActive = canvas.doc.backdrop
        styleButton.color = canvas.selected?.color ?? canvas.color
        let r = canvas.contentRect
        sizeLabel.set(top: "\(Int((r.width / scale).rounded()))×\(Int((r.height / scale).rounded())) pt",
                      bottom: canvas.doc.crop != nil ? L("Ritagliata") : L("Dimensioni"))
        zoomLabel.set(top: "\(Int((scrollView.magnification * 100).rounded()))%", bottom: L("Zoom"))
        if let u = fileURL {
            fileLabel.set(top: u.lastPathComponent, bottom: dirty ? L("Salvataggio…") : L("Salvato"))
        } else {
            fileLabel.set(top: L("Non salvato"), bottom: L("⌘S per salvare"))
        }
    }

    private func showHover(_ c: ColorValue?) {
        hoverSwatch.color = c
        hoverLabel.set(top: c?.hex() ?? "—", bottom: L("Tab per copiare"))
    }

    private func copyHoverColor() {
        guard let c = canvas.hoveredColor else { return }
        let hex = c.hex()
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(hex, forType: .string)
        HUD.shared.success(L("Copiato: %@", hex), urls: [])
    }

    // MARK: Autosave

    private func documentChanged() {
        dirty = true
        everEdited = true
        refresh()
        guard AutoSave.shouldAutoWrite(fileURL: fileURL, dirty: dirty, enabled: ShotPrefs.autoSave) else { return }
        autosaveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.writeBack() }
        autosaveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: w)
    }

    /// Rewrites the capture's file with the current edits.
    @discardableResult
    private func writeBack() -> Bool {
        autosaveWork?.cancel()
        autosaveWork = nil
        guard let u = fileURL, dirty, let img = canvas.flattened() else { return false }
        do {
            try ShotOutput.write(img, scale: scale, to: u)
            dirty = false
            refresh()
            return true
        } catch {
            HUD.shared.failure(L("Impossibile salvare lo screenshot: %@", error.localizedDescription))
            return false
        }
    }

    // MARK: Actions

    @objc private func noop() {}

    @objc private func toolTapped(_ sender: NSButton) {
        guard EditorTool.allCases.indices.contains(sender.tag) else { return }
        canvas.tool = EditorTool.allCases[sender.tag]
        window.makeFirstResponder(canvas)
        refresh()
    }

    @objc private func toggleBackdrop() {
        canvas.setBackdrop(!canvas.doc.backdrop)
        refresh()
    }

    @objc private func showStyle(_ sender: NSButton) {
        if let p = popover, p.isShown { p.close(); return }
        let sel = canvas.selected
        let start = StylePopoverController.Style(
            color: sel?.color ?? canvas.color,
            width: sel.map { $0.width / scale } ?? canvas.strokeWidth,
            shadows: sel?.shadow ?? canvas.shadows,
            arrowStyle: sel?.arrowStyle ?? canvas.arrowStyle)
        let vc = StylePopoverController(style: start) { [weak self] st in
            guard let self else { return }
            // With a selection the popover edits it; the choice also becomes the style for new annotations.
            if self.canvas.selected != nil {
                self.canvas.applyStyleToSelection(color: st.color, width: st.width, shadows: st.shadows, arrowStyle: st.arrowStyle)
            }
            self.canvas.color = st.color
            self.canvas.strokeWidth = st.width
            self.canvas.shadows = st.shadows
            self.canvas.arrowStyle = st.arrowStyle
            UserDefaults.standard.set(st.shadows, forKey: StylePopoverController.shadowsKey)
            UserDefaults.standard.set(st.arrowStyle.rawValue, forKey: StylePopoverController.arrowKey)
            self.refresh()
        }
        let p = NSPopover()
        p.behavior = .transient
        p.contentViewController = vc
        p.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
        popover = p
    }

    @objc func undo() { canvas.undo() }
    @objc func redo() { canvas.redo() }
    @objc func duplicate() { canvas.duplicateSelection() }

    @objc func copyImage() {
        guard let img = canvas.flattened() else { return }
        ShotOutput.copy(img, scale: scale)
        HUD.shared.success(L("Screenshot copiato"), urls: [])
    }

    @objc func save() {
        switch AutoSave.manualSave(fileURL: fileURL, dirty: dirty) {
        case .alreadySaved(let u):
            HUD.shared.success(L("Già salvato: %@", u.lastPathComponent), urls: [u])
        case .overwrite(let u):
            if writeBack() { HUD.shared.success(L("Salvato: %@", u.lastPathComponent), urls: [u]) }
        case .createNew:
            guard let img = canvas.flattened(), let url = ShotOutput.saveToFolder(img, scale: scale) else { return }
            setFile(url)
            HUD.shared.success(L("Salvato in %@", url.deletingLastPathComponent().lastPathComponent), urls: [url])
        }
    }

    private func setFile(_ url: URL) {
        fileURL = url
        dirty = false
        window.representedURL = url
        window.title = url.lastPathComponent
        refresh()
    }

    @objc func saveAs() {
        guard let img = canvas.flattened() else { return }
        let p = NSSavePanel()
        p.allowedContentTypes = [.png]
        p.nameFieldStringValue = fileURL?.lastPathComponent ?? ShotGeometry.fileName(for: Date())
        p.directoryURL = ShotPrefs.folder
        p.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .OK, let url = p.url, let self else { return }
            do {
                try ShotOutput.write(img, scale: self.scale, to: url)
                self.setFile(url)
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

    @objc private func revealFile() {
        if let u = fileURL { NSWorkspace.shared.activateFileViewerSelecting([u]) }
    }

    /// File to drag out: the up-to-date capture file, or a temporary PNG.
    private func fileForDragging() -> URL? {
        if fileURL != nil, dirty { writeBack() }
        if let u = fileURL, !dirty { return u }
        guard let img = canvas.flattened() else { return nil }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("WinLife Screenshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(ShotGeometry.fileName(for: Date()))
        do { try ShotOutput.write(img, scale: scale, to: url) } catch { return nil }
        return url
    }

    /// Covers e-mail addresses, phone / card numbers, IBANs and IP addresses with pixelation (one undo step).
    @objc private func redactPersonalInfo() {
        let base = canvas.renderer.base
        HUD.shared.working(L("Cerco dati personali…"))
        Task { [weak self] in
            do {
                let boxes = try await OCR.personalInfoBoxes(base)
                guard let self else { return }
                guard !boxes.isEmpty else { HUD.shared.success(L("Nessun dato personale trovato"), urls: []); return }
                self.canvas.mutateDocument { doc in
                    doc.change { s in
                        for r in boxes {
                            s.annotations.append(Annotation(kind: .pixelate, points: [CGPoint(x: r.minX, y: r.minY),
                                                                                      CGPoint(x: r.maxX, y: r.maxY)]))
                        }
                    }
                }
                HUD.shared.success(L("Nascosti %d elementi", boxes.count), urls: [])
            } catch {
                HUD.shared.failure(error.localizedDescription)
            }
        }
    }

    // MARK: Zoom

    /// Fits the image (or the crop) in the window, at most 100 %, and centers it.
    func zoomToFit() {
        let clip = scrollView.contentView
        let insets = clip.contentInsets
        let target = canvas.contentRect
        let mag = scrollView.magnification
        let availW = clip.bounds.width * mag - insets.left - insets.right - 80
        let availH = clip.bounds.height * mag - insets.top - insets.bottom - 80
        let sizePt = CGSize(width: target.width / scale, height: target.height / scale)
        guard sizePt.width > 0, sizePt.height > 0, availW > 0, availH > 0 else { return }
        let m = min(1, min(availW / sizePt.width, availH / sizePt.height))
        scrollView.magnification = max(scrollView.minMagnification, m)
        center(on: CGPoint(x: target.midX, y: target.midY))
        refresh()
    }

    /// 100 %: one image pixel per device pixel on the capture's display.
    /// Sets the zoom directly (testing: `WinLife --edit <png> <zoom>`).
    func setZoom(_ m: CGFloat) {
        // Same path as ⌘+ / ⌘- (so the test exercises what the user does).
        zoom(by: m / max(0.01, scrollView.magnification))
    }

    func zoomToActualSize() {
        let v = canvas.visibleRect
        scrollView.magnification = 1
        center(on: canvas.contentRect.contains(CGPoint(x: v.midX, y: v.midY)) ? CGPoint(x: v.midX, y: v.midY)
                                                                              : CGPoint(x: canvas.contentRect.midX, y: canvas.contentRect.midY))
        refresh()
    }

    @objc private func toggleZoom() {
        if abs(scrollView.magnification - 1) < 0.01 { zoomToFit() } else { zoomToActualSize() }
    }

    /// Scrolls so `p` (canvas pixels) is in the middle of the visible area.
    private func center(on p: CGPoint) {
        let clip = scrollView.contentView
        let inClip = canvas.convert(p, to: clip)
        let insets = clip.contentInsets
        let mag = scrollView.magnification
        let visibleH = clip.bounds.height - (insets.top + insets.bottom) / mag
        let origin = CGPoint(x: inClip.x - clip.bounds.width / 2, y: inClip.y - visibleH / 2 - insets.top / mag)
        clip.scroll(to: clip.constrainBoundsRect(CGRect(origin: origin, size: clip.bounds.size)).origin)
        scrollView.reflectScrolledClipView(clip)
    }

    func zoom(by factor: CGFloat) {
        // ⌘+ / ⌘−: zoom around the image's center when it's in view, otherwise around what's on screen.
        let v = canvas.visibleRect, c = canvas.contentRect
        let anchor = v.contains(CGPoint(x: c.midX, y: c.midY)) || c.width <= v.width ? CGPoint(x: c.midX, y: c.midY)
                                                                                    : CGPoint(x: v.midX, y: v.midY)
        scrollView.setMagnification(scrollView.magnification * factor, centeredAt: anchor)
        recenterIfFits()
        refresh()
    }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        canvas.endTextEditing()
        popover?.close()
        HoverTip.shared.hide()
        if ShotPrefs.autoSave { writeBack() }
        if everEdited, ShotPrefs.autoCopy, let img = canvas.flattened() { ShotOutput.copy(img, scale: scale) }
        Self.open.removeAll { $0 === self }
    }

    func windowDidResize(_ notification: Notification) { refresh() }
}

extension EditorCanvas {
    func setBackdrop(_ on: Bool) {
        mutateDocument { $0.setBackdrop(on) }
    }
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
        case "d": c.duplicate()
        case "p": c.pin()
        case "w": close()
        case "+", "=": c.zoom(by: 1.25)
        case "-": c.zoom(by: 0.8)
        case "0": c.zoomToFit()
        case "1": c.zoomToActualSize()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}

// MARK: - Title bar controls

/// Small monochrome icon button; the active tool gets a subtle rounded highlight.
class ToolButton: NSButton {
    var isActive = false { didSet { if isActive != oldValue { needsDisplay = true } } }

    func configure(symbol: String, tip: String, target: AnyObject, action: Selector) {
        isBordered = false
        bezelStyle = .regularSquare
        imagePosition = .imageOnly
        let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?.withSymbolConfiguration(cfg)
        contentTintColor = .labelColor
        toolTip = tip
        self.target = target
        self.action = action
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 26).isActive = true
        heightAnchor.constraint(equalToConstant: 24).isActive = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if isActive || isHighlighted {
            NSColor.labelColor.withAlphaComponent(isActive ? 0.12 : 0.07).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).fill()
        }
        super.draw(dirtyRect)
    }
}

/// Current annotation color; opens the color/width popover.
final class StyleDotButton: NSButton {
    var color: ShotColor = .red { didSet { needsDisplay = true } }

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 26, height: 24))
        isBordered = false
        title = ""
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 26).isActive = true
        heightAnchor.constraint(equalToConstant: 24).isActive = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let d: CGFloat = 15
        let r = CGRect(x: (bounds.width - d) / 2, y: (bounds.height - d) / 2, width: d, height: d)
        NSColor(srgbRed: color.r, green: color.g, blue: color.b, alpha: 1).setFill()
        NSBezierPath(ovalIn: r).fill()
        NSColor.separatorColor.setStroke()
        let ring = NSBezierPath(ovalIn: r.insetBy(dx: -2, dy: -2))
        ring.lineWidth = 1
        ring.stroke()
    }
}

final class ToolbarSeparator: NSView {
    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 9).isActive = true
        heightAnchor.constraint(equalToConstant: 18).isActive = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        CGRect(x: bounds.midX - 0.5, y: 2, width: 1, height: bounds.height - 4).fill()
    }
}

/// Two-line label: value on top, caption below (as in Shottr's title bar). One text field with tight line
/// heights so both lines fit the compact title bar.
final class InfoLabel: NSTextField {
    private var current = ("", "")

    init() {
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = false
        maximumNumberOfLines = 2
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 26).isActive = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func set(top: String, bottom: String) {
        guard current != (top, bottom) else { return }
        current = (top, bottom)
        let p = NSMutableParagraphStyle()
        p.minimumLineHeight = 12.5
        p.maximumLineHeight = 12.5
        let s = NSMutableAttributedString(string: top + "\n", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.labelColor,
            .paragraphStyle: p,
        ])
        s.append(NSAttributedString(string: bottom, attributes: [
            .font: NSFont.systemFont(ofSize: 9.5), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: p,
        ]))
        attributedStringValue = s
    }
}

final class SwatchView: NSView {
    var color: ColorValue? { didSet { needsDisplay = true } }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 16).isActive = true
        heightAnchor.constraint(equalToConstant: 16).isActive = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 1, dy: 1)
        if let c = color {
            NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1).setFill()
            NSBezierPath(ovalIn: r).fill()
        }
        NSColor.separatorColor.setStroke()
        NSBezierPath(ovalIn: r).stroke()
    }
}

/// Color presets, custom color well and stroke width, shown from the color dot.
final class StylePopoverController: NSViewController {
    static let presets: [ShotColor] = [
        .red, ShotColor(r: 1, g: 0.58, b: 0), .yellow, ShotColor(r: 0.2, g: 0.78, b: 0.35),
        ShotColor(r: 0, g: 0.48, b: 1), ShotColor(r: 0.69, g: 0.32, b: 0.87), ShotColor(r: 0, g: 0, b: 0), ShotColor(r: 1, g: 1, b: 1),
    ]
    static let widths: [CGFloat] = [2, 4, 6, 10, 16]

    static let shadowsKey = "screenshot.editor.shadows"
    static let arrowKey = "screenshot.editor.arrowStyle"

    struct Style {
        var color: ShotColor
        var width: CGFloat
        var shadows: Bool
        var arrowStyle: ArrowStyle
    }

    private var style: Style
    private let onChange: (Style) -> Void
    private let well = NSColorWell(style: .minimal)
    private let widthControl = NSSegmentedControl()
    private let arrowControl = NSSegmentedControl()
    private let shadowBox = NSButton(checkboxWithTitle: L("Ombra"), target: nil, action: nil)

    init(style: Style, onChange: @escaping (Style) -> Void) {
        self.style = style
        self.onChange = onChange
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let swatches = NSStackView(views: Self.presets.enumerated().map { i, c in
            let b = StyleDotButton()
            b.color = c
            b.tag = i
            b.target = self
            b.action = #selector(presetTapped(_:))
            return b
        })
        swatches.spacing = 2
        well.color = NSColor(srgbRed: style.color.r, green: style.color.g, blue: style.color.b, alpha: 1)
        well.target = self
        well.action = #selector(wellChanged)
        well.widthAnchor.constraint(equalToConstant: 38).isActive = true
        widthControl.segmentCount = Self.widths.count
        for (i, w) in Self.widths.enumerated() {
            widthControl.setLabel("\(Int(w))", forSegment: i)
            widthControl.setWidth(30, forSegment: i)
        }
        widthControl.selectedSegment = Self.widths.firstIndex(of: style.width) ?? 1
        widthControl.target = self
        widthControl.action = #selector(widthChanged)
        widthControl.controlSize = .small
        let custom = NSStackView(views: [NSTextField(labelWithString: L("Personalizzato")), well])
        let widthRow = NSStackView(views: [NSTextField(labelWithString: L("Spessore")), widthControl])
        arrowControl.segmentCount = 2
        arrowControl.setLabel(L("Piena"), forSegment: 0)
        arrowControl.setLabel(L("Sottile"), forSegment: 1)
        arrowControl.selectedSegment = style.arrowStyle == .fat ? 0 : 1
        arrowControl.controlSize = .small
        arrowControl.target = self
        arrowControl.action = #selector(arrowChanged)
        let arrowRow = NSStackView(views: [NSTextField(labelWithString: L("Freccia")), arrowControl])
        shadowBox.state = style.shadows ? .on : .off
        shadowBox.target = self
        shadowBox.action = #selector(shadowChanged)
        let stack = NSStackView(views: [swatches, custom, widthRow, arrowRow, shadowBox])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        view = stack
    }

    @objc private func presetTapped(_ sender: NSButton) {
        style.color = Self.presets[sender.tag]
        well.color = NSColor(srgbRed: style.color.r, green: style.color.g, blue: style.color.b, alpha: 1)
        onChange(style)
    }

    @objc private func wellChanged() {
        guard let c = well.color.usingColorSpace(.sRGB) else { return }
        style.color = ShotColor(r: c.redComponent, g: c.greenComponent, b: c.blueComponent)
        onChange(style)
    }

    @objc private func widthChanged() {
        let i = widthControl.selectedSegment
        guard Self.widths.indices.contains(i) else { return }
        style.width = Self.widths[i]
        onChange(style)
    }

    @objc private func arrowChanged() {
        style.arrowStyle = arrowControl.selectedSegment == 1 ? .thin : .fat
        onChange(style)
    }

    @objc private func shadowChanged() {
        style.shadows = shadowBox.state == .on
        onChange(style)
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
        // Whole units keep the image on device-pixel boundaries at 100 % (no half-pixel blur).
        if r.width > f.width { r.origin.x = ((f.width - r.width) / 2).rounded() }
        if r.height > f.height { r.origin.y = ((f.height - r.height) / 2).rounded() }
        return r
    }
}
