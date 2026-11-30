import AppKit
import SwiftUI

/// The switcher itself: window list, selection, the panel, and the actions. Driven by `SwitcherCommand`s that
/// the module receives from its event tap, always in order on the main queue.
final class SwitcherController {
    /// Called when the switcher closes on its own (click, modifier found released by the safety poll), so the
    /// module can reset its key state machine.
    var onClosedByItself: () -> Void = {}

    private let panel = WindowGridPanel()
    private let model = WindowGridModel()
    private(set) var isOpen = false
    private var openedAt: TimeInterval = 0
    private var hold: ModifierSet = .option
    private var showWork: DispatchWorkItem?
    private var poll: Timer?
    private var thumbTask: Task<Void, Never>?
    private var refreshWork: DispatchWorkItem?
    private var mouseAtShow: CGPoint = .zero
    private var scale: CGFloat = 2

    init() {
        model.selectOnHover = false
        model.onClick = { [weak self] i in
            guard let self else { return }
            self.model.selection = i
            self.confirm()
            self.onClosedByItself()
        }
        panel.contentView = FirstMouseHostingView(rootView: WindowGridView(model: model))
    }

    func perform(_ command: SwitcherCommand) {
        switch command {
        case .open(let reverse): open(reverse: reverse)
        case .step(let d): select(SwitcherSelection.step(model.selection ?? 0, by: d, count: model.items.count))
        case .arrow(let dir):
            select(SwitcherSelection.move(model.selection ?? 0, dir, columns: model.grid.columns, count: model.items.count))
        case .confirm: confirm()
        case .cancel: close()
        case .closeWindow: actOnSelection { w in
            if w.ax?.close() != true { NSSound.beep() }
            if let id = w.windowID { WindowThumbnails.shared.invalidate(id) }
        }
        case .minimizeWindow: actOnSelection { w in
            guard let ax = w.ax else { NSSound.beep(); return }
            ax.setMinimized(w.state != .minimized)
        }
        case .quitApp: actOnSelection { w in w.app.terminate() }
        case .hideApp: actOnSelection { w in
            if w.app.isHidden { w.app.unhide() } else { w.app.hide() }
        }
        }
    }

    /// Closes without switching. Idempotent.
    func close() {
        isOpen = false
        showWork?.cancel()
        showWork = nil
        refreshWork?.cancel()
        refreshWork = nil
        poll?.invalidate()
        poll = nil
        thumbTask?.cancel()
        thumbTask = nil
        panel.orderOut(nil)
        model.items = []
        model.images = [:]
    }

    // MARK: Private

    private func open(reverse: Bool) {
        guard !isOpen else { return }
        isOpen = true
        hold = AltTabPrefs.shortcut.hold
        openedAt = ProcessInfo.processInfo.systemUptime
        let items = list()
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let firstIsFocused = items.first.map { $0.state == .normal && $0.pid == front } ?? false
        model.items = items
        model.images = [:]
        model.selectOnHover = false
        layout()
        model.selection = items.isEmpty ? nil : SwitcherSelection.initial(count: items.count, firstIsFocused: firstIsFocused, reverse: reverse)
        let scale = self.scale
        thumbTask = Task { [model] in await model.loadThumbnails(scale: scale) }
        // A quick tap (release before the delay) switches without ever showing the panel.
        let work = DispatchWorkItem { [weak self] in self?.showPanel() }
        showWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + SwitcherTiming.quickTapDelay, execute: work)
        poll = Timer.mainRepeating(every: 0.05) { [weak self] in self?.tick() }
    }

    private func list() -> [SwitchableWindow] {
        let all = AltTabPrefs.showMinimized
        return WindowCatalog.switchable(includeMinimized: all, includeHidden: all)
    }

    private func layout() {
        let screen = Displays.screenUnderCursor ?? NSScreen.main ?? NSScreen.screens.first
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        scale = screen?.backingScaleFactor ?? 2
        let tile = WindowGridModel.tileSize(thumbWidth: AltTabPrefs.thumbnailSize.width)
        model.grid = ThumbnailGrid.layout(count: model.items.count, tile: tile,
                                          maxSize: CGSize(width: vf.width * 0.92, height: vf.height * 0.85), flow: .rows)
        let size = model.grid.panelSize
        panel.setFrame(NSRect(x: (vf.midX - size.width / 2).rounded(), y: (vf.midY - size.height / 2).rounded(),
                              width: size.width, height: size.height), display: false)
    }

    private func showPanel() {
        guard isOpen, !model.items.isEmpty,
              SwitcherTiming.shouldShowPanel(openedAt: openedAt, now: ProcessInfo.processInfo.systemUptime) else { return }
        mouseAtShow = NSEvent.mouseLocation
        panel.orderFrontRegardless()
    }

    /// 20 Hz while open: safety net for a missed modifier release, and turns on hover selection once the mouse
    /// actually moves (the panel appearing under a still cursor must not change the selection).
    private func tick() {
        guard isOpen else { return }
        if !ModifierSet(CGEventSource.flagsState(.combinedSessionState)).isSuperset(of: hold) {
            confirm()
            onClosedByItself()
            return
        }
        if !model.selectOnHover, panel.isVisible {
            let m = NSEvent.mouseLocation
            if hypot(m.x - mouseAtShow.x, m.y - mouseAtShow.y) > 3 { model.selectOnHover = true }
        }
    }

    private func select(_ i: Int) {
        guard !model.items.isEmpty else { return }
        model.selection = i
    }

    private func confirm() {
        guard isOpen else { return }
        let target = model.selection.flatMap { model.items.indices.contains($0) ? model.items[$0] : nil }
        close()
        if let target { WindowCatalog.focus(target) }
    }

    /// Runs an action on the selected window, then re-lists (apps need a moment to apply it).
    private func actOnSelection(_ action: (SwitchableWindow) -> Void) {
        guard isOpen, let i = model.selection, model.items.indices.contains(i) else { return }
        action(model.items[i])
        refreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refresh() }
        refreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func refresh() {
        guard isOpen else { return }
        let oldIndex = model.selection ?? 0
        let oldKey = model.selection.flatMap { model.items.indices.contains($0) ? model.items[$0].key : nil }
        let items = list()
        model.items = items
        layout()
        if items.isEmpty { model.selection = nil; panel.orderOut(nil); return }
        model.selection = items.firstIndex { $0.key == oldKey } ?? min(oldIndex, items.count - 1)
        let scale = self.scale
        thumbTask?.cancel()
        thumbTask = Task { [model] in await model.loadThumbnails(scale: scale) }
        if panel.isVisible { panel.orderFrontRegardless() }
    }
}
