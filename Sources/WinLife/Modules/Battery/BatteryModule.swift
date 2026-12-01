import AppKit
import SwiftUI
import WinLifeBatteryCore

/// Preference keys of the Battery module.
nonisolated enum BatteryPrefs {
    static let limit = "battery.limit"
    static let sailing = "battery.sailing"
    static let sailingDelta = "battery.sailingDelta"
    static let heat = "battery.heat"
    static let heatThreshold = "battery.heatThreshold"
    static let discharge = "battery.discharge"
    static let led = "battery.magSafeLED"
    static let ignoreConflict = "battery.ignoreConflict"
    static let showPercent = "battery.showPercent"
    /// The user's native macOS limit before WinLife first changed it: [enabled (0/1), limit].
    static let nativeOriginal = "battery.nativeOriginal"

    static func settings(_ d: UserDefaults = .standard) -> BatterySettings {
        var s = BatterySettings()
        if d.object(forKey: limit) != nil { s.limit = d.integer(forKey: limit) }
        if d.object(forKey: sailing) != nil { s.sailing = d.bool(forKey: sailing) }
        if d.object(forKey: sailingDelta) != nil { s.sailingDelta = d.integer(forKey: sailingDelta) }
        if d.object(forKey: heat) != nil { s.heatProtection = d.bool(forKey: heat) }
        if d.object(forKey: heatThreshold) != nil { s.heatThreshold = d.double(forKey: heatThreshold) }
        if d.object(forKey: discharge) != nil { s.discharge = d.bool(forKey: discharge) }
        if d.object(forKey: led) != nil { s.magSafeLED = d.bool(forKey: led) }
        return s.clamped()
    }
}

@Observable
final class BatteryModel {
    var info = BatteryInfo()
    var decision: ChargeDecision?
    var state = ControlState()
    var helperStatus: HelperClient.Status = .notRegistered
    var helperVersion: String?
    var helperError: String?
    /// SMC charging keys present on this Mac (read locally, no root needed).
    var smcKeys: Set<String> = []
    var native: NativeLimitStatus?
    var conflicts: [String] = []
    /// False while a conflicting app runs (and the user didn't choose to ignore it).
    var controlling = false
    /// Something the current settings need but this Mac / setup can't do.
    var notices: [String] = []
    var lastError: String?

    var hasSMCInhibit: Bool { smcKeys.contains("CHTE") || smcKeys.contains("CH0B") }
    var hasAdapterKey: Bool { smcKeys.contains("CHIE") || smcKeys.contains("CH0J") || smcKeys.contains("CH0I") }
    var hasLED: Bool { smcKeys.contains("ACLC") }
}

/// Module: charge limiter in its own menu bar item (features of AlDente).
final class BatteryModule: WinLifeModule {
    let id = "battery"
    var title: String { L("Batteria") }
    let symbol = "battery.75percent"
    var summary: String { L("Limite di carica, Sailing, protezione dal calore e scarica, come AlDente.") }
    let inspiredBy = "AlDente"
    var enabledByDefault: Bool { false }

    let model = BatteryModel()
    func popoverPreview() -> AnyView? { AnyView(BatteryPopoverView(module: self)) }
    let helper = HelperClient()
    private let native = NativeChargeLimit()
    private var smc: SMCConnection?
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var timer: Timer?
    private var powerObserver: PowerSourceObserver?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var debounce: Task<Void, Never>?
    private var sleeping = false
    private var cliConflicts: [String] = []
    private var lastCLICheck = Date.distantPast
    private var cliCheckRunning = false

    /// Last state successfully sent (nil = never touched by WinLife since start).
    private struct Applied {
        var charging: Bool?
        var nativeLimit: Int?
        var adapter: Bool = true
        var led: MagSafeLED?
    }
    private var applied = Applied()

    private var defaults: UserDefaults { .standard }

    // MARK: Lifecycle

    func start() {
        guard statusItem == nil else { return }
        smc = SMCConnection()
        model.smcKeys = smc?.available(ChargeControl.probeKeys) ?? []
        model.state = Self.loadState()
        let item = NSStatusBar.winLifeItem("battery", length: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(togglePopover(_:))
        item.button?.imagePosition = .imageLeading
        statusItem = item

        powerObserver = PowerSourceObserver { [weak self] in self?.tick() }
        let ws = NSWorkspace.shared.notificationCenter
        observers = [
            (ws, ws.addMainObserver(forName: NSWorkspace.willSleepNotification) { [weak self] _ in
                self?.sleeping = true
                self?.tick()
            }),
            (ws, ws.addMainObserver(forName: NSWorkspace.didWakeNotification) { [weak self] _ in
                self?.sleeping = false
                self?.tick()
            }),
            (ws, ws.addMainObserver(forName: NSWorkspace.didLaunchApplicationNotification) { [weak self] _ in self?.tick() }),
            (ws, ws.addMainObserver(forName: NSWorkspace.didTerminateApplicationNotification) { [weak self] _ in self?.tick() }),
            (NotificationCenter.default, NotificationCenter.default.addMainObserver(forName: UserDefaults.didChangeNotification) { [weak self] _ in
                self?.scheduleTick()
            }),
        ]
        timer = Timer.mainRepeating(every: 15, tolerance: 2) { [weak self] in self?.tick() }
        refreshNative()
        refreshHelper()
        tick()
    }

    func stop() {
        guard statusItem != nil else { return }
        // Quitting WinLife keeps the user's charge limit in macOS (otherwise every quit/relaunch would put back
        // the limit found at first start, e.g. AlDente's). Only turning the module off restores it.
        release(restoreNativeLimit: !ModuleRegistry.shared.isEnabled(self))
        timer?.invalidate()
        timer = nil
        debounce?.cancel()
        debounce = nil
        powerObserver?.invalidate()
        powerObserver = nil
        for (c, o) in observers { c.removeObserver(o) }
        observers = []
        popover?.close()
        popover = nil
        if let statusItem { NSStatusBar.removeWinLifeItem(statusItem) }
        statusItem = nil
        helper.invalidate()
        smc = nil
    }

    func menuItems() -> [NSMenuItem] {
        let state = NSMenuItem(title: statusLine, action: nil, keyEquivalent: "")
        state.isEnabled = false
        let topUp = model.state.topUp
            ? MenuAction.item(L("Annulla carica al 100 %")) { [weak self] in self?.setTopUp(false) }
            : MenuAction.item(L("Carica al 100 % adesso")) { [weak self] in self?.setTopUp(true) }
        return [state, topUp]
    }

    func settingsView() -> AnyView { AnyView(BatterySettingsView(module: self)) }

    var statusLine: String {
        let pct = "\(model.info.soc) %"
        if !model.conflicts.isEmpty, !model.controlling {
            return L("Batteria %@ · %@ attivo", pct, model.conflicts.joined(separator: ", "))
        }
        return L("Batteria %@ · %@", pct, (model.decision?.activity ?? .onBattery).title)
    }

    // MARK: Actions (UI)

    func setTopUp(_ on: Bool) {
        var st = model.state
        st.topUp = on
        if on { st.calibration = nil }
        commit(st)
    }

    func startCalibration() {
        var st = model.state
        st.calibration = .dischargeTo15
        st.topUp = false
        commit(st)
    }

    func cancelCalibration() {
        var st = model.state
        st.calibration = nil
        commit(st)
    }

    private func commit(_ st: ControlState) {
        model.state = st
        Self.saveState(st)
        tick()
    }

    func installHelper() {
        do {
            try helper.register()
            model.helperError = nil
        } catch {
            model.helperError = error.localizedDescription
        }
        refreshHelper()
        if helper.status == .requiresApproval { helper.openLoginItems() }
    }

    /// Re-enables charging and the adapter first, then unregisters (the helper also restores on SIGTERM).
    func removeHelper() {
        let h = helper
        h.setAdapter(true) { [weak self] _ in
            h.setCharging(true) { _ in
                h.setLED(.system) { _ in
                    h.unregister { error in
                        self?.applied.charging = nil
                        self?.applied.adapter = true
                        self?.applied.led = nil
                        self?.model.helperError = error?.localizedDescription
                        self?.refreshHelper()
                    }
                }
            }
        }
    }

    func refreshHelper() {
        model.helperStatus = helper.status
        if model.helperStatus == .enabled, model.helperVersion == nil {
            helper.version { [weak self] v in self?.model.helperVersion = v }
        } else if model.helperStatus != .enabled {
            model.helperVersion = nil
        }
    }

    private func refreshNative() {
        native.status { [weak self] s in
            self?.model.native = s
            self?.tick()
        }
    }

    // MARK: Control loop

    private func scheduleTick() {
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.tick()
        }
    }

    private func tick() {
        guard statusItem != nil else { return }
        let info = BatteryReader.read(smc: smc)
        model.info = info
        if model.helperStatus != helper.status { refreshHelper() }
        refreshCLIConflicts()

        let running = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
        model.conflicts = ConflictDetector.conflicts(runningBundleIDs: running, cliRunning: cliConflicts)
        let blocked = !model.conflicts.isEmpty && !defaults.bool(forKey: BatteryPrefs.ignoreConflict)

        let settings = BatteryPrefs.settings(defaults)
        var st = model.state
        let input = BatteryInput(soc: info.soc, pluggedIn: info.pluggedIn, temperature: info.temperature,
                                 lidClosed: info.lidClosed, sleeping: sleeping, now: Date())
        let d = BatteryEngine.decide(settings, input, &st)
        if st != model.state {
            model.state = st
            Self.saveState(st)
        }
        model.decision = d
        model.controlling = info.present && !blocked

        if model.controlling {
            apply(d, settings: settings, soc: info.soc)
        } else {
            release()
            model.notices = []
        }
        updateStatusItem()
    }

    private func apply(_ d: ChargeDecision, settings: BatterySettings, soc: Int) {
        var notices: [String] = []
        let helperOn = model.helperStatus == .enabled

        // Charging switch: SMC inhibit through the helper, else the native macOS limit.
        if model.hasSMCInhibit && helperOn {
            if applied.charging != d.chargingAllowed {
                let want = d.chargingAllowed
                applied.charging = want
                helper.setCharging(want) { [weak self] err in self?.report(err) { $0.applied.charging = nil } }
            }
        } else if let n = model.native, n.supported {
            let target: Int
            if model.state.topUp { target = 100 }
            else if case .calibrating = d.activity { target = 100 }
            else { target = settings.limit }
            if let v = BatteryEngine.nativeLimit(chargingAllowed: d.chargingAllowed, soc: soc, target: target, steps: n.steps) {
                if applied.nativeLimit != v { setNative(v) }
            } else {
                notices.append(L("Sotto l'80 % macOS non può fermare la carica: serve l'helper su un Mac con chiave SMC CHTE/CH0B."))
            }
            if settings.limit < (n.steps.min() ?? 80), !model.hasSMCInhibit {
                notices.append(L("Il limite nativo di macOS parte da %d %%: sotto questo valore la carica si ferma solo all'%d %%.",
                                 n.steps.min() ?? 80, n.steps.min() ?? 80))
            }
        } else if !d.chargingAllowed {
            notices.append(helperOn ? L("Questo Mac non ha una chiave SMC nota per fermare la carica.")
                                    : L("Installa l'helper per fermare la carica."))
        }

        // Adapter (discharge): helper only.
        if applied.adapter != d.adapterEnabled {
            if helperOn && model.hasAdapterKey {
                let want = d.adapterEnabled
                applied.adapter = want
                helper.setAdapter(want) { [weak self] err in self?.report(err) { $0.applied.adapter = !want } }
            } else if !d.adapterEnabled {
                notices.append(helperOn ? L("Questo Mac non supporta la scarica con l'alimentatore collegato.")
                                        : L("La scarica richiede l'helper."))
            }
        }
        if !applied.adapter { helper.heartbeat() }

        // MagSafe LED.
        if helperOn, model.hasLED, settings.magSafeLED || applied.led != nil, applied.led != d.led {
            let want = d.led
            applied.led = want
            helper.setLED(want) { [weak self] err in self?.report(err) { $0.applied.led = nil } }
        }
        model.notices = notices
    }

    private func report(_ err: String?, rollback: @MainActor (BatteryModule) -> Void) {
        model.lastError = err
        if err != nil {
            rollback(self)
            Log.write("batteria: \(err ?? "")")
        }
    }

    private func setNative(_ v: Int) {
        if defaults.object(forKey: BatteryPrefs.nativeOriginal) == nil, let n = model.native {
            defaults.set([n.enabled ? 1 : 0, n.limit], forKey: BatteryPrefs.nativeOriginal)
        }
        applied.nativeLimit = v
        native.setLimit(v) { [weak self] err in
            self?.report(err) { $0.applied.nativeLimit = nil }
            if err == nil { self?.model.native?.limit = v; self?.model.native?.enabled = true }
        }
    }

    /// Undoes what WinLife changed (module off, conflict detected, app quitting). Adapter, charging and LED are
    /// always given back; the native limit only when `restoreNativeLimit` (not on a plain quit).
    private func release(restoreNativeLimit: Bool = true) {
        if model.helperStatus == .enabled {
            if !applied.adapter { helper.setAdapter(true) { _ in } }
            if applied.charging == false { helper.setCharging(true) { _ in } }
            if let led = applied.led, led != .system { helper.setLED(.system) { _ in } }
        }
        applied.adapter = true
        applied.charging = nil
        applied.led = nil
        if restoreNativeLimit, applied.nativeLimit != nil || defaults.object(forKey: BatteryPrefs.nativeOriginal) != nil {
            restoreNative()
        } else {
            applied.nativeLimit = nil
        }
    }

    private func restoreNative() {
        applied.nativeLimit = nil
        guard let orig = defaults.array(forKey: BatteryPrefs.nativeOriginal) as? [Int], orig.count == 2 else { return }
        defaults.removeObject(forKey: BatteryPrefs.nativeOriginal)
        if orig[0] == 1 { native.setLimit(orig[1]) { _ in } } else { native.disable { _ in } }
    }

    /// `ps` is blocking: refreshed on a GCD queue at most once a minute.
    private func refreshCLIConflicts() {
        guard !cliCheckRunning, Date().timeIntervalSince(lastCLICheck) > 60 else { return }
        cliCheckRunning = true
        lastCLICheck = Date()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let out = (try? Shell.run("/bin/ps", ["-axo", "command"])) ?? ""
            let tools = ConflictDetector.cliTools(psLines: out.components(separatedBy: "\n"))
            DispatchQueue.main.async {
                guard let self else { return }
                self.cliCheckRunning = false
                if tools != self.cliConflicts {
                    self.cliConflicts = tools
                    self.tick()
                }
            }
        }
    }

    // MARK: Persistence

    private static var stateURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WinLife/battery/state.json")
    }

    static func loadState() -> ControlState {
        guard let data = try? Data(contentsOf: stateURL),
              let s = try? JSONDecoder().decode(ControlState.self, from: data) else { return ControlState() }
        return s
    }

    static func saveState(_ s: ControlState) {
        let url = stateURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(s) { try? data.write(to: url, options: .atomic) }
    }

    // MARK: Menu bar

    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        let activity = model.controlling ? (model.decision?.activity ?? .onBattery) : .onBattery
        button.image = BatteryIcon.image(soc: model.info.soc, glyph: model.controlling ? activity.glyph : "exclamationmark")
        let showPct = defaults.object(forKey: BatteryPrefs.showPercent) as? Bool ?? true
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        button.attributedTitle = NSAttributedString(string: showPct ? "\(model.info.soc)%" : "", attributes: [.font: font])
        button.toolTip = statusLine
    }

    @objc private func togglePopover(_ sender: Any?) {
        if let popover, popover.isShown { popover.performClose(sender); return }
        guard let button = statusItem?.button else { return }
        let p = NSPopover()
        p.behavior = .transient
        p.contentViewController = NSHostingController(rootView: BatteryPopoverView(module: self))
        popover = p
        tick()
        p.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        // Active window: tinted glass and controls look (and respond) as active from the first click.
        NSApp.activate(ignoringOtherApps: true)
        p.contentViewController?.view.window?.makeKey()
    }

    func openSettings() {
        popover?.performClose(nil)
        SettingsWindow.shared.show(module: id)
    }
}

/// Menu bar battery: outline + fill proportional to the charge, plus a small state glyph. Template image.
enum BatteryIcon {
    static func image(soc: Int, glyph: String?) -> NSImage {
        let bodyW: CGFloat = 20, h: CGFloat = 16, glyphW: CGFloat = glyph == nil ? 0 : 11
        let img = NSImage(size: NSSize(width: bodyW + 3 + glyphW, height: h), flipped: false) { _ in
            let body = NSRect(x: 0.5, y: 3.5, width: bodyW - 1, height: 9)
            let outline = NSBezierPath(roundedRect: body, xRadius: 2.5, yRadius: 2.5)
            outline.lineWidth = 1
            NSColor.black.withAlphaComponent(0.55).setStroke()
            outline.stroke()
            let nub = NSBezierPath(roundedRect: NSRect(x: bodyW + 0.5, y: 6, width: 1.5, height: 4), xRadius: 0.75, yRadius: 0.75)
            NSColor.black.withAlphaComponent(0.55).setFill()
            nub.fill()
            let level = CGFloat(min(max(soc, 0), 100)) / 100
            let fill = NSRect(x: 2, y: 5, width: max(1.5, (bodyW - 4) * level), height: 6)
            NSColor.black.setFill()
            NSBezierPath(roundedRect: fill, xRadius: 1.2, yRadius: 1.2).fill()
            if let glyph, let sym = NSImage(systemSymbolName: glyph, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 9, weight: .bold)) {
                let s = sym.size
                sym.draw(in: NSRect(x: bodyW + 3 + (glyphW - s.width) / 2, y: (h - s.height) / 2, width: s.width, height: s.height))
            }
            return true
        }
        img.isTemplate = true
        return img
    }
}
