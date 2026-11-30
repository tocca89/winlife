import AppKit
import ScreenCaptureKit

/// A pinned window, Topit-style: no public API can raise another app's window level, so we float a live
/// copy of it instead. A borderless `.floating` panel sits exactly over the real window and shows it through
/// an `SCStream` (desktop-independent window filter, so it keeps updating while covered).
///
/// Clicking the copy raises the real window and hides the copy while that window has focus (so the user can
/// work in it); as soon as another window takes focus the copy floats again. `sync()` (≈4 Hz, driven by the
/// module) keeps the copy's frame on the real window's.
final class WindowMirror {
    let windowID: CGWindowID
    let pid: pid_t
    let label: String
    var onClose: ((WindowMirror) -> Void)?

    private let axWindow: AXWindow?
    private var axFrame: CGRect
    private var scale: CGFloat
    private let panel: MirrorPanel
    private let view: MirrorView
    private var stream: SCStream?
    private var sink: MirrorSink?
    private let sampleQueue = DispatchQueue(label: "app.winlife.alwaysOnTop.frames", qos: .userInteractive)
    /// Keeps the displayed frame's buffer out of ScreenCaptureKit's pool until the next one replaces it.
    private var currentFrame: MirrorFrame?
    private var interacting = false
    private var active = false

    init(window: SCWindow, axWindow: AXWindow?) {
        windowID = window.windowID
        pid = window.owningApplication?.processID ?? 0
        let appName = window.owningApplication?.applicationName ?? ""
        let title = window.title ?? ""
        label = title.isEmpty || title == appName ? appName : "\(appName) — \(title)"
        self.axWindow = axWindow
        axFrame = axWindow?.frame ?? window.frame
        scale = Self.scale(for: axFrame)

        view = MirrorView(frame: CGRect(origin: .zero, size: axFrame.size))
        panel = MirrorPanel(contentRect: Displays.cocoaRect(fromAX: axFrame),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = view
        view.closeButton.toolTip = L("Rimuovi dal primo piano")
        view.onClick = { [weak self] in self?.raiseRealWindow() }
        view.onCloseButton = { [weak self] in self.map { $0.onClose?($0) } }

        startStream(window)
    }

    /// Shows the mirror. Call once after init.
    func show() {
        active = true
        panel.orderFrontRegardless()
    }

    /// Stops capture and removes the panel. Idempotent.
    func stop() {
        guard active || stream != nil || panel.isVisible else { return }
        active = false
        if let stream, let sink {
            try? stream.removeStreamOutput(sink, type: .screen)
            stream.stopCapture { error in
                if let error { Log.write("stopCapture: \(error.localizedDescription)") }
            }
        }
        stream = nil
        sink = nil
        currentFrame = nil
        view.contentLayer.contents = nil
        panel.orderOut(nil)
        panel.close()
    }

    // MARK: Capture

    private func startStream(_ window: SCWindow) {
        let sink = MirrorSink(onFrame: { [weak self] frame in self?.display(frame) },
                              onStop: { [weak self] in self.map { $0.onClose?($0) } })
        let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: window),
                              configuration: configuration(), delegate: sink)
        do {
            try stream.addStreamOutput(sink, type: .screen, sampleHandlerQueue: sampleQueue)
        } catch {
            Log.write("addStreamOutput: \(error.localizedDescription)")
            return
        }
        self.sink = sink
        self.stream = stream
        stream.startCapture { [weak self] error in
            guard let error else { return }
            Log.write("startCapture: \(error.localizedDescription)")
            DispatchQueue.main.async { self.map { $0.onClose?($0) } }
        }
    }

    /// Pixel size from the real window's display (`backingScaleFactor`), ~30 fps, aspect-preserving.
    private func configuration() -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        c.width = max(1, Int((axFrame.width * scale).rounded()))
        c.height = max(1, Int((axFrame.height * scale).rounded()))
        c.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        c.pixelFormat = kCVPixelFormatType_32BGRA
        c.showsCursor = false
        c.queueDepth = 5
        c.scalesToFit = true
        c.preservesAspectRatio = true
        c.backgroundColor = CGColor.clear
        c.ignoreShadowsSingleWindow = true
        return c
    }

    /// Main actor (the sink hops here before calling), so touching the layer is safe.
    private func display(_ frame: MirrorFrame) {
        guard active else { return }
        currentFrame = frame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view.contentLayer.contents = frame.surface
        CATransaction.commit()
    }

    private static func scale(for axFrame: CGRect) -> CGFloat {
        Displays.screen(forAX: axFrame)?.backingScaleFactor ?? NSScreen.screens.first?.backingScaleFactor ?? 1
    }

    // MARK: Following the real window

    /// Called ≈4 times a second: closes the mirror when the window is gone, follows moves/resizes,
    /// hides it while the real window is minimized or focused after a click.
    func sync() {
        guard active else { return }
        let newFrame: CGRect
        if let axWindow {
            guard axWindow.isAlive else { onClose?(self); return }
            if axWindow.isMinimized { panel.orderOut(nil); return }
            guard let f = axWindow.frame else { return }
            newFrame = f
        } else {
            guard let info = WindowList.info(for: windowID) else { onClose?(self); return }
            newFrame = info.frame
        }

        if interacting, !realWindowHasFocus() { interacting = false }
        if interacting { panel.orderOut(nil) } else if !panel.isVisible { panel.orderFrontRegardless() }

        guard !ScreenGeometry.approximatelyEqual(newFrame, axFrame, tolerance: 0.5) else { return }
        let resized = abs(newFrame.width - axFrame.width) > 0.5 || abs(newFrame.height - axFrame.height) > 0.5
        axFrame = newFrame
        panel.setFrame(Displays.cocoaRect(fromAX: newFrame), display: true)
        let newScale = Self.scale(for: newFrame)
        if resized || newScale != scale {
            scale = newScale
            stream?.updateConfiguration(configuration()) { error in
                if let error { Log.write("updateConfiguration: \(error.localizedDescription)") }
            }
        }
    }

    private func realWindowHasFocus() -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        guard let axWindow else { return true }
        return AXWindow.focused(ofPID: pid) == axWindow
    }

    private func raiseRealWindow() {
        if let axWindow { axWindow.raise() } else { NSRunningApplication(processIdentifier: pid)?.activate() }
        interacting = true
        panel.orderOut(nil)
    }
}

/// Borderless panels refuse key status by default; the mirror must never take it either (it would steal focus).
final class MirrorPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Shows the frames (IOSurface as layer contents) plus a × button that appears on hover.
final class MirrorView: NSView {
    let contentLayer = CALayer()
    let closeButton: NSButton
    var onClick: (() -> Void)?
    var onCloseButton: (() -> Void)?
    private var tracking: NSTrackingArea?

    override init(frame: NSRect) {
        let image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: L("Rimuovi dal primo piano")) ?? NSImage()
        closeButton = FirstMouseButton(image: image, target: nil, action: nil)
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        contentLayer.contentsGravity = .resizeAspect
        contentLayer.frame = bounds
        contentLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        layer?.addSublayer(contentLayer)

        closeButton.isBordered = false
        closeButton.imageScaling = .scaleProportionallyUpOrDown
        closeButton.contentTintColor = .white
        closeButton.wantsLayer = true
        closeButton.layer?.shadowOpacity = 0.6
        closeButton.layer?.shadowRadius = 2
        closeButton.target = self
        closeButton.action = #selector(closeTapped)
        closeButton.isHidden = true
        closeButton.frame = NSRect(x: 8, y: frame.height - 28, width: 20, height: 20)
        closeButton.autoresizingMask = [.maxXMargin, .minYMargin]
        addSubview(closeButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseEntered(with event: NSEvent) { closeButton.isHidden = false }
    override func mouseExited(with event: NSEvent) { closeButton.isHidden = true }

    // A click raises the real window and hides the mirror at once, so there is no double-click gesture:
    // unpinning is the × button (or the menu).
    override func mouseDown(with event: NSEvent) {} // keep the click: the action fires on mouse up
    override func mouseUp(with event: NSEvent) { onClick?() }

    @objc private func closeTapped() { onCloseButton?() }
}

/// The mirror's window is never key, so the × must work on the first click.
final class FirstMouseButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
