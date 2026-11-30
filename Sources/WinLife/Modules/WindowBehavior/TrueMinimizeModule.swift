import AppKit
import SwiftUI

/// Minimize windows into the app icon: switches on the Dock's own setting and restores it when turned off.
final class TrueMinimizeModule: WinLifeModule {
    let id = "trueMinimize"
    var title: String { L("Riduci nell'icona") }
    let symbol = "arrow.down.right.and.arrow.up.left"
    var summary: String { L("Le finestre ridotte finiscono nell'icona dell'app, non in un'icona a parte nel Dock.") }
    let inspiredBy = "macOS"
    let enabledByDefault = false

    private var active = false
    /// Serial, so a quick off/on can't interleave two read-modify-write sequences on the Dock's preferences.
    private let queue = DispatchQueue(label: "winlife.trueMinimize", qos: .utility)

    func start() {
        guard !active else { return }
        active = true
        queue.async { TrueMinimizeDock.applyStart() }
    }

    func stop() {
        guard active else { return }
        active = false
        // Restore the Dock only when the user turns the module off. When WinLife merely quits (module still
        // enabled), leave the setting on: restoring it would restart the Dock at every quit and again at launch.
        guard !ModuleRegistry.shared.isEnabled(self) else { return }
        queue.async { TrueMinimizeDock.applyStop() }
    }

    func settingsView() -> AnyView {
        AnyView(Section(L("Come funziona")) {
            Text(L("Attiva l'impostazione del Dock «Riduci le finestre nell'icona dell'applicazione». Il Dock si riavvia per un attimo quando attivi o disattivi il modulo."))
                .font(.caption).foregroundStyle(.secondary)
        })
    }
}

/// Reads/writes the Dock preference through `/usr/bin/defaults`. Always call from a background queue (spawns processes).
nonisolated enum TrueMinimizeDock {
    static let domain = "com.apple.dock"
    static let key = "minimize-to-application"
    static let previousKey = "trueMinimize.previous"

    static func readCurrent() -> Bool? {
        guard let out = try? Shell.run("/usr/bin/defaults", ["read", domain, key]) else { return nil }
        switch out.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "1", "true", "YES": return true
        case "0", "false", "NO": return false
        default: return nil
        }
    }

    static func applyStart() {
        let defaults = UserDefaults.standard
        let plan = TrueMinimizeLogic.planStart(current: readCurrent(), storedPrevious: defaults.string(forKey: previousKey))
        if let p = plan.storePrevious { defaults.set(p, forKey: previousKey) }
        guard plan.write else { return }
        write(true)
        restartDock()
    }

    static func applyStop() {
        let defaults = UserDefaults.standard
        let stored = defaults.string(forKey: previousKey)
        let action = TrueMinimizeLogic.planStop(current: readCurrent(), storedPrevious: stored)
        defaults.removeObject(forKey: previousKey)
        switch action {
        case .none: return
        case .set(let v): write(v)
        case .remove: _ = try? Shell.run("/usr/bin/defaults", ["delete", domain, key])
        }
        restartDock()
    }

    private static func write(_ v: Bool) {
        do { try Shell.run("/usr/bin/defaults", ["write", domain, key, "-bool", v ? "true" : "false"]) }
        catch { Log.write("trueMinimize: scrittura fallita: \(error.localizedDescription)") }
    }

    private static func restartDock() {
        _ = try? Shell.run("/usr/bin/killall", ["Dock"])
    }
}
