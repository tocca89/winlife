import AppKit

/// Drag-to-snap, as in Rectangle's SnappingManager (MIT License, © 2019 Ryan Hanson):
/// on mouse down remember the AX window under the cursor and its frame; while dragging, as soon as that
/// window's position changes (and its size doesn't: that would be a resize) it's a window drag, and the cursor
/// is checked against the snap zones of the display it's on; on mouse up the window is moved to the zone's frame.
///
/// Global `NSEvent` monitors only: they observe events sent to other apps (handlers run on the main thread)
/// and need no event tap. They never fire for WinLife's own windows, which we don't want to snap anyway.
final class DragSnapper {
    /// Called on mouse up over a zone: (window, its AX frame before the drag, Cocoa target frame).
    var onSnap: ((AXWindow, CGRect, CGRect) -> Void)?

    private var monitors: [Any] = []
    private let overlay = SnapPreviewOverlay()
    private let zones = SnapZoneConfig()

    private var window: AXWindow?
    private var initialFrame: CGRect?
    private var isWindowDrag = false
    private var area: SnapArea?
    private var target: CGRect?
    private var lastProbe: TimeInterval = 0
    private var downLocation: CGPoint = .zero

    func start() {
        guard monitors.isEmpty else { return }
        let handlers: [(NSEvent.EventTypeMask, (NSEvent) -> Void)] = [
            (.leftMouseDown, { [weak self] _ in self?.mouseDown() }),
            (.leftMouseDragged, { [weak self] e in self?.mouseDragged(e) }),
            (.leftMouseUp, { [weak self] _ in self?.mouseUp() }),
        ]
        for (mask, handler) in handlers {
            if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handler) { monitors.append(m) }
        }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        reset()
        overlay.close()
    }

    // MARK: Events

    private func mouseDown() {
        reset()
        guard SnapPrefs.dragToSnap else { return }
        guard let w = AXWindow.at(axPoint: Displays.axMouseLocation), let f = w.frame, !w.isFullScreen else { return }
        window = w
        initialFrame = f
        downLocation = NSEvent.mouseLocation
    }

    private func mouseDragged(_ event: NSEvent) {
        guard let window, let initialFrame else { return }
        if !isWindowDrag {
            // One AX round trip per probe: ~60 Hz is plenty to notice the window starting to move.
            guard event.timestamp - lastProbe > 0.015 else { return }
            lastProbe = event.timestamp
            guard let now = window.frame else { reset(); return }
            if !ScreenGeometry.approximatelyEqual(CGRect(origin: .zero, size: now.size),
                                                  CGRect(origin: .zero, size: initialFrame.size), tolerance: 1) {
                reset() // resizing, not moving
                return
            }
            guard abs(now.minX - initialFrame.minX) > 0.5 || abs(now.minY - initialFrame.minY) > 0.5 else {
                // A title-bar drag moves the window at once. If the cursor travelled this far and the window
                // didn't follow, it's a selection or an in-app drag: stop asking the app for its frame.
                let m = NSEvent.mouseLocation
                if hypot(m.x - downLocation.x, m.y - downLocation.y) > 80 { reset() }
                return
            }
            isWindowDrag = true
        }
        updateZone()
    }

    private func mouseUp() {
        defer { reset() }
        guard isWindowDrag, let window, let initialFrame, let target else { return }
        onSnap?(window, initialFrame, target)
    }

    // MARK: Zones

    private func updateZone() {
        let cursor = NSEvent.mouseLocation
        guard let screen = Displays.screen(containing: cursor) else { setZone(nil, nil); return }
        let newArea = SnapGeometry.area(at: cursor, screenFrame: screen.frame, config: zones)
        let newTarget = newArea.flatMap { a in
            initialFrame.flatMap { f in
                SnapGeometry.target(a.action, visibleFrame: screen.visibleFrame,
                                    windowFrame: Displays.cocoaRect(fromAX: f), gap: SnapPrefs.gap)
            }
        }
        setZone(newArea, newTarget)
    }

    private func setZone(_ newArea: SnapArea?, _ newTarget: CGRect?) {
        guard newArea != area || newTarget != target else { return }
        area = newArea
        target = newTarget
        if let newTarget, SnapPrefs.showPreview { overlay.show(newTarget) } else { overlay.hide() }
    }

    private func reset() {
        window = nil
        initialFrame = nil
        isWindowDrag = false
        area = nil
        target = nil
        lastProbe = 0
        overlay.hide()
    }
}

/// Translucent rounded rectangle showing where the window will land. Never takes focus or clicks.
final class SnapPreviewOverlay {
    private var panel: NSPanel?

    func show(_ cocoaFrame: CGRect) {
        let p = panel ?? makePanel()
        panel = p
        if p.isVisible {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                p.animator().setFrame(cocoaFrame, display: true)
            }
        } else {
            p.setFrame(cocoaFrame, display: true)
            p.alphaValue = 1
            p.orderFrontRegardless()
        }
    }

    func hide() { panel?.orderOut(nil) }

    func close() {
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

        let blur = NSVisualEffectView()
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 10
        blur.layer?.masksToBounds = true
        blur.layer?.borderWidth = 2
        blur.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.7).cgColor
        blur.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.15).cgColor
        p.contentView = blur
        return p
    }
}
