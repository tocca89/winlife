import Foundation
import ServiceManagement
import WinLifeBatteryCore

/// App side of WinLifeHelper: SMAppService registration + NSXPCConnection.
final class HelperClient {
    enum Status: Equatable {
        case notRegistered, requiresApproval, enabled, notFound

        var title: String {
            switch self {
            case .notRegistered: L("Non installato")
            case .requiresApproval: L("In attesa di approvazione")
            case .enabled: L("Attivo")
            case .notFound: L("Non trovato nel pacchetto dell'app")
            }
        }
    }

    private var service: SMAppService { .daemon(plistName: HelperConstants.plistName) }
    private var connection: NSXPCConnection?

    var status: Status {
        switch service.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        // macOS also answers .notFound for a daemon that simply hasn't been registered yet: only report
        // "missing" when the plist really isn't in the app bundle.
        case .notFound: Self.plistInBundle ? .notRegistered : .notFound
        default: .notRegistered
        }
    }

    private static var plistInBundle: Bool {
        FileManager.default.fileExists(atPath: Bundle.main.bundleURL
            .appendingPathComponent("Contents/Library/LaunchDaemons/\(HelperConstants.plistName)").path)
    }

    /// Registers the daemon. macOS then asks the user to allow it in System Settings › Login Items.
    func register() throws { try service.register() }

    func unregister(_ done: @escaping @MainActor @Sendable (Error?) -> Void) {
        invalidate()
        service.unregister { error in
            DispatchQueue.main.async { done(error) }
        }
    }

    func openLoginItems() { SMAppService.openSystemSettingsLoginItems() }

    func invalidate() {
        connection?.invalidate()
        connection = nil
    }

    private func proxy(_ onError: @escaping @MainActor @Sendable (String) -> Void) -> WinLifeHelperProtocol? {
        guard status == .enabled else { onError(L("Helper non installato")); return nil }
        if connection == nil {
            let c = NSXPCConnection(machServiceName: HelperConstants.machServiceName, options: .privileged)
            c.remoteObjectInterface = NSXPCInterface(with: WinLifeHelperProtocol.self)
            // Talk only to our own helper: same Team ID, helper identifier.
            if let team = CodeSigning.currentTeamID(),
               let req = HelperValidation.requirement(identifier: HelperConstants.helperIdentifier, teamID: team) {
                c.setCodeSigningRequirement(req)
            }
            c.invalidationHandler = { [weak self] in DispatchQueue.main.async { self?.connection = nil } }
            c.interruptionHandler = { [weak self] in DispatchQueue.main.async { self?.connection = nil } }
            c.resume()
            connection = c
        }
        return connection?.remoteObjectProxyWithErrorHandler { error in
            let msg = error.localizedDescription
            DispatchQueue.main.async { onError(msg) }
        } as? WinLifeHelperProtocol
    }

    /// Runs `body` against the helper; `done` gets nil or an error message on the main actor (exactly once).
    private func send(_ done: @escaping @MainActor @Sendable (String?) -> Void,
                      _ body: (WinLifeHelperProtocol, @escaping @Sendable (String?) -> Void) -> Void) {
        let once = OnceBox(done)
        guard let p = proxy({ once.fire($0) }) else { return }
        body(p) { err in DispatchQueue.main.async { once.fire(err) } }
    }

    func setCharging(_ on: Bool, _ done: @escaping @MainActor @Sendable (String?) -> Void) {
        send(done) { p, reply in p.setChargingEnabled(on, reply: reply) }
    }

    func setAdapter(_ on: Bool, _ done: @escaping @MainActor @Sendable (String?) -> Void) {
        send(done) { p, reply in p.setAdapterEnabled(on, reply: reply) }
    }

    func setLED(_ mode: MagSafeLED, _ done: @escaping @MainActor @Sendable (String?) -> Void) {
        send(done) { p, reply in p.setMagSafeLED(mode.rawValue, reply: reply) }
    }

    func heartbeat() {
        proxy { _ in }?.heartbeat {}
    }

    func version(_ done: @escaping @MainActor @Sendable (String?) -> Void) {
        let once = OnceBox<String?>({ v in done(v) })
        guard let p = proxy({ _ in once.fire(nil) }) else { return }
        p.version { v in DispatchQueue.main.async { once.fire(v) } }
    }
}

/// Calls a main-actor completion at most once (XPC may deliver both a reply and an error).
/// Only touched on the main actor, so it needs no lock.
private final class OnceBox<T> {
    private var done: (@MainActor @Sendable (T) -> Void)?
    init(_ done: @escaping @MainActor @Sendable (T) -> Void) { self.done = done }
    func fire(_ v: T) {
        let d = done
        done = nil
        d?(v)
    }
}
