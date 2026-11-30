import AppKit

// MARK: - Shottr-style hover tooltips

/// Rounded pill shown just below a title-bar control after a short hover: "Testo  (T)".
final class HoverTip {
    static let shared = HoverTip()

    private var panel: NSPanel?
    private let label = NSTextField(labelWithString: "")
    private var pending: DispatchWorkItem?

    func schedule(title: String, shortcut: String?, below view: NSView) {
        pending?.cancel()
        let w = DispatchWorkItem { [weak self, weak view] in
            guard let self, let view else { return }
            self.show(title: title, shortcut: shortcut, below: view)
        }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }

    func hide() {
        pending?.cancel()
        pending = nil
        if let p = panel {
            p.parent?.removeChildWindow(p)
            p.orderOut(nil)
        }
    }

    private func show(title: String, shortcut: String?, below view: NSView) {
        guard let win = view.window, win.isVisible else { return }
        let p = panel ?? makePanel()
        let text = NSMutableAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor,
        ])
        if let shortcut, !shortcut.isEmpty {
            text.append(NSAttributedString(string: "   \(shortcut)", attributes: [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor,
            ]))
        }
        label.attributedStringValue = text
        let size = label.fittingSize
        let frame = CGSize(width: ceil(size.width) + 28, height: 26)
        let anchor = win.convertToScreen(view.convert(view.bounds, to: nil))
        var origin = CGPoint(x: anchor.midX - frame.width / 2, y: anchor.minY - frame.height - 6)
        if let vf = win.screen?.visibleFrame {
            origin.x = min(max(origin.x, vf.minX + 4), vf.maxX - frame.width - 4)
        }
        p.setFrame(CGRect(origin: origin, size: frame), display: true)
        label.frame = CGRect(x: 14, y: (frame.height - ceil(size.height)) / 2, width: ceil(size.width), height: ceil(size.height))
        if p.parent !== win { p.parent?.removeChildWindow(p); win.addChildWindow(p, ordered: .above) }
        p.orderFront(nil)
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.isReleasedWhenClosed = false
        let bg = PillView()
        bg.addSubview(label)
        p.contentView = bg
        panel = p
        return p
    }

    private final class PillView: NSView {
        override func draw(_ dirtyRect: NSRect) {
            let r = bounds.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
            NSColor.windowBackgroundColor.setFill()
            path.fill()
            NSColor.separatorColor.setStroke()
            path.stroke()
        }
    }
}

/// Attaches a hover tooltip to any view (owner of its tracking area).
final class HoverTipTracker: NSResponder {
    private weak var view: NSView?
    let title: String
    let shortcut: String?

    init(view: NSView, title: String, shortcut: String? = nil) {
        self.view = view
        self.title = title
        self.shortcut = shortcut
        super.init()
        view.toolTip = nil // the custom pill replaces the standard tooltip (which would show after it)
        view.setAccessibilityHelp(shortcut.map { "\(title) (\($0))" } ?? title)
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                            owner: self, userInfo: nil))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func mouseEntered(with event: NSEvent) {
        guard let view else { return }
        HoverTip.shared.schedule(title: title, shortcut: shortcut, below: view)
    }

    override func mouseExited(with event: NSEvent) { HoverTip.shared.hide() }
}

// MARK: - Drag the image out

/// Title-bar button: drag it into another app (Finder, Mail, Slack…) to drop the screenshot as a PNG file.
final class DragOutButton: ToolButton, NSDraggingSource {
    /// Writes (or returns) the PNG file to drag.
    var fileProvider: (() -> URL?)?
    var thumbnail: (() -> NSImage?)?
    private var downLocation: CGPoint?

    override func mouseDown(with event: NSEvent) {
        HoverTip.shared.hide()
        downLocation = event.locationInWindow
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = downLocation, hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 3,
              let url = fileProvider?() else { return }
        downLocation = nil
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        let img = thumbnail?() ?? NSWorkspace.shared.icon(forFile: url.path)
        let side: CGFloat = 96
        let k = min(side / max(1, img.size.width), side / max(1, img.size.height))
        let size = CGSize(width: img.size.width * k, height: img.size.height * k)
        let p = convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height),
                              contents: img)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) { downLocation = nil }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}
