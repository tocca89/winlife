import Foundation
import WinLifeBatteryCore

// Pure charging logic of the Battery module (AlDente's features): no IOKit, no UI, unit-tested.

/// User settings, clamped to valid ranges.
nonisolated struct BatterySettings: Equatable, Sendable {
    var limit = 80                 // 20...100 (100 = no limit)
    var sailing = true
    var sailingDelta = 5           // 1...20
    var heatProtection = false
    var heatThreshold = 35.0       // °C, 25...50
    var discharge = false
    var magSafeLED = true

    static let limitRange = 20...100
    static let deltaRange = 1...20
    static let heatRange = 25.0...50.0
    /// Heat protection resumes charging this many °C below the threshold.
    static let heatHysteresis = 2.0

    func clamped() -> BatterySettings {
        var s = self
        s.limit = min(max(limit, Self.limitRange.lowerBound), Self.limitRange.upperBound)
        s.sailingDelta = min(max(sailingDelta, Self.deltaRange.lowerBound), Self.deltaRange.upperBound)
        s.heatThreshold = min(max(heatThreshold, Self.heatRange.lowerBound), Self.heatRange.upperBound)
        return s
    }

    /// Charging resumes at or below this level after the limit was reached.
    var resumeLevel: Int { sailing ? limit - sailingDelta : limit - 1 }
}

/// What the engine sees on each tick.
nonisolated struct BatteryInput: Equatable, Sendable {
    var soc: Int                   // 0...100
    var pluggedIn: Bool
    var temperature: Double?       // °C
    var lidClosed = false
    var sleeping = false
    var now = Date()
}

/// Calibration (AlDente): discharge to 15 % → charge to 100 % → hold 1 h → discharge back to the limit.
nonisolated enum CalibrationPhase: Codable, Equatable, Sendable {
    case dischargeTo15
    case chargeTo100
    case hold(until: Date)
    case dischargeToLimit

    static let lowLevel = 15
    static let holdDuration: TimeInterval = 3600
}

/// Engine memory between ticks (persisted, so calibration and top-up survive a relaunch).
nonisolated struct ControlState: Codable, Equatable, Sendable {
    /// The limit was reached and charging stays inhibited until `resumeLevel` (Sailing Mode).
    var holding = false
    var heatPaused = false
    var topUp = false
    var calibration: CalibrationPhase?
}

nonisolated enum BatteryActivity: Equatable, Sendable {
    case onBattery
    case charging
    case full
    case holding          // at/above the limit, charging inhibited
    case sailing          // below the limit, drifting down to the resume level
    case heatPaused
    case discharging      // adapter disconnected while plugged in
    case topUp
    case calibrating(CalibrationPhase)

    var title: String {
        switch self {
        case .onBattery: L("A batteria")
        case .charging: L("In carica")
        case .full: L("Carica completa")
        case .holding: L("In pausa al limite")
        case .sailing: L("Sailing: in attesa di ricaricare")
        case .heatPaused: L("In pausa: batteria calda")
        case .discharging: L("Scarica fino al limite")
        case .topUp: L("Carica al 100 %")
        case .calibrating(let p):
            switch p {
            case .dischargeTo15: L("Calibrazione: scarica al 15 %")
            case .chargeTo100: L("Calibrazione: carica al 100 %")
            case .hold: L("Calibrazione: mantiene il 100 %")
            case .dischargeToLimit: L("Calibrazione: scarica fino al limite")
            }
        }
    }

    /// Small glyph next to the menu bar battery.
    var glyph: String? {
        switch self {
        case .onBattery: nil
        case .charging, .topUp: "bolt.fill"
        case .full, .holding, .sailing: "pause.fill"
        case .heatPaused: "thermometer.medium"
        case .discharging: "arrow.down"
        case .calibrating(let p):
            switch p {
            case .dischargeTo15, .dischargeToLimit: "arrow.down"
            case .chargeTo100: "bolt.fill"
            case .hold: "pause.fill"
            }
        }
    }
}

/// What the hardware should do.
nonisolated struct ChargeDecision: Equatable, Sendable {
    var chargingAllowed: Bool
    var adapterEnabled: Bool
    var led: MagSafeLED
    var activity: BatteryActivity
}

nonisolated enum BatteryEngine {
    /// One control step. Mutates `state` (holding / heat / top-up / calibration progress).
    static func decide(_ settingsIn: BatterySettings, _ i: BatteryInput, _ state: inout ControlState) -> ChargeDecision {
        let s = settingsIn.clamped()
        let soc = min(max(i.soc, 0), 100)
        // The adapter may only be disconnected while someone is watching: plugged in, awake, lid open.
        let canDisconnect = i.pluggedIn && !i.sleeping && !i.lidClosed

        // Heat protection with hysteresis.
        if s.heatProtection, let t = i.temperature {
            if t >= s.heatThreshold { state.heatPaused = true }
            else if t <= s.heatThreshold - BatterySettings.heatHysteresis { state.heatPaused = false }
        } else {
            state.heatPaused = false
        }

        if state.topUp, soc >= 100 { state.topUp = false }

        var allowed: Bool
        var adapter = true
        var activity: BatteryActivity

        if let phase = state.calibration {
            let next = advance(phase, soc: soc, limit: s.limit, now: i.now)
            state.calibration = next
            if let next {
                state.holding = false
                state.topUp = false
                switch next {
                case .dischargeTo15, .dischargeToLimit:
                    allowed = false
                    adapter = !canDisconnect
                case .chargeTo100, .hold:
                    allowed = true
                }
                activity = .calibrating(next)
                return finish(s, i, state, allowed: allowed, adapter: adapter, activity: activity, soc: soc)
            }
            // Calibration just ended: continue with normal limiting below.
        }

        if state.topUp {
            state.holding = false
            allowed = true
            activity = .topUp
        } else {
            if s.limit >= 100 {
                state.holding = false
            } else if soc >= s.limit {
                state.holding = true
            } else if soc <= s.resumeLevel {
                state.holding = false
            }
            allowed = !state.holding
            if s.discharge, s.limit < 100, canDisconnect, soc > s.limit {
                adapter = false
                allowed = false
                activity = .discharging
            } else if !allowed {
                activity = soc >= s.limit ? .holding : .sailing
            } else {
                activity = soc >= 100 ? .full : .charging
            }
        }
        return finish(s, i, state, allowed: allowed, adapter: adapter, activity: activity, soc: soc)
    }

    private static func finish(_ s: BatterySettings, _ i: BatteryInput, _ state: ControlState,
                               allowed allowedIn: Bool, adapter: Bool, activity activityIn: BatteryActivity,
                               soc: Int) -> ChargeDecision {
        var allowed = allowedIn
        var activity = activityIn
        if state.heatPaused, allowed {
            allowed = false
            if adapter { activity = .heatPaused }
        }
        if !i.pluggedIn {
            if case .calibrating = activity {} else { activity = .onBattery }
        }
        let led: MagSafeLED
        if !s.magSafeLED || !i.pluggedIn { led = .system }
        else if !adapter { led = .off }
        else if allowed && soc < 100 { led = .orange }
        else { led = .green }
        return ChargeDecision(chargingAllowed: allowed, adapterEnabled: adapter || !i.pluggedIn, led: led, activity: activity)
    }

    /// Next calibration phase (nil = finished).
    static func advance(_ phase: CalibrationPhase, soc: Int, limit: Int, now: Date) -> CalibrationPhase? {
        switch phase {
        case .dischargeTo15:
            return soc <= CalibrationPhase.lowLevel ? .chargeTo100 : phase
        case .chargeTo100:
            return soc >= 100 ? .hold(until: now.addingTimeInterval(CalibrationPhase.holdDuration)) : phase
        case .hold(let until):
            return now >= until ? (soc <= limit ? nil : .dischargeToLimit) : phase
        case .dischargeToLimit:
            return soc <= limit ? nil : phase
        }
    }

    /// Native macOS charge limit (PowerUI "manual charge limit", 80–100 % in fixed steps) used as the
    /// charging switch when the SMC has no inhibit key.
    /// - allow: the smallest step at or above `target` (the limit, or 100 for top-up / calibration), so macOS
    ///   itself stops exactly at the limit when it is a step;
    /// - inhibit: the limit's own step when the charge is already at or above it (macOS then shows and keeps
    ///   the user's limit, like AlDente), otherwise the highest step not above the current charge (pauses below
    ///   the limit: Sailing, heat).
    /// nil when inhibiting is impossible natively (charge below every step).
    static func nativeLimit(chargingAllowed: Bool, soc: Int, target: Int, steps: [Int]) -> Int? {
        let valid = steps.filter { (1...100).contains($0) }.sorted()
        guard let top = valid.last else { return chargingAllowed ? 100 : nil }
        let targetStep = valid.first { $0 >= target } ?? top
        if chargingAllowed { return targetStep }
        if targetStep <= soc { return targetStep }
        // A pause below every step can't be enforced natively: still cap the charge at the limit's step
        // (macOS's own 5 % hysteresis then keeps the battery between limit − 5 and limit).
        return valid.last { $0 <= soc } ?? targetStep
    }
}

/// Other charge limiters that would fight with WinLife.
nonisolated enum ConflictDetector {
    static let bundleIDs: [String: String] = [
        "com.apphousekitchen.aldente-pro": "AlDente Pro",
        "com.apphousekitchen.aldente": "AlDente",
        "com.davidwernhart.AlDente": "AlDente",
        "me.mhaeuser.BatteryToolkit": "Battery Toolkit",
    ]

    /// Names of the conflicting apps among the running bundle IDs (sorted, unique).
    static func conflicts(runningBundleIDs: [String], cliRunning: [String]) -> [String] {
        Array(Set(runningBundleIDs.compactMap { bundleIDs[$0] } + cliRunning)).sorted()
    }

    /// Recognizes the `battery` CLI's maintain loop and `bclm` in `ps -axo command` output lines.
    static func cliTools(psLines: [String]) -> [String] {
        var found: Set<String> = []
        for line in psLines {
            let parts = line.split(separator: " ").map(String.init)
            guard let exe = parts.first else { continue }
            let name = (exe as NSString).lastPathComponent
            if name == "bclm" { found.insert("bclm") }
            if name == "battery" || (parts.count > 1 && (parts[1] as NSString).lastPathComponent == "battery") {
                if parts.contains("maintain") || parts.contains("maintain_synchronous") { found.insert("battery CLI") }
            }
        }
        return found.sorted()
    }
}
