import AppKit
import Carbon
import IOKit.pwr_mgt
import IOKit.ps
import SwiftUI

/// Posted (on the main queue) when the power source or the battery level changes.
nonisolated let caffeinatePowerChanged = Notification.Name("winlife.caffeinate.powerChanged")

// MARK: - IOKit helpers

/// IOKit power assertions. Holds one assertion at a time; releasing is idempotent.
final class PowerAssertion {
    private var id: IOPMAssertionID = 0
    private var held = false

    var isHeld: Bool { held }

    /// `allowDisplaySleep`: only the system is kept awake; otherwise the display stays on as well.
    func hold(allowDisplaySleep: Bool) {
        release()
        let type = allowDisplaySleep ? kIOPMAssertPreventUserIdleSystemSleep : kIOPMAssertPreventUserIdleDisplaySleep
        let r = IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                            "WinLife: Mantieni sveglio" as CFString, &id)
        held = r == kIOReturnSuccess
        if !held { Log.write("caffeinate: assertion rifiutata (\(r))") }
    }

    func release() {
        guard held else { return }
        IOPMAssertionRelease(id)
        held = false
        id = 0
    }
}

nonisolated enum PowerSourceReader {
    static func snapshot() -> PowerSnapshot {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return PowerSnapshot(onAC: true, batteryPercent: nil) }
        let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        let onAC = type != kIOPMBatteryPowerKey
        var percent: Int?
        let list = (IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]) ?? []
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let cur = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            percent = Int((Double(cur) / Double(max) * 100).rounded())
            break
        }
        return PowerSnapshot(onAC: onAC, batteryPercent: percent)
    }
}

// MARK: - Preferences keys

enum CaffeinatePrefs {
    static let displaySleep = "caffeinate.allowDisplaySleep"
    static let triggerAC = "caffeinate.trigger.ac"
    static let triggerLaunch = "caffeinate.trigger.launch"
    static let triggerBattery = "caffeinate.trigger.battery"
    static let batteryThreshold = "caffeinate.trigger.batteryThreshold"
    static let hotkey = "caffeinate.hotkey"
    static let defaultHotkey = KeyCombo(kVK_ANSI_K, [.control, .option, .command], "K")
}

// MARK: - Controller

/// Owns the session, the power assertion, the timer, the triggers, the hot key and the menu bar icon.
@Observable
final class CaffeinateController {
    private(set) var state = CaffeinateState()
    /// Refreshed every second while a session runs, so views showing the remaining time update.
    private(set) var now = Date()
    private(set) var hotkeyError: String?
    private(set) var hotkey: KeyCombo?

    var allowDisplaySleep: Bool { didSet { save(allowDisplaySleep, CaffeinatePrefs.displaySleep); if state.isActive { assertion.hold(allowDisplaySleep: allowDisplaySleep) } } }
    var triggerAC: Bool { didSet { save(triggerAC, CaffeinatePrefs.triggerAC); if triggerAC { evaluatePower(previous: nil) } } }
    var triggerLaunch: Bool { didSet { save(triggerLaunch, CaffeinatePrefs.triggerLaunch) } }
    var triggerBattery: Bool { didSet { save(triggerBattery, CaffeinatePrefs.triggerBattery) } }
    var batteryThreshold: Int { didSet { save(batteryThreshold, CaffeinatePrefs.batteryThreshold) } }
    // Inputs of the popover.
    var untilTime = Date().addingTimeInterval(3600)
    var customAmount = 45
    var customInHours = false

    @ObservationIgnored private let id = "caffeinate"
    @ObservationIgnored private let assertion = PowerAssertion()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var statusItem: CaffeinateStatusItem?
    @ObservationIgnored private var powerSource: CFRunLoopSource?
    @ObservationIgnored private var powerObserver: NSObjectProtocol?
    @ObservationIgnored private var lastPower: PowerSnapshot?
    @ObservationIgnored private var running = false
    /// "Attiva all'avvio di WinLife" must fire once per launch, not each time the module is switched on.
    @ObservationIgnored private static var launchTriggerDone = false

    init() {
        let d = UserDefaults.standard
        allowDisplaySleep = d.bool(forKey: CaffeinatePrefs.displaySleep)
        triggerAC = d.bool(forKey: CaffeinatePrefs.triggerAC)
        triggerLaunch = d.bool(forKey: CaffeinatePrefs.triggerLaunch)
        triggerBattery = d.bool(forKey: CaffeinatePrefs.triggerBattery)
        let t = d.integer(forKey: CaffeinatePrefs.batteryThreshold)
        batteryThreshold = t > 0 ? t : 20
        hotkey = Self.loadHotkey()
    }

    private func save(_ v: Bool, _ key: String) { UserDefaults.standard.set(v, forKey: key) }
    private func save(_ v: Int, _ key: String) { UserDefaults.standard.set(v, forKey: key) }

    var isActive: Bool { state.isActive }

    // MARK: Lifecycle

    func activate() {
        guard !running else { return }
        running = true
        setUpStatusItem()
        registerHotkey()
        watchPower()
        if triggerLaunch, !Self.launchTriggerDone, !state.isActive { begin(.indefinite, source: .launchTrigger) }
        Self.launchTriggerDone = true
        evaluatePower(previous: nil)
    }

    func deactivate() {
        guard running else { return }
        running = false
        endSession(.moduleStopped, notify: false)
        HotkeyManager.shared.unregisterAll(owner: id)
        if let s = powerSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes)
            CFRunLoopSourceInvalidate(s)
        }
        powerSource = nil
        if let o = powerObserver { NotificationCenter.default.removeObserver(o) }
        powerObserver = nil
        lastPower = nil
        statusItem?.remove()
        statusItem = nil
    }

    // MARK: Sessions

    func begin(_ kind: SessionKind, source: SessionSource = .manual) {
        let n = Date()
        if case .whileRunning(let bid, _) = kind, !Self.isAppRunning(bid) {
            HUD.shared.failure(L("L'app non è in esecuzione"))
            return
        }
        guard state.start(kind, now: n, source: source) else { return }
        now = n
        assertion.hold(allowDisplaySleep: allowDisplaySleep)
        timer?.invalidate()
        timer = Timer.mainRepeating(every: 1, tolerance: 0.2) { [weak self] in self?.tick() }
        syncIcon()
    }

    func toggleIndefinite() {
        if state.isActive { endSession(.manual) } else { begin(.indefinite) }
    }

    func stopSession() { endSession(.manual) }

    private func tick() {
        now = Date()
        if let reason = state.evaluate(now: now, isAppRunning: Self.isAppRunning) { finish(reason, notify: true) }
    }

    private func endSession(_ reason: EndReason, notify: Bool = true) {
        guard state.stop() else { return }
        finish(reason, notify: notify)
    }

    /// Releases the assertion and tells the user why a session ended (timed endings and trigger endings only).
    private func finish(_ reason: EndReason, notify: Bool) {
        timer?.invalidate()
        timer = nil
        assertion.release()
        syncIcon()
        guard notify else { return }
        switch reason {
        case .expired, .appQuit: HUD.shared.success(L("Sessione terminata: il Mac può tornare a dormire"), urls: [])
        case .batteryLow: HUD.shared.success(L("Disattivato: batteria sotto il %d %%", batteryThreshold), urls: [])
        case .manual, .acUnplugged, .moduleStopped: break
        }
    }

    static func isAppRunning(_ bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    static func runningApps() -> [(bundleID: String, name: String)] {
        let me = Bundle.main.bundleIdentifier
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil && $0.bundleIdentifier != me }
            .compactMap { a in a.bundleIdentifier.map { ($0, a.localizedName ?? $0) } }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: Description (popover and menu)

    var title: String { state.isActive ? L("Il Mac resta sveglio") : L("Il Mac dorme normalmente") }

    var detail: String? {
        guard let s = state.session else { return nil }
        switch s.kind {
        case .indefinite: return L("Sessione senza limite di tempo")
        case .duration, .untilTime:
            let end = s.endDate.map { $0.formatted(date: .omitted, time: .shortened) } ?? ""
            return L("Fino alle %@", end)
        case .whileRunning(_, let name): return L("Finché %@ è aperta", name)
        }
    }

    var remainingText: String? { state.session?.remaining(at: now).map(RemainingFormat.string) }

    // MARK: Menu bar icon

    private func setUpStatusItem() {
        guard statusItem == nil else { return }
        let host = NSHostingController(rootView: CaffeinatePopoverView(controller: self, close: { [weak self] in self?.statusItem?.close() }))
        let s = CaffeinateStatusItem(label: L("Mantieni sveglio"), size: NSSize(width: 300, height: 420), content: host)
        s.onOptionClick = { [weak self] in self?.toggleIndefinite() }
        s.install()
        statusItem = s
        syncIcon()
    }

    private func syncIcon() { statusItem?.setActive(state.isActive) }

    // MARK: Triggers

    private func watchPower() {
        guard powerSource == nil else { return }
        // The callback runs on the main run loop; it only posts a notification (no captured state).
        if let src = IOPSNotificationCreateRunLoopSource({ _ in
            DispatchQueue.main.async { NotificationCenter.default.post(name: caffeinatePowerChanged, object: nil) }
        }, nil)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
            powerSource = src
        }
        lastPower = PowerSourceReader.snapshot()
        powerObserver = NotificationCenter.default.addMainObserver(forName: caffeinatePowerChanged) { [weak self] _ in
            self?.evaluatePower(previous: self?.lastPower)
        }
    }

    /// `previous` nil means "treat the current reading as a fresh start".
    private func evaluatePower(previous: PowerSnapshot?) {
        guard running else { return }
        let current = PowerSourceReader.snapshot()
        let settings = TriggerSettings(onACStarts: triggerAC, batteryStops: triggerBattery, batteryThreshold: batteryThreshold)
        lastPower = current
        switch TriggerLogic.decide(previous: previous, current: current, settings: settings, session: state.session) {
        case .start: begin(.indefinite, source: .acTrigger)
        case .stop(let r): endSession(r)
        case .none: break
        }
    }

    // MARK: Hot key

    private static func loadHotkey() -> KeyCombo? {
        guard let data = UserDefaults.standard.data(forKey: CaffeinatePrefs.hotkey) else { return CaffeinatePrefs.defaultHotkey }
        if data.isEmpty { return nil }
        return (try? JSONDecoder().decode(KeyCombo.self, from: data)) ?? CaffeinatePrefs.defaultHotkey
    }

    /// Settings recorder: stores the combination and registers it again.
    func setHotkey(_ c: KeyCombo?) {
        hotkey = c
        UserDefaults.standard.set(c.flatMap { try? JSONEncoder().encode($0) } ?? Data(), forKey: CaffeinatePrefs.hotkey)
        registerHotkey()
    }

    /// While the recorder listens, the current shortcut is suspended so pressing it doesn't toggle the session.
    func setRecording(_ recording: Bool) {
        if recording { HotkeyManager.shared.unregister(id: "caffeinate.toggle") } else { registerHotkey() }
    }

    private func registerHotkey() {
        hotkeyError = nil
        HotkeyManager.shared.unregister(id: "caffeinate.toggle")
        guard running, let combo = hotkey else { return }
        let err = HotkeyManager.shared.register(id: "caffeinate.toggle", owner: id, title: L("Mantieni sveglio"), combo: combo) { [weak self] in
            self?.toggleIndefinite()
        }
        switch err {
        case .none: break
        case .usedInWinLife(let other): hotkeyError = L("Già usata da «%@»", other)
        case .usedElsewhere: hotkeyError = L("Scorciatoia %@ già in uso", combo.display)
        }
    }
}

// MARK: - Status item

/// Menu bar icon: cup outline when off, filled when on. Click opens the popover, option-click toggles directly.
/// (PopoverStatusItem can't change its symbol or tell option-clicks apart, hence this small variant.)
final class CaffeinateStatusItem: NSObject {
    private var item: NSStatusItem?
    private let popover = NSPopover()
    private let label: String
    var onOptionClick: (() -> Void)?
    private var active = false

    init(label: String, size: NSSize, content: NSViewController) {
        self.label = label
        super.init()
        popover.behavior = .transient
        popover.animates = false
        popover.contentSize = size
        popover.contentViewController = content
    }

    func install() {
        guard item == nil else { return }
        let i = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        i.button?.target = self
        i.button?.action = #selector(clicked)
        i.button?.toolTip = label
        item = i
        applyImage()
    }

    func remove() {
        close()
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
    }

    func setActive(_ on: Bool) {
        active = on
        applyImage()
    }

    private func applyImage() {
        let img = NSImage(systemSymbolName: active ? "cup.and.saucer.fill" : "cup.and.saucer", accessibilityDescription: label)
        img?.isTemplate = true
        item?.button?.image = img
    }

    func close() { if popover.isShown { popover.performClose(nil) } }

    @objc private func clicked() {
        if NSApp.currentEvent?.modifierFlags.contains(.option) == true {
            close()
            onOptionClick?()
            return
        }
        if popover.isShown { close(); return }
        guard let button = item?.button else { return }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
        popover.contentViewController?.view.window?.makeKey()
    }
}
