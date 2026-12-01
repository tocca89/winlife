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
    private var statusItem: PopoverStatusItem?
    private let popoverModel = ClipboardPanelModel()
    func popoverPreview() -> AnyView? {
        popoverModel.reset()
        return AnyView(ClipboardListView(model: popoverModel).frame(width: 360, height: 440))
    }
    private var defaultsObserver: NSObjectProtocol?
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
        setUpStatusItem()
        defaultsObserver = NotificationCenter.default.addMainObserver(forName: UserDefaults.didChangeNotification) { [weak self] _ in
            self?.syncStatusItem()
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
        if let o = defaultsObserver { NotificationCenter.default.removeObserver(o) }
        defaultsObserver = nil
        statusItem?.remove()
        statusItem = nil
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
        refreshUI()
    }

    // MARK: Mutations (used by the panel)

    func togglePin(_ id: UUID) { history.togglePin(id); scheduleSave(); refreshUI() }
    func delete(_ id: UUID) { history.delete(id); scheduleSave(); refreshUI() }

    private func refreshUI() {
        panel?.reload()
        if statusItem?.isShown == true { popoverModel.reload() }
    }

    // MARK: Menu bar icon + popover

    private func setUpStatusItem() {
        if statusItem == nil {
            popoverModel.module = self
            popoverModel.previousApp = { [weak self] in self?.statusItem?.previousApp }
            popoverModel.closeUI = { [weak self] in self?.statusItem?.close() }
            let host = NSHostingController(rootView: ClipboardListView(model: popoverModel))
            let s = PopoverStatusItem(id: "clipboard", symbol: "doc.on.clipboard", label: L("Cronologia appunti"),
                                      size: NSSize(width: 360, height: 440), content: host)
            s.onWillShow = { [weak self] in self?.popoverModel.reset() }
            s.keyHandler = { [weak self] e in self?.popoverModel.handleKey(e) ?? false }
            statusItem = s
        }
        syncStatusItem()
    }

    private func syncStatusItem() {
        guard let s = statusItem else { return }
        let want = ClipboardPrefs.showStatusItem
        if want, !s.isInstalled { s.install() } else if !want, s.isInstalled { s.remove() }
    }

    /// Asks first (every entry point: popover, menu, Settings); pinned items always stay.
    func clearHistory() {
        let count = history.items.filter { !$0.pinned }.count
        guard count > 0 else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("Svuotare la cronologia degli appunti?")
        alert.informativeText = count == 1
            ? L("Verrà eliminato 1 elemento. Gli elementi fissati restano. Non si può annullare.")
            : L("Verranno eliminati %d elementi. Gli elementi fissati restano. Non si può annullare.", count)
        let clear = alert.addButton(withTitle: L("Svuota"))
        clear.hasDestructiveAction = true
        alert.addButton(withTitle: L("Annulla"))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        history.clearUnpinned()
        flushSave()
        refreshUI()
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
    private func putOnPasteboard(_ item: ClipItem) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(item.text, forType: .string)
        if let rtf = item.rtf { pb.setData(rtf, forType: .rtf) }
        lastChangeCount = pb.changeCount
        history.add(text: item.text, rtf: item.rtf, sourceApp: item.sourceApp, maxItems: ClipboardPrefs.maxItems)
        scheduleSave()
    }

    /// "Copia" from a row menu: just the pasteboard, no paste.
    func copyOnly(_ item: ClipItem) {
        putOnPasteboard(item)
        HUD.shared.success(L("Copiato negli appunti"), urls: [])
    }

    func paste(_ item: ClipItem, previousApp: NSRunningApplication?) {
        putOnPasteboard(item)
        panel?.close()
        panel = nil
        statusItem?.close()
        previousApp?.activate()
        guard Permission.accessibility.isGranted else {
            HUD.shared.success(L("Copiato negli appunti"), urls: [])
            return
        }
        guard let target = previousApp?.processIdentifier else {
            HUD.shared.success(L("Copiato negli appunti"), urls: [])
            return
        }
        Self.pasteWhenFrontmost(target, attemptsLeft: 10)
    }

    /// Sends ⌘V only once the app the user came from is really frontmost again (checked every 0.1 s, up to 1 s):
    /// otherwise the item (maybe a secret) could be pasted into whatever app took the focus meanwhile.
    private static func pasteWhenFrontmost(_ pid: pid_t, attemptsLeft: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
                synthesizePaste()
            } else if attemptsLeft > 0 {
                pasteWhenFrontmost(pid, attemptsLeft: attemptsLeft - 1)
            } else {
                HUD.shared.success(L("Copiato negli appunti"), urls: [])
            }
        }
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
    static let showIconKey = "clipboard.showStatusItem"
    static let excludedKey = "clipboard.excluded"
    static let defaultMaxItems = 200
    static let maxTextLength = 200_000
    static var defaultExcludedRaw: String { ClipFilter.defaultExcludedApps.joined(separator: "\n") }

    static var maxItems: Int {
        let v = UserDefaults.standard.integer(forKey: maxItemsKey)
        return v > 0 ? v : defaultMaxItems
    }

    static var showStatusItem: Bool { UserDefaults.standard.object(forKey: showIconKey) as? Bool ?? true }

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
    @AppStorage(ClipboardPrefs.showIconKey) private var showIcon = true
    @AppStorage(ClipboardPrefs.excludedKey) private var excludedRaw = ClipboardPrefs.defaultExcludedRaw

    var body: some View {
        Section {
            LabeledContent(L("Barra dei menu")) {
                Toggle(L("Mostra icona nella barra dei menu"), isOn: $showIcon)
            }
        } footer: {
            Text(L("Con l'icona spenta restano la scorciatoia e il menu di WinLife. Sui MacBook con notch le icone possono sparire quando la barra dei menu è piena."))
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: 360, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        }
        Section {
            LabeledContent(L("Elementi massimi")) {
                HStack(spacing: 8) {
                    TextField("", value: $maxItems, format: .number)
                        .textFieldStyle(.roundedBorder).labelsHidden().multilineTextAlignment(.trailing).frame(width: 70)
                    Stepper("", value: $maxItems, in: 20...2000, step: 50).labelsHidden()
                }
            }
            LabeledContent(L("Scorciatoia globale")) {
                Text(ClipboardModule.hotKey.display).font(.system(.body, design: .rounded).weight(.semibold))
            }
            LabeledContent(L("Cronologia")) {
                Button(L("Svuota cronologia"), role: .destructive, action: clear)
            }
        } footer: {
            Text(L("I elementi fissati non vengono mai eliminati dal limite."))
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: 360, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        }
        Section {
            LabeledContent(L("App escluse")) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(ClipboardPrefs.parse(excludedRaw), id: \.self) { bid in
                        HStack(spacing: 6) {
                            Text(bid).font(.system(.body, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                            Button { remove(bid) } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain)
                        }
                    }
                    HStack(spacing: 8) {
                        Button(L("Aggiungi app in primo piano")) {
                            if let b = frontmostBundleID() { add(b) }
                        }
                        Button(L("Scegli app…")) { chooseApp() }
                    }
                }
            }
        } footer: {
            Text(L("Ciò che copi da queste app non viene salvato. Gli elementi segnati come riservati (password manager) sono sempre ignorati."))
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: 360, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        }
        Section {
            PermissionRows(permissions: [.accessibility])
        } footer: {
            Text(L("Serve per incollare direttamente nell'app attiva. Senza, l'elemento viene solo copiato negli appunti."))
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: 360, alignment: .leading).fixedSize(horizontal: false, vertical: true)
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
