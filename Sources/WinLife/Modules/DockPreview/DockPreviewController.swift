import AppKit
import SwiftUI

/// The preview panel: shown next to the hovered Dock item after a delay, with that app's windows.
final class DockPreviewController {
    private let panel = WindowGridPanel()
    private let model = WindowGridModel()
    private var pending: DispatchWorkItem?
    private var refreshWork: DispatchWorkItem?
    private var poll: Timer?
    private var clickMonitor: Any?
    private var thumbTask: Task<Void, Never>?
    private var app: NSRunningApplication?
    /// Cocoa coordinates.
    private var itemRect: CGRect = .zero
    private var misses = 0

    init() {
        model.showsButtons = true
        model.selectOnHover = true
        model.onClick = { [weak self] i in self?.activate(i) }
        model.onClose = { [weak self] i in self?.act(i) { w in
            if w.ax?.close() != true { NSSound.beep() }
            if let id = w.windowID { WindowThumbnails.shared.invalidate(id) }
        } }
        model.onMinimize = { [weak self] i in self?.act(i) { w in
            if w.ax?.setMinimized(w.state != .minimized) != true { NSSound.beep() }
        } }
        panel.contentView = FirstMouseHostingView(rootView: WindowGridView(model: model))
    }

    var isVisible: Bool { panel.isVisible }

    /// The Dock's hovered item changed.
    func hovered(_ item: DockItem?) {
        pending?.cancel()
        pending = nil
        guard let item else { return } // pointer left the Dock: the poll decides (it may be on its way to the panel)
        guard let app = item.runningApp, app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let axFrame = item.frame else { hide(); return } // folder, trash, separator, app not running
        let rect = Displays.cocoaRect(fromAX: axFrame)
        if panel.isVisible {
            // Moving along the Dock with the panel open: follow at once, like DockDoor.
            if app.processIdentifier == self.app?.processIdentifier { itemRect = rect } else { show(app, item: rect) }
            return
        }
        let work = DispatchWorkItem { [weak self] in self?.show(app, item: rect) }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + DockPreviewPrefs.delay, execute: work)
    }

    /// Closes the panel. Idempotent.
    func hide() {
        pending?.cancel()
        pending = nil
        refreshWork?.cancel()
        refreshWork = nil
        poll?.invalidate()
        poll = nil
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        thumbTask?.cancel()
        thumbTask = nil
        panel.orderOut(nil)
        app = nil
        model.items = []
        model.images = [:]
        model.selection = nil
    }

    // MARK: Private

    private func show(_ app: NSRunningApplication, item rect: CGRect) {
        let showAll = DockPreviewPrefs.showMinimized
        let windows = WindowCatalog.switchable(pid: app.processIdentifier, includeMinimized: showAll, includeHidden: showAll)
        guard !windows.isEmpty else { hide(); return }
        if app.processIdentifier != self.app?.processIdentifier { model.images = [:] }
        self.app = app
        itemRect = rect
        model.items = windows
        model.selection = nil

        let screen = Displays.screen(for: rect) ?? NSScreen.main ?? NSScreen.screens.first
        let frame = screen?.frame ?? rect.insetBy(dx: -800, dy: -600)
        let visible = screen?.visibleFrame ?? frame
        let edge = DockPlacement.edge(item: rect, screen: frame)
        let tile = WindowGridModel.tileSize(thumbWidth: DockPreviewPrefs.thumbnailSize.width)
        model.grid = ThumbnailGrid.layout(count: windows.count, tile: tile,
                                          maxSize: DockPlacement.maxPanelSize(edge: edge, screen: frame, visible: visible),
                                          flow: DockPlacement.flow(for: edge))
        panel.setFrame(DockPlacement.frame(panel: model.grid.panelSize, item: rect, edge: edge, screen: frame, visible: visible),
                       display: false)
        panel.orderFrontRegardless()

        let scale = screen?.backingScaleFactor ?? 2
        thumbTask?.cancel()
        thumbTask = Task { [model] in await model.loadThumbnails(scale: scale) }

        misses = 0
        if poll == nil { poll = Timer.mainRepeating(every: 0.1, tolerance: 0.02) { [weak self] in self?.tick() } }
        if clickMonitor == nil {
            clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                // Global monitors only see clicks in other apps' windows, never in our panel.
                self?.hide()
            }
        }
    }

    /// 10 Hz while visible: hide once the pointer has left both the Dock item and the panel (two samples in a
    /// row, so a quick trip across the gap doesn't close it).
    private func tick() {
        guard panel.isVisible else { return }
        if DockPlacement.keepsPreview(mouse: NSEvent.mouseLocation, panel: panel.frame, item: itemRect) {
            misses = 0
        } else {
            misses += 1
            if misses >= 2 { hide() }
        }
    }

    private func activate(_ i: Int) {
        guard model.items.indices.contains(i) else { return }
        let w = model.items[i]
        hide()
        WindowCatalog.focus(w)
    }

    private func act(_ i: Int, _ action: (SwitchableWindow) -> Void) {
        guard model.items.indices.contains(i) else { return }
        action(model.items[i])
        refreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let app = self.app, self.panel.isVisible else { return }
            self.show(app, item: self.itemRect)
        }
        refreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }
}
