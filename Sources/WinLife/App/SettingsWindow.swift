import AppKit
import ServiceManagement
import SwiftUI

/// Settings window in the classic macOS preferences style (like Shottr): a toolbar of icon tabs at the top
/// (General + one tab per module, Liquid Glass on macOS 26+) and the selected page below.
final class SettingsWindow: NSObject, NSToolbarDelegate {
    static let shared = SettingsWindow()

    @Observable final class Model {
        var selection: String = SettingsWindow.generalID
    }

    static let generalID = "general"
    private let model = Model()
    private var window: NSWindow?
    private var toolbar: NSToolbar?

    /// Short tab labels (the toolbar has room for ~8 characters per tab).
    private static let shortTitles: [String: String] = [
        "fileConverter": "Converti", "systemMonitor": "Monitor", "clipboard": "Appunti", "colorPicker": "Colori",
        "trueClose": "Chiudi", "finderCut": "Taglia", "altTab": "Alt-Tab", "dockPreview": "Dock", "screenshot": "Catture", "caffeinate": "Sveglio", "battery": "Batteria",
    ]

    private var tabIDs: [String] { [Self.generalID] + ModuleRegistry.shared.all.map(\.id) }

    /// Content width of the window (Shottr-like compact preferences window).
    static let contentWidth: CGFloat = 760

    func show(module id: String? = nil) {
        if let id, tabIDs.contains(id) { model.selection = id }
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsRoot(model: model)))
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.isReleasedWhenClosed = false
            let tb = NSToolbar(identifier: "WinLifeSettings")
            tb.delegate = self
            tb.displayMode = .iconAndLabel
            tb.allowsUserCustomization = false
            w.toolbar = tb
            w.toolbarStyle = .preference
            toolbar = tb
            window = w
            fitHeight(animated: false)
            w.center()
        }
        toolbar?.selectedItemIdentifier = NSToolbarItem.Identifier(model.selection)
        updateTitle()
        fitHeight(animated: true)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        clearFocus()
    }

    /// Don't start with a text field focused (blue ring, selected text), like Shottr.
    private func clearFocus() {
        DispatchQueue.main.async { [weak self] in self?.window?.makeFirstResponder(nil) }
    }

    /// Like macOS preferences windows: the window takes the height of the selected page (keeping its top edge),
    /// up to 85 % of the screen; longer pages scroll.
    private func fitHeight(animated: Bool) {
        guard let w = window else { return }
        let probe = NSHostingView(rootView: SettingsPage(selection: model.selection).frame(width: Self.contentWidth))
        let natural = probe.fittingSize.height
        let maxH = (w.screen ?? NSScreen.main)?.visibleFrame.height ?? 900
        let chrome = w.frame.height - w.contentLayoutRect.height
        let h = min(natural, maxH * 0.85 - chrome)
        var f = w.frame
        let newH = h + chrome
        f.origin.y += f.height - newH
        f.size = NSSize(width: Self.contentWidth, height: newH)
        w.setFrame(f, display: true, animate: animated && w.isVisible)
    }

    private func updateTitle() {
        let id = model.selection
        window?.title = id == Self.generalID ? L("Generale") : (ModuleRegistry.shared.module(id)?.title ?? L("Impostazioni di WinLife"))
    }

    @objc private func selectTab(_ sender: NSToolbarItem) {
        model.selection = sender.itemIdentifier.rawValue
        updateTitle()
        fitHeight(animated: true)
        clearFocus()
    }

    // MARK: NSToolbarDelegate

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { tabIDs.map { .init($0) } }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { tabIDs.map { .init($0) } }
    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { tabIDs.map { .init($0) } }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        if id.rawValue == Self.generalID {
            item.label = L("Generale")
            item.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        } else if let m = ModuleRegistry.shared.module(id.rawValue) {
            item.label = L(Self.shortTitles[m.id] ?? m.title)
            item.toolTip = m.title
            item.image = NSImage(systemSymbolName: m.symbol, accessibilityDescription: m.title)
        }
        item.target = self
        item.action = #selector(selectTab(_:))
        return item
    }
}

private struct SettingsRoot: View {
    var model: SettingsWindow.Model

    var body: some View {
        ScrollView {
            SettingsPage(selection: model.selection)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: SettingsWindow.contentWidth)
    }
}

/// One tab's content, laid out like Shottr: labels right-aligned in the left column, controls on the right,
/// groups separated by thin lines, no boxes.
struct SettingsPage: View {
    let selection: String
    private let registry = ModuleRegistry.shared

    var body: some View {
        Group {
            if let m = registry.module(selection) {
                ModulePage(module: m)
            } else {
                GeneralPage()
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 20)
    }
}

// MARK: - Module page

enum ModuleState {
    case off, on, waiting
    @MainActor init(_ m: any WinLifeModule) {
        let r = ModuleRegistry.shared
        if r.running.contains(m.id) { self = .on }
        else if r.waitingForPermission.contains(m.id) { self = .waiting }
        else { self = .off }
    }
}

/// "Attivo" / "In attesa di permesso" / "Spento" capsule next to the module name.
private struct StatusBadge: View {
    let state: ModuleState
    var body: some View {
        let (text, color): (String, Color) = switch state {
        case .on: (L("Attivo"), .green)
        case .waiting: (L("In attesa di permesso"), .orange)
        case .off: (L("Spento"), .secondary)
        }
        Text(text).font(.caption.weight(.medium)).foregroundStyle(color)
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.14)))
    }
}

private struct ModulePage: View {
    let module: any WinLifeModule
    private let registry = ModuleRegistry.shared

    var body: some View {
        let enabled = Binding(get: { registry.isEnabled(module) || registry.running.contains(module.id) },
                              set: { registry.setEnabled(module, $0) })
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: module.symbol)
                    .font(.system(size: 20, weight: .medium))
                    .frame(width: 38, height: 38)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.accentColor.opacity(0.14)))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(module.title).font(.headline)
                        StatusBadge(state: ModuleState(module))
                    }
                    Text(module.summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Toggle("", isOn: enabled).toggleStyle(.switch).labelsHidden()
            }
            Divider()
            Form {
                if !module.permissions.isEmpty {
                    Section { PermissionRows(permissions: module.permissions) }
                }
                module.settingsView()
                Section {
                    LabeledContent(L("Ispirato a")) { Text(module.inspiredBy).foregroundStyle(.secondary) }
                }
            }
            .formStyle(.columns)
        }
        .id(module.id)
    }
}

/// Live permission status (macOS sends no notification when it changes, so refresh periodically).
struct PermissionRows: View {
    let permissions: [Permission]
    private let ticker = PermissionTicker.shared

    var body: some View {
        ForEach(permissions) { p in
            LabeledContent(p.title) {
                if p.isGranted {
                    Label(L("Concesso"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Button(L("Concedi…")) { p.request() }
                }
            }
            .id("\(p.id)-\(ticker.tick)")
        }
        .onAppear { ticker.start() }
    }
}

/// Bumps `tick` every 1.5 s so permission rows re-read the system state.
/// (Not `@State`: SwiftUI's macros need Xcode's plugin, and WinLife builds with the Command Line Tools.)
@Observable final class PermissionTicker {
    static let shared = PermissionTicker()
    private(set) var tick = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.5))
                guard let self else { return }
                if NSApp.windows.contains(where: { $0.isVisible && $0.toolbar?.identifier == "WinLifeSettings" }) { self.tick += 1 }
            }
        }
    }
}

// MARK: - General page

@Observable final class SystemModel {
    static let shared = SystemModel()
    var launchAtLogin = SMAppService.mainApp.status == .enabled
    var loginError: String?
}

private struct GeneralPage: View {
    @AppStorage("language") private var language = ""
    @AppStorage("autoUpdate") private var autoUpdate = false
    private var sys = SystemModel.shared
    private let registry = ModuleRegistry.shared

    var body: some View {
        Form {
            Section {
                Picker(L("Lingua"), selection: Binding(get: { language }, set: { Lang.apply($0); language = $0 })) {
                    Text(L("Automatica (sistema)")).tag("")
                    ForEach(Lang.all, id: \.code) { l in Text(l.name).tag(l.code) }
                }
                .fixedSize()
            } footer: {
                Text(L("Alcuni testi di sistema cambiano al prossimo avvio.")).font(.caption).foregroundStyle(.secondary)
            }
            Section {
                LabeledContent(L("Avvio automatico")) {
                    Toggle(L("Apri all'avvio del Mac"), isOn: Binding(get: { sys.launchAtLogin }, set: { v in
                        do {
                            if v { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            sys.launchAtLogin = v
                            sys.loginError = nil
                        } catch {
                            sys.loginError = error.localizedDescription
                        }
                    }))
                }
                if let e = sys.loginError { Text(e).font(.caption).foregroundStyle(.red) }
                LabeledContent(L("Aggiornamenti")) {
                    HStack(spacing: 10) {
                        Toggle(L("Controlla automaticamente"), isOn: $autoUpdate)
                        Button(L("Controlla ora")) { Updater.check(userInitiated: true) }
                    }
                }
            }
            Section {
                PermissionRows(permissions: Permission.allCases)
            } footer: {
                Text(L("Ogni modulo chiede solo i permessi che gli servono, quando lo attivi."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                let bindings = HotkeyManager.shared.bindings.values.sorted { $0.title < $1.title }
                if bindings.isEmpty {
                    LabeledContent(L("Scorciatoie globali")) { Text(L("Nessuna scorciatoia attiva")).foregroundStyle(.secondary) }
                }
                ForEach(bindings, id: \.id) { b in
                    LabeledContent(b.title) {
                        HStack(spacing: 8) {
                            Text(b.combo.display).font(.system(.body, design: .rounded).weight(.semibold))
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.secondary.opacity(0.15)))
                            Text(registry.module(b.owner)?.title ?? "").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .formStyle(.columns)
    }
}
