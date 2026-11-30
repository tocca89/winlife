import AppKit
import Carbon
import ScreenCaptureKit
import SwiftUI

/// Module: Topit's "pin a window on top", through floating live mirrors (see `WindowMirror`).
final class AlwaysOnTopModule: WinLifeModule {
    let id = "alwaysOnTop"
    var title: String { L("Sempre in primo piano") }
    let symbol = "pin"
    var summary: String { L("Tieni una finestra di qualsiasi app sopra tutte le altre, con ⌥⌘T o dal menu.") }
    let inspiredBy = "Topit"
    var permissions: [Permission] { [.screenRecording, .accessibility] }

    static let hotKey = KeyCombo(kVK_ANSI_T, [.option, .command], "T")

    private var mirrors: [WindowMirror] = []
    private var syncTimer: Timer?
    private var pickerWindow: NSWindow?
    private let picker = WindowPickerModel()
    private var running = false

    func start() {
        guard !running else { return }
        running = true
        let err = HotkeyManager.shared.register(id: "alwaysOnTop.toggle", owner: id, title: L("Fissa la finestra in primo piano"),
                                                combo: Self.hotKey) { [weak self] in self?.toggleFocusedWindow() }
        PinState.shared.hotKeyProblem = switch err {
        case nil: nil
        case .usedInWinLife(let other): L("Già usata da “%@”", other)
        case .usedElsewhere: L("Già usata da un'altra app")
        }
        syncTimer = .mainRepeating(every: 0.25, tolerance: 0.05) { [weak self] in
            self?.mirrors.forEach { $0.sync() }
        }
    }

    func stop() {
        guard running else { return }
        running = false
        HotkeyManager.shared.unregisterAll(owner: id)
        syncTimer?.invalidate()
        syncTimer = nil
        removeAll()
        pickerWindow?.close()
        pickerWindow = nil
        PinState.shared.hotKeyProblem = nil
    }

    func menuItems() -> [NSMenuItem] {
        var items = [MenuAction.item(L("Fissa finestra in primo piano…")) { [weak self] in self?.showPicker() }]
        guard !mirrors.isEmpty else { return items }
        for m in mirrors {
            let item = NSMenuItem(title: m.label, action: nil, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: nil)
            let sub = NSMenu()
            sub.addItem(MenuAction.item(L("Rimuovi")) { [weak self, weak m] in if let m { self?.remove(m) } })
            item.submenu = sub
            items.append(item)
        }
        items.append(MenuAction.item(L("Rimuovi tutte")) { [weak self] in self?.removeAll() })
        return items
    }

    func settingsView() -> AnyView {
        AnyView(AlwaysOnTopSettingsView(
            pick: { [weak self] in self?.showPicker() },
            remove: { [weak self] windowID in
                if let m = self?.mirrors.first(where: { $0.windowID == windowID }) { self?.remove(m) }
            },
            removeAll: { [weak self] in self?.removeAll() }))
    }

    // MARK: Pinning

    /// ⌥⌘T: pins the focused window of the frontmost app, or unpins it if it's already pinned.
    func toggleFocusedWindow() {
        guard let ax = AXWindow.focused(excludingOwnApp: true), let pid = ax.pid, let frame = ax.frame else {
            NSSound.beep()
            return
        }
        ShareableWindows.load { [weak self] content in
            guard let self, self.running else { return }
            guard let content, let window = ShareableWindows.match(pid: pid, axFrame: frame, in: content) else {
                NSSound.beep()
                return
            }
            if let existing = self.mirrors.first(where: { $0.windowID == window.windowID }) {
                self.remove(existing)
            } else {
                self.pin(window, axWindow: ax)
            }
        }
    }

    private func pin(_ window: SCWindow, axWindow: AXWindow?) {
        guard running, window.owningApplication?.processID != ProcessInfo.processInfo.processIdentifier,
              !mirrors.contains(where: { $0.windowID == window.windowID }) else { return }
        let ax = axWindow ?? window.owningApplication.flatMap { AXWindow.matching(pid: $0.processID, axFrame: window.frame) }
        let m = WindowMirror(window: window, axWindow: ax)
        m.onClose = { [weak self] m in self?.remove(m) }
        mirrors.append(m)
        m.show()
        publish()
        Log.write("finestra fissata: \(m.label)")
    }

    private func remove(_ m: WindowMirror) {
        m.stop()
        mirrors.removeAll { $0 === m }
        publish()
    }

    private func removeAll() {
        mirrors.forEach { $0.stop() }
        mirrors.removeAll()
        publish()
    }

    private func publish() {
        PinState.shared.pins = mirrors.map { PinState.Pin(id: $0.windowID, label: $0.label) }
    }

    // MARK: Picker

    func showPicker() {
        picker.onPick = { [weak self] window in
            self?.pickerWindow?.close()
            self?.pin(window, axWindow: nil)
        }
        picker.reload()
        pickerWindow = WindowPresenter.present(pickerWindow, title: L("Fissa finestra in primo piano"),
                                               view: WindowPickerView(model: picker),
                                               style: [.titled, .closable, .resizable])
    }
}

/// What Settings shows about the module.
@Observable
final class PinState {
    static let shared = PinState()
    struct Pin: Identifiable, Equatable { let id: CGWindowID; let label: String }
    var pins: [Pin] = []
    var hotKeyProblem: String?
}

// MARK: - Window picker

@Observable
final class WindowPickerModel {
    struct Item: Identifiable {
        let id: CGWindowID
        let appName: String
        let title: String
        let icon: NSImage?
    }

    private(set) var items: [Item] = []
    private(set) var loading = false
    private(set) var failed = false
    @ObservationIgnored var onPick: ((SCWindow) -> Void)?
    @ObservationIgnored private var windows: [CGWindowID: SCWindow] = [:]

    func reload() {
        loading = true
        ShareableWindows.load { [weak self] content in
            guard let self else { return }
            self.loading = false
            self.failed = content == nil
            let list = content.map(ShareableWindows.pickable) ?? []
            self.windows = Dictionary(list.map { ($0.windowID, $0) }, uniquingKeysWith: { a, _ in a })
            self.items = list.map { w in
                let app = w.owningApplication
                return Item(id: w.windowID, appName: app?.applicationName ?? "", title: w.title ?? "",
                            icon: app.flatMap { NSRunningApplication(processIdentifier: $0.processID)?.icon })
            }
        }
    }

    func pick(_ id: CGWindowID) {
        if let w = windows[id] { onPick?(w) }
    }
}

struct WindowPickerView: View {
    var model: WindowPickerModel

    var body: some View {
        VStack(spacing: 0) {
            if model.loading && model.items.isEmpty {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "macwindow").font(.system(size: 28)).foregroundStyle(.secondary)
                    Text(model.failed ? L("Serve il permesso Registrazione schermo per vedere le finestre.")
                                      : L("Nessuna finestra disponibile."))
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(model.items) { item in
                    HStack(spacing: 10) {
                        if let icon = item.icon {
                            Image(nsImage: icon).resizable().frame(width: 24, height: 24)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.title.isEmpty ? item.appName : item.title).lineLimit(1)
                            if !item.title.isEmpty {
                                Text(item.appName).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button(L("Fissa")) { model.pick(item.id) }
                    }
                    .padding(.vertical, 2)
                }
            }
            Divider()
            HStack {
                Text(L("Scegli la finestra da tenere sopra le altre.")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(L("Aggiorna")) { model.reload() }.controlSize(.small)
            }
            .padding(8)
        }
        .frame(minWidth: 420, minHeight: 360)
    }
}

// MARK: - Settings page

struct AlwaysOnTopSettingsView: View {
    var pick: () -> Void
    var remove: (CGWindowID) -> Void
    var removeAll: () -> Void
    private let state = PinState.shared

    var body: some View {
        Section(L("Finestre fissate")) {
            if state.pins.isEmpty {
                Text(L("Nessuna finestra fissata.")).foregroundStyle(.secondary)
            } else {
                ForEach(state.pins) { pin in
                    HStack {
                        Image(systemName: "pin.fill").foregroundStyle(.secondary)
                        Text(pin.label).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button(L("Rimuovi")) { remove(pin.id) }.controlSize(.small)
                    }
                }
            }
            HStack {
                Button(L("Fissa finestra in primo piano…"), action: pick)
                Spacer()
                if !state.pins.isEmpty { Button(L("Rimuovi tutte"), action: removeAll) }
            }
        }
        Section(L("Scorciatoia")) {
            HStack {
                Text(L("Fissa o rimuovi la finestra attiva"))
                Spacer()
                if let problem = state.hotKeyProblem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.caption)
                }
                Text(AlwaysOnTopModule.hotKey.display).monospaced().foregroundStyle(.secondary)
            }
            Text(L("La finestra fissata è una copia dal vivo che resta sopra le altre: fai clic per usare quella vera, × per rimuoverla."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
