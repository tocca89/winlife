import AppKit
import Carbon
import SwiftUI

/// Clipboard history, modeled on Maccy: polls the pasteboard, keeps text items, shows a keyboard-driven panel.
final class ClipboardModule: WinLifeModule {
    let id = "clipboard"
    var title: String { L("Cronologia appunti") }
    let symbol = "doc.on.clipboard"
    var summary: String { L("Ricorda ciò che copi e lo ritrova con ⌃⇧V: cerca, incolla, fissa.") }
    let inspiredBy = "Maccy"
    // No permissions required: Accessibility only enables direct paste and is optional.

    static let hotKey = KeyCombo(kVK_ANSI_V, [.control, .shift], "V")

    private(set) var history = ClipHistory()
    private var timer: Timer?
    private var lastChangeCount = NSPasteboard.general.changeCount
    private var saveWork: DispatchWorkItem?
    private var panel: ClipboardPanelController?
    private var appObserver: NSObjectProtocol?
    /// Last app that was frontmost and is not WinLife (for "add frontmost app" in Settings).
    private(set) var lastExternalApp: NSRunningApplication?

    func start() {
        guard timer == nil else { return }
        history = ClipStorage.load()
        lastChangeCount = NSPasteboard.general.changeCount
        timer = Timer.mainRepeating(every: 0.5, tolerance: 0.1) { [weak self] in self?.poll() }
        appObserver = NSWorkspace.shared.notificationCenter.addMainObserver(forName: NSWorkspace.didActivateApplicationNotification) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
            self?.lastExternalApp = app
        }
        let err = HotkeyManager.shared.register(id: "clipboard.show", owner: id, title: L("Mostra cronologia appunti"),
                                                combo: Self.hotKey) { [weak self] in self?.togglePanel() }
        if err != nil { HUD.shared.failure(L("Scorciatoia %@ già in uso", Self.hotKey.display)) }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let o = appObserver { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        appObserver = nil
        HotkeyManager.shared.unregisterAll(owner: id)
        panel?.close()
        panel = nil
        flushSave()
    }

    func menuItems() -> [NSMenuItem] {
        [
            MenuAction.item(L("Mostra cronologia"), key: "v", modifiers: [.control, .shift]) { [weak self] in self?.togglePanel() },
            MenuAction.item(L("Svuota cronologia")) { [weak self] in self?.clearHistory() },
        ]
    }

    func settingsView() -> AnyView {
        AnyView(ClipboardSettingsView(
            clear: { [weak self] in self?.clearHistory() },
            frontmostBundleID: { [weak self] in self?.lastExternalApp?.bundleIdentifier }))
    }

    // MARK: Polling

    private func poll() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastChangeCount else { return }
        lastChangeCount = pb.changeCount
        let types = (pb.types ?? []).map(\.rawValue)
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if ClipFilter.shouldSkip(types: types, frontmostBundleID: front, excludedApps: ClipboardPrefs.excluded) { return }
        guard let text = pb.string(forType: .string),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.count <= ClipboardPrefs.maxTextLength else { return }
        var rtf = pb.data(forType: .rtf)
        if let r = rtf, r.count > 1_000_000 { rtf = nil }
        history.add(text: text, rtf: rtf, sourceApp: front, maxItems: ClipboardPrefs.maxItems)
        scheduleSave()
    }

    // MARK: Mutations (used by the panel)

    func togglePin(_ id: UUID) { history.togglePin(id); scheduleSave() }
    func delete(_ id: UUID) { history.delete(id); scheduleSave() }

    func clearHistory() {
        history.clearUnpinned()
        flushSave()
        panel?.reload()
    }

    // MARK: Persistence (debounced)

    private func scheduleSave() {
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.flushSave() }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: w)
    }

    private func flushSave() {
        saveWork?.cancel()
        saveWork = nil
        let snapshot = history
        ClipStorage.save(snapshot)
    }

    // MARK: Panel & paste

    func togglePanel() {
        if let p = panel, p.isVisible { p.close(); return }
        let previous = NSWorkspace.shared.frontmostApplication
        let c = ClipboardPanelController(module: self, previousApp: previous)
        panel = c
        c.show()
    }

    /// Puts the item on the pasteboard, closes the panel, re-activates the previous app and pastes with ⌘V
    /// when Accessibility is granted; otherwise the item is just copied.
    func paste(_ item: ClipItem, previousApp: NSRunningApplication?) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(item.text, forType: .string)
        if let rtf = item.rtf { pb.setData(rtf, forType: .rtf) }
        lastChangeCount = pb.changeCount
        history.add(text: item.text, rtf: item.rtf, sourceApp: item.sourceApp, maxItems: ClipboardPrefs.maxItems)
        scheduleSave()
        panel?.close()
        panel = nil
        previousApp?.activate()
        guard Permission.accessibility.isGranted else {
            HUD.shared.success(L("Copiato negli appunti"), urls: [])
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { Self.synthesizePaste() }
    }

    private static func synthesizePaste() {
        let src = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}

// MARK: - Preferences

enum ClipboardPrefs {
    static let maxItemsKey = "clipboard.maxItems"
    static let excludedKey = "clipboard.excluded"
    static let defaultMaxItems = 200
    static let maxTextLength = 200_000
    static var defaultExcludedRaw: String { ClipFilter.defaultExcludedApps.joined(separator: "\n") }

    static var maxItems: Int {
        let v = UserDefaults.standard.integer(forKey: maxItemsKey)
        return v > 0 ? v : defaultMaxItems
    }

    static var excluded: [String] {
        let raw = UserDefaults.standard.string(forKey: excludedKey) ?? defaultExcludedRaw
        return parse(raw)
    }

    static func parse(_ raw: String) -> [String] {
        raw.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

// MARK: - Settings page

struct ClipboardSettingsView: View {
    var clear: () -> Void
    var frontmostBundleID: () -> String?

    @AppStorage(ClipboardPrefs.maxItemsKey) private var maxItems = ClipboardPrefs.defaultMaxItems
    @AppStorage(ClipboardPrefs.excludedKey) private var excludedRaw = ClipboardPrefs.defaultExcludedRaw

    var body: some View {
        Section(L("Cronologia")) {
            Stepper(value: $maxItems, in: 20...2000, step: 50) {
                Text(L("Elementi massimi: %d", maxItems))
            }
            Text(L("I elementi fissati non vengono mai eliminati dal limite."))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Text(L("Scorciatoia globale"))
                Spacer()
                Text(ClipboardModule.hotKey.display).font(.system(.body, design: .rounded).weight(.semibold))
            }
            Button(L("Svuota cronologia"), role: .destructive, action: clear)
        }
        Section(L("App escluse")) {
            let ids = ClipboardPrefs.parse(excludedRaw)
            ForEach(ids, id: \.self) { bid in
                HStack {
                    Text(bid).font(.system(.body, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button { remove(bid) } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain)
                }
            }
            HStack {
                Button(L("Aggiungi app in primo piano")) {
                    if let b = frontmostBundleID() { add(b) }
                }
                Button(L("Scegli app…")) { chooseApp() }
            }
            Text(L("Ciò che copi da queste app non viene salvato. Gli elementi segnati come riservati (password manager) sono sempre ignorati."))
                .font(.caption).foregroundStyle(.secondary)
        }
        Section(L("Incolla diretto")) {
            PermissionRows(permissions: [.accessibility])
            Text(L("Serve per incollare direttamente nell'app attiva. Senza, l'elemento viene solo copiato negli appunti."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func add(_ bid: String) {
        var ids = ClipboardPrefs.parse(excludedRaw)
        if !ids.contains(bid) { ids.append(bid) }
        excludedRaw = ids.joined(separator: "\n")
    }

    private func remove(_ bid: String) {
        excludedRaw = ClipboardPrefs.parse(excludedRaw).filter { $0 != bid }.joined(separator: "\n")
    }

    private func chooseApp() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.application]
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        if p.runModal() == .OK, let u = p.url, let b = Bundle(url: u)?.bundleIdentifier { add(b) }
    }
}
