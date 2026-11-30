import AppKit
import UniformTypeIdentifiers

/// Shottr-like editor: one compact row of icon buttons in the title bar (actions, tools, style), live pixel
/// color / image size / zoom on the right, and the screenshot centered with a shadow on a neutral canvas.
final class EditorWindowController: NSObject, NSWindowDelegate, NSToolbarDelegate {
    private static var open: [EditorWindowController] = []

    let window: EditorWindow
    let canvas: EditorCanvas
    private let container: CanvasContainer
    private let scrollView = ZoomScrollView()
    private let scale: CGFloat
    private var toolButtons: [EditorTool: ToolButton] = [:]
    private let backdropButton = ToolButton()
    private let styleButton = StyleDotButton()
    private let hoverSwatch = SwatchView()
    private let hoverLabel = InfoLabel()
    private let sizeLabel = InfoLabel()
    private let zoomLabel = InfoLabel()
    private var popover: NSPopover?

    private static let leftItem = NSToolbarItem.Identifier("winlife.editor.left")
    private static let infoItem = NSToolbarItem.Identifier("winlife.editor.info")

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

    /// Builds the editor without showing it (design snapshots, `--snapshot-editor`).
    static func makeOffscreen(image: CGImage, scale: CGFloat) -> EditorWindowController {
        let c = EditorWindowController(image: image, scale: scale)
        c.window.layoutIfNeeded()
        c.zoomToFit()
        return c
    }


    private init(image: CGImage, scale: CGFloat) {
        self.scale = max(1, scale)
        canvas = EditorCanvas(image: image, scale: scale)
        container = CanvasContainer(canvas: canvas)
        window = EditorWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 640),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        super.init()
        window.title = L("Screenshot")
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.controller = self
        window.minSize = CGSize(width: 900, height: 360)
        buildToolbar()
        buildContent()
        sizeWindow()
        canvas.shadows = UserDefaults.standard.object(forKey: StylePopoverController.shadowsKey) as? Bool ?? true
        canvas.arrowStyle = ArrowStyle(rawValue: UserDefaults.standard.string(forKey: StylePopoverController.arrowKey) ?? "") ?? .fat
        canvas.onChange = { [weak self] in self?.refresh() }
        canvas.onHover = { [weak self] c in self?.showHover(c) }
        canvas.onTab = { [weak self] in self?.copyHoverColor() }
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

    private func leftRow() -> NSView {
        func action(_ symbol: String, _ tip: String, _ sel: Selector) -> ToolButton {
            let b = ToolButton()
            b.configure(symbol: symbol, tip: tip, target: self, action: sel)
            return b
        }
        var views: [NSView] = [
            action("doc.on.doc", L("Copia (⌘C)"), #selector(copyImage)),
            action("square.and.arrow.down", L("Salva (⌘S)"), #selector(save)),
            ToolbarSeparator(),
            action("pin", L("Fissa sullo schermo (⌘P)"), #selector(pin)),
            ToolbarSeparator(),
        ]
        let keys: [EditorTool: String] = [.select: "V", .text: "T", .measure: "M", .rectangle: "R", .spotlight: "S",
                                          .freehand: "F", .arrow: "A", .erase: "E", .blur: "B", .highlighter: "H",
                                          .pixelate: "P", .marker: "N", .ellipse: "O", .line: "L", .crop: "C", .eyedropper: "I"]
        for t in EditorTool.allCases {
            let b = ToolButton()
            b.configure(symbol: t.symbol, tip: "\(t.title) (\(keys[t] ?? ""))", target: self, action: #selector(toolTapped(_:)))
            b.tag = EditorTool.allCases.firstIndex(of: t) ?? 0
            toolButtons[t] = b
            views.append(b)
        }
        backdropButton.configure(symbol: "photo.artframe", tip: L("Sfondo e margine"), target: self, action: #selector(toggleBackdrop))
        styleButton.target = self
        styleButton.action = #selector(showStyle(_:))
        styleButton.toolTip = L("Colore e spessore")
        views += [ToolbarSeparator(), backdropButton, styleButton]
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.spacing = 2
        return row
    }

    private func infoRow() -> NSView {
        hoverLabel.set(top: "#000000", bottom: L("Tab per copiare"))
        sizeLabel.set(top: "", bottom: L("Dimensioni"))
        zoomLabel.set(top: "", bottom: L("Zoom"))
        let hover = NSStackView(views: [hoverSwatch, hoverLabel])
        hover.spacing = 6
        let row = NSStackView(views: [hover, ToolbarSeparator(), sizeLabel, ToolbarSeparator(), zoomLabel])
        row.orientation = .horizontal
        row.spacing = 10
        return row
    }

    // MARK: Content

    private func buildContent() {
        scrollView.documentView = container
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.allowsMagnification = true
        scrollView.minMagnification = 0.05
        scrollView.maxMagnification = 32
        scrollView.drawsBackground = true
        scrollView.backgroundColor = CanvasContainer.background
        scrollView.automaticallyAdjustsContentInsets = true
        scrollView.onZoom = { [weak self] in self?.refresh() }
        window.contentView = scrollView
    }

    /// Window sized to the image (plus margins) at 100 %, up to 85 % of the screen.
    private func sizeWindow() {
        let screen = Displays.screenUnderCursor ?? NSScreen.main
        guard let vf = screen?.visibleFrame else { window.center(); return }
        let doc = container.frame.size
        let w = min(max(doc.width, 900), vf.width * 0.85)
        let h = min(max(doc.height + 40, 420), vf.height * 0.85)
        window.setFrame(CGRect(x: vf.midX - w / 2, y: vf.midY - h / 2, width: w, height: h), display: false)
    }

    private func refresh() {
        for (t, b) in toolButtons { b.isActive = t == canvas.tool }
        backdropButton.isActive = canvas.doc.backdrop
        container.backdrop = canvas.doc.backdrop
        styleButton.color = canvas.color
        let px = canvas.renderer.imageSize
        let pt = CGSize(width: px.width / scale, height: px.height / scale)
        if let c = canvas.doc.crop {
            sizeLabel.set(top: "\(Int(c.width / scale))×\(Int(c.height / scale)) pt", bottom: L("Ritaglio"))
        } else {
            sizeLabel.set(top: "\(Int(pt.width))×\(Int(pt.height)) pt", bottom: L("Dimensioni"))
        }
        zoomLabel.set(top: "\(Int((scrollView.magnification * 100).rounded()))%", bottom: L("Zoom"))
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

    // MARK: Actions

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
        let vc = StylePopoverController(style: .init(color: canvas.color, width: canvas.strokeWidth, shadows: canvas.shadows,
                                                     arrowStyle: canvas.arrowStyle)) { [weak self] st in
            guard let self else { return }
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
        let insets = scrollView.contentView.contentInsets
        let doc = container.frame.size
        guard doc.width > 0, doc.height > 0, clip.width > 0 else { return }
        let mag = scrollView.magnification
        let availW = clip.width * mag - insets.left - insets.right
        let availH = clip.height * mag - insets.top - insets.bottom
        let m = min(1, min(availW / doc.width, availH / doc.height))
        scrollView.magnification = max(scrollView.minMagnification, m)
        refresh()
    }

    func zoom(by factor: CGFloat) {
        let v = container.visibleRect
        scrollView.setMagnification(scrollView.magnification * factor, centeredAt: CGPoint(x: v.midX, y: v.midY))
        refresh()
    }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        canvas.endTextEditing()
        popover?.close()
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

// MARK: - Canvas container: margin, shadow, faint checkerboard, backdrop preview

final class CanvasContainer: NSView {
    let canvas: EditorCanvas
    private let margin: CGFloat
    var backdrop = false { didSet { if backdrop != oldValue { needsDisplay = true } } }

    /// Light neutral (dark gray in Dark Mode) behind the screenshot.
    static let background = NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.13, alpha: 1) : NSColor(white: 0.95, alpha: 1)
    }
    private static let checker = NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.025) : NSColor(white: 0, alpha: 0.025)
    }

    init(canvas: EditorCanvas) {
        self.canvas = canvas
        let size = canvas.frame.size
        let pad = AnnotationRenderer.backdropPadding(for: canvas.renderer.imageSize) / canvas.imageScale
        margin = max(48, pad + 28, max(size.width, size.height) * 0.05).rounded()
        super.init(frame: CGRect(x: 0, y: 0, width: size.width + 2 * margin, height: size.height + 2 * margin))
        canvas.setFrameOrigin(CGPoint(x: margin, y: margin))
        addSubview(canvas)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        Self.background.setFill()
        dirtyRect.fill()
        // Faint checkerboard.
        let cell: CGFloat = 12
        Self.checker.setFill()
        let x0 = Int(dirtyRect.minX / cell), x1 = Int(dirtyRect.maxX / cell) + 1
        let y0 = Int(dirtyRect.minY / cell), y1 = Int(dirtyRect.maxY / cell) + 1
        for y in y0..<y1 { for x in x0..<x1 where (x + y) % 2 == 0 {
            CGRect(x: CGFloat(x) * cell, y: CGFloat(y) * cell, width: cell, height: cell).fill()
        } }
        let r = canvas.frame
        if backdrop {
            let pad = AnnotationRenderer.backdropPadding(for: canvas.renderer.imageSize) / canvas.imageScale
            AnnotationRenderer.drawBackdropGradient(in: r.insetBy(dx: -pad, dy: -pad), ctx: ctx)
        }
        // Soft drop shadow under the screenshot.
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 3), blur: 18, color: NSColor.black.withAlphaComponent(0.28).cgColor)
        NSColor.white.setFill()
        ctx.fill(r)
        ctx.restoreGState()
    }
}

// MARK: - Title bar controls

/// Small monochrome icon button; the active tool gets a subtle rounded highlight.
final class ToolButton: NSButton {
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
