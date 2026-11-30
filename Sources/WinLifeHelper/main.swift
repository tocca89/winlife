import Foundation
import IOKit
import IOKit.pwr_mgt
import WinLifeBatteryCore

// WinLifeHelper: launchd daemon (root) registered by the Battery module with SMAppService.daemon.
// It only writes a fixed set of SMC charging keys, and only for clients signed as app.winlife.WinLife
// by the same Team ID. Fail-safe rules:
//  - on launch, on SIGTERM (unregister / shutdown) and when the last client disconnects: charging and
//    adapter are re-enabled, so the Mac can never be left unable to charge;
//  - before system sleep the adapter is reconnected (force discharge is never left on unattended);
//  - with the adapter disconnected and no message from the app for 10 minutes, it is reconnected.

/// Owns the SMC connection and the applied state. All mutable state is touched only on `queue`
/// (every public method hops onto it with `queue.sync`), which is why sharing the reference across
/// XPC / signal / power-notification queues is safe.
final class Controller: @unchecked Sendable {
    let queue = DispatchQueue(label: "app.winlife.helper.smc")
    private let smc = SMCConnection()
    private let available: Set<String>
    private var chargingDisabled = false
    private var adapterDisabled = false
    private var ledChanged = false
    private var lastMessage = Date()
    private var clients = 0

    init() {
        available = smc?.available(ChargeControl.probeKeys) ?? []
    }

    var capabilities: [String] { available.sorted() }

    private func apply(_ writes: [ChargeControl.Write]?) -> String? {
        guard let smc else { return "AppleSMC not available" }
        guard let writes else { return "unsupported on this Mac" }
        for w in writes {
            do { try smc.write(w.key, bytes: w.bytes) } catch { return error.description }
        }
        return nil
    }

    func setCharging(_ enabled: Bool) -> String? {
        queue.sync {
            lastMessage = Date()
            let err = apply(ChargeControl.chargingWrites(enabled: enabled, available: available))
            if err == nil { chargingDisabled = !enabled }
            log("charging \(enabled ? "on" : "off") -> \(err ?? "ok")")
            return err
        }
    }

    func setAdapter(_ enabled: Bool) -> String? {
        queue.sync {
            lastMessage = Date()
            let err = apply(ChargeControl.adapterWrites(enabled: enabled, available: available))
            if err == nil { adapterDisabled = !enabled }
            log("adapter \(enabled ? "on" : "off") -> \(err ?? "ok")")
            return err
        }
    }

    func setLED(_ raw: UInt8) -> String? {
        guard let mode = HelperValidation.ledMode(raw) else { return "invalid LED mode \(raw)" }
        return queue.sync {
            lastMessage = Date()
            guard let w = ChargeControl.ledWrite(mode, available: available) else { return "unsupported on this Mac" }
            let err = apply([w])
            if err == nil { ledChanged = mode != .system }
            return err
        }
    }

    func read(_ key: String) -> (String?, String?) {
        guard let key = HelperValidation.diagnosticKey(key) else { return (nil, "invalid key") }
        return queue.sync {
            guard let smc else { return (nil, "AppleSMC not available") }
            do {
                let v = try smc.read(key)
                return ("\(v.type) \(v.hex)", nil)
            } catch { return (nil, "\(error)") }
        }
    }

    func touch() { queue.sync { lastMessage = Date() } }

    func clientConnected() { queue.sync { clients += 1 } }

    func clientDisconnected() {
        queue.sync {
            clients = max(0, clients - 1)
            if clients == 0 { restoreLocked(reason: "last client disconnected") }
        }
    }

    /// Re-enables adapter and charging, LED back to system control.
    func restore(reason: String, force: Bool = false) { queue.sync { restoreLocked(reason: reason, force: force) } }

    private func restoreLocked(reason: String, force: Bool = false) {
        if adapterDisabled || force, let w = ChargeControl.adapterWrites(enabled: true, available: available) {
            if apply(w) == nil { adapterDisabled = false }
        }
        if chargingDisabled || force, let w = ChargeControl.chargingWrites(enabled: true, available: available) {
            if apply(w) == nil { chargingDisabled = false }
        }
        if ledChanged || force, let w = ChargeControl.ledWrite(.system, available: available) {
            if apply([w]) == nil { ledChanged = false }
        }
        log("restored (\(reason))")
    }

    func prepareForSleep() {
        queue.sync {
            guard adapterDisabled, let w = ChargeControl.adapterWrites(enabled: true, available: available) else { return }
            if apply(w) == nil { adapterDisabled = false }
            log("adapter reconnected before sleep")
        }
    }

    func watchdog() {
        queue.sync {
            guard adapterDisabled, Date().timeIntervalSince(lastMessage) > HelperConstants.adapterWatchdog,
                  let w = ChargeControl.adapterWrites(enabled: true, available: available) else { return }
            if apply(w) == nil { adapterDisabled = false }
            log("watchdog: no message from the app, adapter reconnected")
        }
    }
}

func log(_ s: String) {
    FileHandle.standardError.write(Data("WinLifeHelper: \(s)\n".utf8))
}

// MARK: - XPC

final class Service: NSObject, WinLifeHelperProtocol {
    private let controller: Controller
    init(_ controller: Controller) { self.controller = controller }

    func version(reply: @escaping @Sendable (String) -> Void) { controller.touch(); reply(HelperConstants.version) }
    func capabilities(reply: @escaping @Sendable ([String]) -> Void) { reply(controller.capabilities) }
    func setChargingEnabled(_ enabled: Bool, reply: @escaping @Sendable (String?) -> Void) { reply(controller.setCharging(enabled)) }
    func setAdapterEnabled(_ enabled: Bool, reply: @escaping @Sendable (String?) -> Void) { reply(controller.setAdapter(enabled)) }
    func setMagSafeLED(_ mode: UInt8, reply: @escaping @Sendable (String?) -> Void) { reply(controller.setLED(mode)) }
    func readKey(_ key: String, reply: @escaping @Sendable (String?, String?) -> Void) {
        let (v, e) = controller.read(key)
        reply(v, e)
    }
    func heartbeat(reply: @escaping @Sendable () -> Void) { controller.touch(); reply() }
}

final class ListenerDelegate: NSObject, NSXPCListenerDelegate {
    private let controller: Controller
    /// nil when the helper itself has no Team ID (ad-hoc build): then every connection is refused.
    private let requirement: String?

    init(_ controller: Controller) {
        self.controller = controller
        requirement = CodeSigning.currentTeamID().flatMap {
            HelperValidation.requirement(identifier: HelperConstants.appBundleID, teamID: $0)
        }
        super.init()
        if requirement == nil { log("no Team ID in the helper's signature: refusing all clients") }
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard let requirement else { return false }
        // The XPC runtime checks the peer's signature against this requirement (by audit token, so a
        // PID reuse race is not possible) and invalidates the connection on a mismatch.
        connection.setCodeSigningRequirement(requirement)
        connection.exportedInterface = NSXPCInterface(with: WinLifeHelperProtocol.self)
        connection.exportedObject = Service(controller)
        let controller = self.controller
        controller.clientConnected()
        connection.invalidationHandler = { controller.clientDisconnected() }
        connection.resume()
        return true
    }
}

// MARK: - Power notifications (reconnect the adapter before sleep)

/// Passed to the IOKit callback as refcon. `rootPort` is written once before notifications are enabled.
final class PowerBox: @unchecked Sendable {
    let controller: Controller
    var rootPort: io_connect_t = 0
    init(_ c: Controller) { controller = c }
}

// iokit_common_msg(0x270 / 0x280): kIOMessageCanSystemSleep / kIOMessageSystemWillSleep
// (function-like macros, not imported into Swift).
let messageCanSystemSleep: UInt32 = 0xE000_0270
let messageSystemWillSleep: UInt32 = 0xE000_0280

func registerSleepHandler(_ box: PowerBox, queue: DispatchQueue) {
    var port: IONotificationPortRef?
    var notifier: io_object_t = 0
    let refcon = Unmanaged.passRetained(box).toOpaque() // lives for the whole process
    let root = IORegisterForSystemPower(refcon, &port, { refcon, _, messageType, argument in
        guard let refcon else { return }
        let box = Unmanaged<PowerBox>.fromOpaque(refcon).takeUnretainedValue()
        switch messageType {
        case messageSystemWillSleep:
            box.controller.prepareForSleep()
            IOAllowPowerChange(box.rootPort, Int(bitPattern: argument))
        case messageCanSystemSleep:
            IOAllowPowerChange(box.rootPort, Int(bitPattern: argument))
        default:
            break
        }
    }, &notifier)
    guard root != 0, let port else { log("IORegisterForSystemPower failed"); return }
    box.rootPort = root
    IONotificationPortSetDispatchQueue(port, queue)
}

// MARK: - Main

/// Daemon setup. Top-level code in main.swift is main-actor isolated in Swift 6, but the signal, watchdog and
/// sleep handlers below run on `powerQueue`: closures created at top level would inherit the main actor and
/// trip the runtime isolation checks ("data race detected"). Building everything inside a nonisolated function
/// keeps those closures nonisolated; `Controller` is thread-safe (see its declaration).
nonisolated enum HelperMain {
    static func run() -> Never {
        let controller = Controller()
        // A previous instance may have been killed with the adapter off or charging inhibited: start clean.
        // The app re-applies its state within seconds of connecting.
        controller.restore(reason: "launch", force: true)

        let powerQueue = DispatchQueue(label: "app.winlife.helper.power")
        registerSleepHandler(PowerBox(controller), queue: powerQueue)

        signal(SIGTERM, SIG_IGN)
        let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: powerQueue)
        termSource.setEventHandler {
            controller.restore(reason: "SIGTERM", force: true)
            exit(0)
        }
        termSource.resume()

        let watchdogTimer = DispatchSource.makeTimerSource(queue: powerQueue)
        watchdogTimer.schedule(deadline: .now() + 60, repeating: 60)
        watchdogTimer.setEventHandler { controller.watchdog() }
        watchdogTimer.resume()

        let delegate = ListenerDelegate(controller)
        let listener = NSXPCListener(machServiceName: HelperConstants.machServiceName)
        listener.delegate = delegate
        listener.resume()
        log("started, version \(HelperConstants.version), keys \(controller.capabilities)")
        dispatchMain()
    }
}

HelperMain.run()
