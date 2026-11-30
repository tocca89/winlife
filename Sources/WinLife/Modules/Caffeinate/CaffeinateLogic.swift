import Foundation

// Pure logic for the Caffeinate module: no AppKit, no IOKit. Everything here is nonisolated and unit-tested.

/// What a session waits for.
nonisolated enum SessionKind: Equatable, Sendable {
    case indefinite
    case duration(TimeInterval)
    /// Next occurrence of this wall-clock time (today, or tomorrow if already past).
    case untilTime(hour: Int, minute: Int)
    /// Ends when the app quits.
    case whileRunning(bundleID: String, name: String)
}

/// Who started a session: triggers only end sessions they started themselves.
nonisolated enum SessionSource: Equatable, Sendable {
    case manual, acTrigger, launchTrigger
}

nonisolated enum EndReason: Equatable, Sendable {
    case manual, expired, appQuit, batteryLow, acUnplugged, moduleStopped
}

nonisolated struct Session: Equatable, Sendable {
    var kind: SessionKind
    var startedAt: Date
    /// nil for indefinite and while-an-app-runs sessions.
    var endDate: Date?
    var source: SessionSource

    func remaining(at now: Date) -> TimeInterval? { endDate.map { max(0, $0.timeIntervalSince(now)) } }
}

nonisolated enum SessionPlanner {
    static func endDate(for kind: SessionKind, from now: Date, calendar: Calendar = .current) -> Date? {
        switch kind {
        case .indefinite, .whileRunning: return nil
        case .duration(let s): return now.addingTimeInterval(max(0, s))
        case .untilTime(let h, let m):
            return calendar.nextDate(after: now, matching: DateComponents(hour: h, minute: m, second: 0),
                                     matchingPolicy: .nextTime)
        }
    }

    static let presets: [TimeInterval] = [5 * 60, 15 * 60, 30 * 60, 3600, 2 * 3600, 4 * 3600, 8 * 3600]

    /// "5 min", "1 h", "2 h 30 min".
    static func shortLabel(_ seconds: TimeInterval) -> String {
        let total = Int(seconds / 60)
        let h = total / 60, m = total % 60
        if h == 0 { return "\(m) min" }
        return m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }
}

nonisolated enum RemainingFormat {
    /// "4:07" under an hour, "1:05:03" from an hour up. Rounds up so the last second shows "0:01".
    static func string(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded(.up)))
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }
}

/// Current session (or none) and its transitions.
nonisolated struct CaffeinateState: Equatable, Sendable {
    private(set) var session: Session?
    var isActive: Bool { session != nil }

    /// Starts (or replaces) the session. Returns false when the kind yields no valid end (never for valid input).
    @discardableResult
    mutating func start(_ kind: SessionKind, now: Date, source: SessionSource = .manual, calendar: Calendar = .current) -> Bool {
        let end = SessionPlanner.endDate(for: kind, from: now, calendar: calendar)
        if case .untilTime = kind, end == nil { return false }
        session = Session(kind: kind, startedAt: now, endDate: end, source: source)
        return true
    }

    /// Ends the session; returns whether there was one.
    @discardableResult
    mutating func stop() -> Bool {
        defer { session = nil }
        return session != nil
    }

    /// Ends the session when its time is up or its app quit; returns why, or nil if it goes on.
    mutating func evaluate(now: Date, isAppRunning: (String) -> Bool) -> EndReason? {
        guard let s = session else { return nil }
        if let end = s.endDate, end <= now { session = nil; return .expired }
        if case .whileRunning(let bid, _) = s.kind, !isAppRunning(bid) { session = nil; return .appQuit }
        return nil
    }
}

// MARK: - Triggers

nonisolated struct PowerSnapshot: Equatable, Sendable {
    var onAC: Bool
    /// nil on Macs without a battery.
    var batteryPercent: Int?
}

nonisolated struct TriggerSettings: Equatable, Sendable {
    var onACStarts: Bool
    var batteryStops: Bool
    var batteryThreshold: Int
}

nonisolated enum TriggerAction: Equatable, Sendable {
    case none
    case start
    case stop(EndReason)
}

nonisolated enum TriggerLogic {
    /// Decides what a power-source change means. `previous` is nil for the first reading after launch.
    static func decide(previous: PowerSnapshot?, current: PowerSnapshot, settings: TriggerSettings,
                       session: Session?) -> TriggerAction {
        if settings.batteryStops, session != nil, !current.onAC,
           let pct = current.batteryPercent, pct <= settings.batteryThreshold {
            return .stop(.batteryLow)
        }
        if settings.onACStarts {
            if current.onAC, previous?.onAC != true, session == nil { return .start }
            if !current.onAC, previous?.onAC == true, session?.source == .acTrigger { return .stop(.acUnplugged) }
        }
        return .none
    }
}
