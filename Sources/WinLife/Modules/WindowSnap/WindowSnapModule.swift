import AppKit
import Carbon
import SwiftUI

/// Module 1: Rectangle's window snapping. Drag a window to a screen edge/corner, or use ⌃⌥ shortcuts.
final class WindowSnapModule: WinLifeModule {
    let id = "windowSnap"
    var title: String { L("Aggancio finestre") }
    let symbol = "rectangle.split.2x2"
    var summary: String { L("Trascina una finestra su un bordo o un angolo dello schermo, o usa ⌃⌥ e le frecce, per affiancarla.") }
    let inspiredBy = "Rectangle"
    var permissions: [Permission] { [.accessibility] }

    private let snapper = DragSnapper()
    private let restore = RestoreStore()
    private var running = false

    func start() {
        guard !running else { return }
        running = true
        SnapPrefs.registerDefaults()
        registerShortcuts()
        snapper.onSnap = { [weak self] window, original, target in self?.apply(target, to: window, original: original) }
        snapper.start()
    }

    func stop() {
        guard running else { return }
        running = false
        snapper.stop()
        HotkeyManager.shared.unregisterAll(owner: id)
        SnapShortcutState.shared.conflicts = [:]
    }

    func menuItems() -> [NSMenuItem] {
        let actions: [SnapAction] = [.leftHalf, .rightHalf, .maximize, .center, .restore]
        return actions.map { a in
            let c = a.defaultCombo
            return MenuAction.item(a.title, key: a.menuKey, modifiers: c.flags) { [weak self] in self?.perform(a) }
        }
    }

    func settingsView() -> AnyView { AnyView(WindowSnapSettingsView()) }

    // MARK: Shortcuts

    private func registerShortcuts() {
        var conflicts: [SnapAction: String] = [:]
        for a in SnapAction.allCases {
            let err = HotkeyManager.shared.register(id: "windowSnap.\(a.rawValue)", owner: id, title: a.title,
                                                    combo: a.defaultCombo) { [weak self] in self?.perform(a) }
            switch err {
            case nil: break
            case .usedInWinLife(let other): conflicts[a] = L("Già usata da “%@”", other)
            case .usedElsewhere: conflicts[a] = L("Già usata da un'altra app")
            }
        }
        SnapShortcutState.shared.conflicts = conflicts
    }

    /// Keyboard snap: acts on the focused window, on the display it overlaps most.
    func perform(_ action: SnapAction) {
        guard let window = AXWindow.focused(), let axFrame = window.frame else { NSSound.beep(); return }
        if action == .restore {
            guard let original = restore.take(window) else { NSSound.beep(); return }
            window.setFrame(original)
            return
        }
        let cocoa = Displays.cocoaRect(fromAX: axFrame)
        guard let screen = Displays.screen(for: cocoa),
              let target = SnapGeometry.target(action, visibleFrame: screen.visibleFrame, windowFrame: cocoa,
                                               gap: SnapPrefs.gap) else { return }
        apply(target, to: window, original: axFrame)
    }

    /// Moves `window` to a Cocoa `target`, remembering `original` (AX) for "restore".
    private func apply(_ target: CGRect, to window: AXWindow, original: CGRect) {
        restore.remember(window, original: original)
        window.setFrame(Displays.axRect(fromCocoa: target))
        // Apps may refuse part of the change (minimum sizes): remember what they actually accepted.
        restore.didSnap(window, to: window.frame ?? Displays.axRect(fromCocoa: target))
    }
}

// MARK: - Shortcut table

extension SnapAction {
    var title: String {
        switch self {
        case .leftHalf: L("Metà sinistra")
        case .rightHalf: L("Metà destra")
        case .topHalf: L("Metà superiore")
        case .bottomHalf: L("Metà inferiore")
        case .topLeft: L("Quarto in alto a sinistra")
        case .topRight: L("Quarto in alto a destra")
        case .bottomLeft: L("Quarto in basso a sinistra")
        case .bottomRight: L("Quarto in basso a destra")
        case .maximize: L("Massimizza")
        case .center: L("Centra")
        case .restore: L("Ripristina")
        }
    }

    /// Rectangle's default shortcuts.
    var defaultCombo: KeyCombo {
        let m: NSEvent.ModifierFlags = [.control, .option]
        return switch self {
        case .leftHalf: KeyCombo(kVK_LeftArrow, m, "←")
        case .rightHalf: KeyCombo(kVK_RightArrow, m, "→")
        case .topHalf: KeyCombo(kVK_UpArrow, m, "↑")
        case .bottomHalf: KeyCombo(kVK_DownArrow, m, "↓")
        case .topLeft: KeyCombo(kVK_ANSI_U, m, "U")
        case .topRight: KeyCombo(kVK_ANSI_I, m, "I")
        case .bottomLeft: KeyCombo(kVK_ANSI_J, m, "J")
        case .bottomRight: KeyCombo(kVK_ANSI_K, m, "K")
        case .maximize: KeyCombo(kVK_Return, m, "↩")
        case .center: KeyCombo(kVK_ANSI_C, m, "C")
        case .restore: KeyCombo(kVK_Delete, m, "⌫")
        }
    }

    /// Key equivalent shown in the menu bar menu (display only: the real trigger is the global hot key).
    var menuKey: String {
        switch self {
        case .leftHalf: String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        case .rightHalf: String(UnicodeScalar(NSRightArrowFunctionKey)!)
        case .topHalf: String(UnicodeScalar(NSUpArrowFunctionKey)!)
        case .bottomHalf: String(UnicodeScalar(NSDownArrowFunctionKey)!)
        case .topLeft: "u"
        case .topRight: "i"
        case .bottomLeft: "j"
        case .bottomRight: "k"
        case .maximize: "\r"
        case .center: "c"
        case .restore: "\u{8}"
        }
    }
}

/// Shortcut registration problems, shown in Settings.
@Observable
final class SnapShortcutState {
    static let shared = SnapShortcutState()
    var conflicts: [SnapAction: String] = [:]
}

// MARK: - Preferences

nonisolated enum SnapPrefs {
    static let dragKey = "windowSnap.dragToSnap"
    static let previewKey = "windowSnap.showPreview"
    static let gapKey = "windowSnap.gap"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [dragKey: true, previewKey: true, gapKey: 0.0])
    }

    static var dragToSnap: Bool { UserDefaults.standard.object(forKey: dragKey) as? Bool ?? true }
    static var showPreview: Bool { UserDefaults.standard.object(forKey: previewKey) as? Bool ?? true }
    /// Gap between snapped windows, 0–20 pt.
    static var gap: CGFloat { CGFloat(min(20, max(0, UserDefaults.standard.double(forKey: gapKey)))) }
}

// MARK: - Restore memory

/// Pre-snap frame of each window (AX coordinates), for ⌃⌥⌫. Kept while the window stays where we put it,
/// so snapping left then right still restores the frame from before the first snap.
final class RestoreStore {
    private struct Entry { let window: AXWindow; var original: CGRect; var snapped: CGRect? }
    private var entries: [Entry] = []
    private let limit = 64

    func remember(_ window: AXWindow, original: CGRect) {
        if let i = entries.firstIndex(where: { $0.window == window }) {
            // Still in the frame we snapped it to: keep the older original.
            if let s = entries[i].snapped, ScreenGeometry.approximatelyEqual(s, original) { return }
            entries[i].original = original
            entries[i].snapped = nil
        } else {
            entries.append(Entry(window: window, original: original, snapped: nil))
            entries.removeAll { !$0.window.isAlive }
            if entries.count > limit { entries.removeFirst(entries.count - limit) }
        }
    }

    func didSnap(_ window: AXWindow, to frame: CGRect) {
        if let i = entries.firstIndex(where: { $0.window == window }) { entries[i].snapped = frame }
    }

    /// Returns and forgets the pre-snap frame.
    func take(_ window: AXWindow) -> CGRect? {
        guard let i = entries.firstIndex(where: { $0.window == window }) else { return nil }
        return entries.remove(at: i).original
    }
}

// MARK: - Settings page

struct WindowSnapSettingsView: View {
    @AppStorage(SnapPrefs.dragKey) private var dragToSnap = true
    @AppStorage(SnapPrefs.previewKey) private var showPreview = true
    @AppStorage(SnapPrefs.gapKey) private var gap = 0.0
    private let shortcuts = SnapShortcutState.shared

    var body: some View {
        Section(L("Trascinamento")) {
            Toggle(L("Aggancia trascinando una finestra sui bordi dello schermo"), isOn: $dragToSnap)
            Toggle(L("Mostra l'anteprima della posizione"), isOn: $showPreview).disabled(!dragToSnap)
            Text(L("Bordo sinistro o destro: metà schermo. Bordo superiore: massimizza. Angoli: un quarto."))
                .font(.caption).foregroundStyle(.secondary)
        }
        Section(L("Spazio tra le finestre")) {
            HStack {
                Slider(value: $gap, in: 0...20, step: 1)
                Text("\(Int(gap)) px").monospacedDigit().frame(width: 44, alignment: .trailing)
            }
        }
        Section(L("Scorciatoie")) {
            ForEach(SnapAction.allCases, id: \.self) { a in
                HStack {
                    Text(a.title)
                    Spacer()
                    if let problem = shortcuts.conflicts[a] {
                        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.caption)
                    }
                    Text(a.defaultCombo.display).monospaced().foregroundStyle(.secondary)
                }
            }
        }
    }
}
