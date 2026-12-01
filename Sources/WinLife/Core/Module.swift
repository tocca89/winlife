import AppKit
import SwiftUI

/// One WinLife feature (File Converter, Clipboard, Window Snap…). Each lives in `Modules/<Name>/`
/// and is listed once in `ModuleRegistry.all`. Everything here runs on the main actor.
protocol WinLifeModule: AnyObject {
    /// Stable identifier, used for preferences keys ("module.<id>.enabled"). Never change it once shipped.
    var id: String { get }
    var title: String { get }
    /// SF Symbol shown in Settings.
    var symbol: String { get }
    /// One line for the Settings sidebar/header.
    var summary: String { get }
    /// The app this module copies its features from (shown in Settings, see winlife-plan-v2.md).
    var inspiredBy: String { get }
    /// Permissions the module cannot work without. Requested when the user turns the module on.
    var permissions: [Permission] { get }
    var enabledByDefault: Bool { get }

    /// Called when the module is turned on (at launch or from Settings). Must be idempotent.
    func start()
    /// Called when the module is turned off. Must remove every monitor, timer, hot key and window it created.
    func stop()

    /// Extra items for the menu bar menu, shown while the module is on. Rebuilt every time the menu opens.
    func menuItems() -> [NSMenuItem]
    /// The module's page in Settings (below the shared header with the on/off switch).
    func settingsView() -> AnyView
    /// The content of the module's menu bar popover, for the `--preview-popover <id>` screenshot hook.
    func popoverPreview() -> AnyView?
}

extension WinLifeModule {
    var permissions: [Permission] { [] }
    var enabledByDefault: Bool { true }
    func menuItems() -> [NSMenuItem] { [] }
    func popoverPreview() -> AnyView? { nil }
}

/// Owns the module list and their on/off state.
@Observable
final class ModuleRegistry {
    static let shared = ModuleRegistry()

    /// Add a module here: one line per module.
    let all: [any WinLifeModule] = [
        FileConverterModule(),
        SystemMonitorModule(),
        ClipboardModule(),
        ColorPickerModule(),
        TrueCloseModule(),
        FinderCutModule(),
        AltTabModule(),
        DockPreviewModule(),
        ScreenshotModule(),
        CaffeinateModule(),
        BatteryModule(),
    ]

    /// Modules currently running.
    private(set) var running: Set<String> = []
    /// Modules waiting for a permission before they can start.
    private(set) var waitingForPermission: Set<String> = []

    private let defaults = UserDefaults.standard
    private var permissionPoll: Task<Void, Never>?

    func module(_ id: String) -> (any WinLifeModule)? { all.first { $0.id == id } }

    func isEnabled(_ m: any WinLifeModule) -> Bool {
        defaults.object(forKey: key(m)) as? Bool ?? m.enabledByDefault
    }

    /// Starts every enabled module whose permissions are already granted. Call once at launch.
    func startEnabled() {
        for m in all where isEnabled(m) { activate(m, askForPermissions: false) }
    }

    func setEnabled(_ m: any WinLifeModule, _ on: Bool) {
        defaults.set(on, forKey: key(m))
        if on { activate(m, askForPermissions: true) } else { deactivate(m) }
    }

    func stopAll() { for m in all { deactivate(m) } }

    // MARK: Private

    private func key(_ m: any WinLifeModule) -> String { "module.\(m.id).enabled" }

    private func activate(_ m: any WinLifeModule, askForPermissions: Bool) {
        guard !running.contains(m.id) else { return }
        let missing = m.permissions.filter { !$0.isGranted }
        if missing.isEmpty {
            waitingForPermission.remove(m.id)
            m.start()
            running.insert(m.id)
            Log.write("modulo avviato: \(m.id)")
            return
        }
        waitingForPermission.insert(m.id)
        if askForPermissions { missing.first?.request() }
        watchPermissions()
    }

    private func deactivate(_ m: any WinLifeModule) {
        waitingForPermission.remove(m.id)
        guard running.contains(m.id) else { return }
        m.stop()
        running.remove(m.id)
        Log.write("modulo fermato: \(m.id)")
    }

    /// macOS gives no callback when a permission is granted in System Settings: poll while someone is waiting.
    private func watchPermissions() {
        guard permissionPoll == nil else { return }
        permissionPoll = Task { [weak self] in
            while let self, !self.waitingForPermission.isEmpty, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.5))
                for id in self.waitingForPermission {
                    if let m = self.module(id), self.isEnabled(m) { self.activate(m, askForPermissions: false) }
                }
            }
            self?.permissionPoll = nil
        }
    }
}
