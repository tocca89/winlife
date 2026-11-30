import AppKit
import ServiceManagement
import SwiftUI

/// Settings: "General" plus one page per module, each with its own on/off switch.
final class SettingsWindow {
    static let shared = SettingsWindow()

    @Observable final class Model {
        var selection: String? = SettingsWindow.generalID
    }

    static let generalID = "general"
    private let model = Model()
    private var window: NSWindow?

    func show(module id: String? = nil) {
        if let id { model.selection = id }
        window = WindowPresenter.present(window, title: L("Impostazioni di WinLife"), view: SettingsRoot(model: model),
                                         style: [.titled, .closable, .resizable, .miniaturizable])
        window?.setContentSize(NSSize(width: 780, height: 600))
        window?.minSize = NSSize(width: 680, height: 460)
    }
}

private struct SettingsRoot: View {
    @Bindable var model: SettingsWindow.Model
    private let registry = ModuleRegistry.shared

    var body: some View {
        NavigationSplitView {
            List(selection: $model.selection) {
                Label(L("Generale"), systemImage: "gearshape").tag(SettingsWindow.generalID)
                Section(L("Moduli")) {
                    ForEach(registry.all, id: \.id) { m in
                        HStack {
                            Label(m.title, systemImage: m.symbol)
                            Spacer()
                            StatusDot(state: ModuleState(m))
                        }
                        .tag(m.id)
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220)
        } detail: {
            if let id = model.selection, let m = registry.module(id) {
                ModulePage(module: m)
            } else {
                GeneralPage()
            }
        }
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

private struct StatusDot: View {
    let state: ModuleState
    var body: some View {
        Circle()
            .fill(state == .on ? Color.green : state == .waiting ? Color.orange : Color.secondary.opacity(0.35))
            .frame(width: 7, height: 7)
    }
}

private struct ModulePage: View {
    let module: any WinLifeModule
    private let registry = ModuleRegistry.shared

    var body: some View {
        let enabled = Binding(get: { registry.isEnabled(module) || registry.running.contains(module.id) },
                              set: { registry.setEnabled(module, $0) })
        Form {
            Section {
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: module.symbol)
                        .font(.system(size: 26, weight: .medium))
                        .frame(width: 44, height: 44)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.15)))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(module.title).font(.title2.weight(.semibold))
                        Text(module.summary).foregroundStyle(.secondary)
                        Text(L("Ispirato a %@", module.inspiredBy)).font(.caption).foregroundStyle(.tertiary)
                    }
                    Spacer()
                    Toggle("", isOn: enabled).toggleStyle(.switch).labelsHidden()
                }
                .padding(.vertical, 4)
                if !module.permissions.isEmpty {
                    PermissionRows(permissions: module.permissions)
                }
            }
            module.settingsView()
        }
        .formStyle(.grouped)
        .id(module.id)
    }
}

/// Live permission status (macOS sends no notification when it changes, so refresh periodically).
struct PermissionRows: View {
    let permissions: [Permission]
    private let ticker = PermissionTicker.shared

    var body: some View {
        ForEach(permissions) { p in
            HStack {
                Label(p.title, systemImage: p.symbol)
                Spacer()
                if p.isGranted {
                    Label(L("Concesso"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Button(L("Concedi…")) { p.request() }.controlSize(.small)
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
                if NSApp.windows.contains(where: { $0.isVisible && $0.title == L("Impostazioni di WinLife") }) { self.tick += 1 }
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
            Section(L("Lingua")) {
                Picker(L("Lingua"), selection: Binding(get: { language }, set: { Lang.apply($0); language = $0 })) {
                    Text(L("Automatica (sistema)")).tag("")
                    ForEach(Lang.all, id: \.code) { l in Text(l.name).tag(l.code) }
                }
                Text(L("Alcuni testi di sistema cambiano al prossimo avvio.")).font(.caption).foregroundStyle(.secondary)
            }
            Section(L("Sistema")) {
                Toggle(L("Apri all'avvio del Mac"), isOn: Binding(get: { sys.launchAtLogin }, set: { v in
                    do {
                        if v { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        sys.launchAtLogin = v
                        sys.loginError = nil
                    } catch {
                        sys.loginError = error.localizedDescription
                    }
                }))
                if let e = sys.loginError { Text(e).font(.caption).foregroundStyle(.red) }
                HStack {
                    Toggle(L("Controlla gli aggiornamenti automaticamente"), isOn: $autoUpdate)
                    Spacer()
                    Button(L("Controlla ora")) { Updater.check(userInitiated: true) }.controlSize(.small)
                }
            }
            Section(L("Permessi")) {
                PermissionRows(permissions: Permission.allCases)
                Text(L("Ogni modulo chiede solo i permessi che gli servono, quando lo attivi."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(L("Scorciatoie globali")) {
                let bindings = HotkeyManager.shared.bindings.values.sorted { $0.title < $1.title }
                if bindings.isEmpty {
                    Text(L("Nessuna scorciatoia attiva")).foregroundStyle(.secondary)
                }
                ForEach(bindings, id: \.id) { b in
                    HStack {
                        Text(b.title)
                        Spacer()
                        Text(registry.module(b.owner)?.title ?? "").font(.caption).foregroundStyle(.secondary)
                        Text(b.combo.display).font(.system(.body, design: .rounded).weight(.semibold))
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 5).fill(Color.secondary.opacity(0.15)))
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}
