import Testing
import Foundation
@testable import WinLife

private func cal() -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}

private func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int = 0) -> Date {
    cal().date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: s))!
}

@Test func durationEndDate() {
    let now = date(2026, 1, 1, 10, 0)
    #expect(SessionPlanner.endDate(for: .duration(15 * 60), from: now, calendar: cal()) == date(2026, 1, 1, 10, 15))
    #expect(SessionPlanner.endDate(for: .duration(8 * 3600), from: now, calendar: cal()) == date(2026, 1, 1, 18, 0))
    #expect(SessionPlanner.endDate(for: .indefinite, from: now, calendar: cal()) == nil)
    #expect(SessionPlanner.endDate(for: .whileRunning(bundleID: "a", name: "A"), from: now, calendar: cal()) == nil)
}

@Test func untilTimeToday() {
    let now = date(2026, 1, 1, 10, 0)
    #expect(SessionPlanner.endDate(for: .untilTime(hour: 17, minute: 30), from: now, calendar: cal()) == date(2026, 1, 1, 17, 30))
}

@Test func untilTimeCrossesMidnight() {
    let now = date(2026, 1, 1, 23, 30)
    #expect(SessionPlanner.endDate(for: .untilTime(hour: 1, minute: 15), from: now, calendar: cal()) == date(2026, 1, 2, 1, 15))
    // Same minute as now: already reached, so tomorrow.
    #expect(SessionPlanner.endDate(for: .untilTime(hour: 23, minute: 30), from: now, calendar: cal()) == date(2026, 1, 2, 23, 30))
}

@Test func presetLabels() {
    #expect(SessionPlanner.shortLabel(300) == "5 min")
    #expect(SessionPlanner.shortLabel(3600) == "1 h")
    #expect(SessionPlanner.shortLabel(9000) == "2 h 30 min")
}

@Test func remainingFormatting() {
    #expect(RemainingFormat.string(0) == "0:00")
    #expect(RemainingFormat.string(-5) == "0:00")
    #expect(RemainingFormat.string(0.2) == "0:01")
    #expect(RemainingFormat.string(59) == "0:59")
    #expect(RemainingFormat.string(247) == "4:07")
    #expect(RemainingFormat.string(3600) == "1:00:00")
    #expect(RemainingFormat.string(3903) == "1:05:03")
}

@Test func stateTransitions() {
    var s = CaffeinateState()
    let t0 = date(2026, 1, 1, 10, 0)
    #expect(!s.isActive)
    let stoppedEmpty = s.stop()
    #expect(!stoppedEmpty)
    s.start(.duration(60), now: t0, calendar: cal())
    #expect(s.isActive)
    #expect(s.session?.remaining(at: t0.addingTimeInterval(20)) == 40)
    let r1 = s.evaluate(now: t0.addingTimeInterval(59), isAppRunning: { _ in true })
    #expect(r1 == nil)
    let r2 = s.evaluate(now: t0.addingTimeInterval(60), isAppRunning: { _ in true })
    #expect(r2 == .expired)
    #expect(!s.isActive)
    s.start(.indefinite, now: t0)
    let r3 = s.evaluate(now: t0.addingTimeInterval(1_000_000), isAppRunning: { _ in false })
    #expect(r3 == nil)
    let stopped = s.stop()
    #expect(stopped)
    #expect(!s.isActive)
}

@Test func whileRunningEndsWhenAppQuits() {
    var s = CaffeinateState()
    let t0 = date(2026, 1, 1, 10, 0)
    s.start(.whileRunning(bundleID: "com.x", name: "X"), now: t0)
    let a = s.evaluate(now: t0, isAppRunning: { $0 == "com.x" })
    #expect(a == nil)
    let b = s.evaluate(now: t0, isAppRunning: { _ in false })
    #expect(b == .appQuit)
    #expect(!s.isActive)
}

@Test func startReplacesSession() {
    var s = CaffeinateState()
    let t0 = date(2026, 1, 1, 10, 0)
    s.start(.duration(60), now: t0)
    s.start(.indefinite, now: t0)
    #expect(s.session?.endDate == nil)
}

private let ac = PowerSnapshot(onAC: true, batteryPercent: 90)
private let battery = PowerSnapshot(onAC: false, batteryPercent: 90)
private let low = PowerSnapshot(onAC: false, batteryPercent: 20)
private let all = TriggerSettings(onACStarts: true, batteryStops: true, batteryThreshold: 20)
private func session(_ source: SessionSource) -> Session {
    Session(kind: .indefinite, startedAt: Date(), endDate: nil, source: source)
}

@Test func acConnectStartsSession() {
    #expect(TriggerLogic.decide(previous: battery, current: ac, settings: all, session: nil) == .start)
    // First reading after launch while plugged in.
    #expect(TriggerLogic.decide(previous: nil, current: ac, settings: all, session: nil) == .start)
    // Already on AC, battery percent changed: nothing.
    #expect(TriggerLogic.decide(previous: ac, current: ac, settings: all, session: nil) == .none)
    // A session already runs: leave it alone.
    #expect(TriggerLogic.decide(previous: battery, current: ac, settings: all, session: session(.manual)) == .none)
}

@Test func acDisconnectStopsOnlyItsOwnSession() {
    #expect(TriggerLogic.decide(previous: ac, current: battery, settings: all, session: session(.acTrigger)) == .stop(.acUnplugged))
    #expect(TriggerLogic.decide(previous: ac, current: battery, settings: all, session: session(.manual)) == .none)
    #expect(TriggerLogic.decide(previous: ac, current: battery, settings: all, session: nil) == .none)
}

@Test func triggersRespectSettings() {
    let off = TriggerSettings(onACStarts: false, batteryStops: false, batteryThreshold: 20)
    #expect(TriggerLogic.decide(previous: battery, current: ac, settings: off, session: nil) == .none)
    #expect(TriggerLogic.decide(previous: battery, current: low, settings: off, session: session(.manual)) == .none)
}

@Test func batteryThreshold() {
    #expect(TriggerLogic.decide(previous: battery, current: low, settings: all, session: session(.manual)) == .stop(.batteryLow))
    #expect(TriggerLogic.decide(previous: battery, current: PowerSnapshot(onAC: false, batteryPercent: 21), settings: all,
                                session: session(.manual)) == .none)
    // Only on battery.
    #expect(TriggerLogic.decide(previous: ac, current: PowerSnapshot(onAC: true, batteryPercent: 10), settings: all,
                                session: session(.manual)) == .none)
    // No session, nothing to stop.
    #expect(TriggerLogic.decide(previous: battery, current: low, settings: all, session: nil) == .none)
    // No battery at all.
    #expect(TriggerLogic.decide(previous: nil, current: PowerSnapshot(onAC: false, batteryPercent: nil), settings: all,
                                session: session(.manual)) == .none)
}
