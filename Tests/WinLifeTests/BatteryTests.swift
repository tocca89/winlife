import Testing
import Foundation
@testable import WinLife
import WinLifeBatteryCore

// MARK: - Engine helpers

private func run(_ s: BatterySettings, soc: Int, plugged: Bool = true, temp: Double? = 30, lid: Bool = false,
                 sleeping: Bool = false, now: Date = Date(timeIntervalSince1970: 1_000_000),
                 _ st: inout ControlState) -> ChargeDecision {
    BatteryEngine.decide(s, BatteryInput(soc: soc, pluggedIn: plugged, temperature: temp, lidClosed: lid,
                                         sleeping: sleeping, now: now), &st)
}

@Test func chargesBelowLimitAndStopsAtLimit() {
    var s = BatterySettings(); s.limit = 80; s.sailing = false
    var st = ControlState()
    let a = run(s, soc: 70, &st)
    #expect(a.chargingAllowed && a.adapterEnabled && a.activity == .charging)
    let b = run(s, soc: 80, &st)
    #expect(!b.chargingAllowed && b.activity == .holding && st.holding)
    // Without sailing it resumes 1 % below the limit.
    #expect(!run(s, soc: 80, &st).chargingAllowed)
    #expect(run(s, soc: 79, &st).chargingAllowed)
}

@Test func sailingHysteresis() {
    var s = BatterySettings(); s.limit = 80; s.sailing = true; s.sailingDelta = 5
    var st = ControlState()
    _ = run(s, soc: 81, &st)
    #expect(st.holding)
    let drift = run(s, soc: 77, &st)
    #expect(!drift.chargingAllowed && drift.activity == .sailing)
    #expect(!run(s, soc: 76, &st).chargingAllowed)
    let resume = run(s, soc: 75, &st)
    #expect(resume.chargingAllowed && resume.activity == .charging && !st.holding)
    // Climbing back from 75 keeps charging until the limit.
    #expect(run(s, soc: 78, &st).chargingAllowed)
    #expect(!run(s, soc: 80, &st).chargingAllowed)
}

@Test func limit100MeansNoLimit() {
    var s = BatterySettings(); s.limit = 100
    var st = ControlState(holding: true)
    let d = run(s, soc: 100, &st)
    #expect(d.chargingAllowed && d.activity == .full && !st.holding)
}

@Test func heatProtectionPausesAndResumesWithHysteresis() {
    var s = BatterySettings(); s.limit = 90; s.heatProtection = true; s.heatThreshold = 35
    var st = ControlState()
    #expect(run(s, soc: 50, temp: 34, &st).chargingAllowed)
    let hot = run(s, soc: 50, temp: 35.2, &st)
    #expect(!hot.chargingAllowed && hot.activity == .heatPaused && st.heatPaused)
    #expect(!run(s, soc: 50, temp: 33.5, &st).chargingAllowed)   // within hysteresis
    #expect(run(s, soc: 50, temp: 33, &st).chargingAllowed)      // threshold - 2
    // Turning the feature off clears the pause.
    _ = run(s, soc: 50, temp: 40, &st)
    s.heatProtection = false
    #expect(run(s, soc: 50, temp: 40, &st).chargingAllowed)
}

@Test func dischargeToLimitWhilePlugged() {
    var s = BatterySettings(); s.limit = 60; s.discharge = true
    var st = ControlState()
    let d = run(s, soc: 75, &st)
    #expect(!d.adapterEnabled && !d.chargingAllowed && d.activity == .discharging && d.led == .off)
    let atLimit = run(s, soc: 60, &st)
    #expect(atLimit.adapterEnabled && !atLimit.chargingAllowed && atLimit.activity == .holding)
}

@Test func dischargeStopsOnSleepAndLidClose() {
    var s = BatterySettings(); s.limit = 60; s.discharge = true
    var st = ControlState()
    #expect(run(s, soc: 75, sleeping: true, &st).adapterEnabled)
    #expect(run(s, soc: 75, lid: true, &st).adapterEnabled)
    // Still inhibited during sleep: no overcharge.
    #expect(!run(s, soc: 75, sleeping: true, &st).chargingAllowed)
}

@Test func unpluggedNeverDisconnectsAdapterAndLEDIsSystem() {
    var s = BatterySettings(); s.limit = 60; s.discharge = true
    var st = ControlState()
    let d = run(s, soc: 90, plugged: false, &st)
    #expect(d.adapterEnabled && d.activity == .onBattery && d.led == .system)
}

@Test func topUpLiftsLimitUntilFull() {
    var s = BatterySettings(); s.limit = 80
    var st = ControlState(topUp: true)
    let d = run(s, soc: 85, &st)
    #expect(d.chargingAllowed && d.activity == .topUp && d.led == .orange)
    let full = run(s, soc: 100, &st)
    #expect(!st.topUp && !full.chargingAllowed && full.activity == .holding && full.led == .green)
}

@Test func topUpRespectsHeatProtection() {
    var s = BatterySettings(); s.heatProtection = true; s.heatThreshold = 35
    var st = ControlState(topUp: true)
    #expect(!run(s, soc: 85, temp: 40, &st).chargingAllowed)
}

@Test func calibrationRunsAllPhases() {
    var s = BatterySettings(); s.limit = 80
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    var st = ControlState(calibration: .dischargeTo15)
    let d1 = run(s, soc: 50, now: t0, &st)
    #expect(!d1.adapterEnabled && !d1.chargingAllowed && d1.activity == .calibrating(.dischargeTo15))
    let d2 = run(s, soc: 15, now: t0, &st)
    #expect(st.calibration == .chargeTo100 && d2.chargingAllowed && d2.adapterEnabled)
    #expect(run(s, soc: 99, now: t0, &st).chargingAllowed)
    _ = run(s, soc: 100, now: t0, &st)
    #expect(st.calibration == .hold(until: t0.addingTimeInterval(3600)))
    #expect(run(s, soc: 100, now: t0.addingTimeInterval(1800), &st).chargingAllowed)
    let d5 = run(s, soc: 100, now: t0.addingTimeInterval(3600), &st)
    #expect(st.calibration == .dischargeToLimit && !d5.adapterEnabled)
    let done = run(s, soc: 80, now: t0.addingTimeInterval(9000), &st)
    #expect(st.calibration == nil && done.adapterEnabled && done.activity == .holding)
}

@Test func calibrationDischargePausesDuringSleep() {
    var st = ControlState(calibration: .dischargeTo15)
    let d = run(BatterySettings(), soc: 50, sleeping: true, &st)
    #expect(d.adapterEnabled && !d.chargingAllowed && st.calibration == .dischargeTo15)
}

@Test func settingsAreClamped() {
    var s = BatterySettings(); s.limit = 5; s.sailingDelta = 99; s.heatThreshold = 90
    let c = s.clamped()
    #expect(c.limit == 20 && c.sailingDelta == 20 && c.heatThreshold == 50)
}

@Test func ledFollowsState() {
    var s = BatterySettings(); s.limit = 80
    var st = ControlState()
    #expect(run(s, soc: 50, &st).led == .orange)
    #expect(run(s, soc: 80, &st).led == .green)
    s.magSafeLED = false
    #expect(run(s, soc: 80, &st).led == .system)
}

@Test func nativeLimitMapping() {
    let steps = [80, 85, 90, 95, 100]
    #expect(BatteryEngine.nativeLimit(chargingAllowed: true, soc: 50, target: 80, steps: steps) == 80)
    #expect(BatteryEngine.nativeLimit(chargingAllowed: true, soc: 50, target: 83, steps: steps) == 85)
    #expect(BatteryEngine.nativeLimit(chargingAllowed: true, soc: 50, target: 100, steps: steps) == 100)
    // Above the limit: macOS gets the user's limit step itself (shows 80, like AlDente).
    #expect(BatteryEngine.nativeLimit(chargingAllowed: false, soc: 89, target: 80, steps: steps) == 80)
    // Pause below the limit (heat, Sailing): highest step not above the charge.
    #expect(BatteryEngine.nativeLimit(chargingAllowed: false, soc: 89, target: 100, steps: steps) == 85)
    // A pause below every step can't be enforced: the charge is still capped at the limit's step.
    #expect(BatteryEngine.nativeLimit(chargingAllowed: false, soc: 70, target: 60, steps: steps) == 80)
    #expect(BatteryEngine.nativeLimit(chargingAllowed: false, soc: 78, target: 80, steps: steps) == 80)
    #expect(BatteryEngine.nativeLimit(chargingAllowed: true, soc: 70, target: 60, steps: []) == 100)
}

@Test func conflictDetection() {
    #expect(ConflictDetector.conflicts(runningBundleIDs: ["com.apple.finder", "com.apphousekitchen.aldente-pro"], cliRunning: [])
            == ["AlDente Pro"])
    let ps = ["/usr/local/bin/bclm write 80", "/bin/bash /usr/local/bin/battery maintain_synchronous 80", "/usr/bin/battery status"]
    #expect(ConflictDetector.cliTools(psLines: ps) == ["battery CLI", "bclm"])
    #expect(ConflictDetector.cliTools(psLines: ["/usr/libexec/PowerUIAgent", "/bin/zsh"]).isEmpty)
}

@Test func batteryInfoParsing() {
    let p: [String: Any] = ["BatteryInstalled": true, "CurrentCapacity": 89, "MaxCapacity": 100, "ExternalConnected": true,
                            "IsCharging": false, "CycleCount": 53, "AppleRawMaxCapacity": 5537, "DesignCapacity": 5760,
                            "AdapterDetails": ["Watts": 17]]
    let b = BatteryInfo.parse(battery: p)
    #expect(b.soc == 89 && b.pluggedIn && !b.isCharging && b.cycleCount == 53 && b.maxCapacityPercent == 96 && b.adapterWatts == 17)
}

// MARK: - SMC encoding

@Test func fourCC() {
    #expect(FourCC.code("CHTE") == 0x4348_5445)
    #expect(FourCC.string(0x7569_3820) == "ui8 ")
    #expect(FourCC.code("CHT") == nil)
    #expect(FourCC.code("CHTEX") == nil)
    #expect(FourCC.code("CH\u{1}E") == nil)
}

@Test func smcValueDecoding() {
    #expect(SMCValue(key: "BUIC", type: "ui8 ", bytes: [0x59]).number() == 89)
    #expect(SMCValue(key: "B0CT", type: "ui16", bytes: [0x35, 0x00]).number(littleEndian: true) == 53)
    #expect(SMCValue(key: "B0CT", type: "ui16", bytes: [0x00, 0x35]).number(littleEndian: false) == 53)
    #expect(SMCValue(key: "CHBI", type: "ui32", bytes: [1, 0, 0, 0]).number(littleEndian: true) == 1)
    let t = SMCValue(key: "TB0T", type: "flt ", bytes: [0x30, 0x33, 0x05, 0x42]).number(littleEndian: true)
    #expect(abs((t ?? 0) - 33.3) < 0.01)
    #expect(SMCValue(key: "TB0T", type: "sp78", bytes: [0x21, 0x80]).number() == 33.5)
    #expect(SMCValue(key: "AC-W", type: "si8 ", bytes: [0xff]).number() == -1)
    #expect(SMCValue(key: "CHIL", type: "flag", bytes: [0x01]).number() == 1)
    #expect(SMCValue(key: "CHIE", type: "hex_", bytes: [0x08]).number() == nil)
    #expect(SMCValue(key: "CHIE", type: "hex_", bytes: [0x08]).hex == "08")
    #expect(SMCValue(key: "X", type: "ui16", bytes: [1]).number() == nil)   // size mismatch
}

@Test func smcParamLayout() {
    let r = SMCParam.request(op: .writeBytes, key: FourCC.code("CHIE")!, dataSize: 1,
                             dataType: FourCC.code("hex_")!, bytes: [0x08])
    #expect(r.count == 80)
    #expect(SMCParam.u32(r, SMCParam.keyOffset) == FourCC.code("CHIE"))
    #expect(SMCParam.u32(r, SMCParam.dataSizeOffset) == 1)
    #expect(SMCParam.u32(r, SMCParam.dataTypeOffset) == FourCC.code("hex_"))
    #expect(r[SMCParam.data8Offset] == 6)
    #expect(r[SMCParam.bytesOffset] == 0x08)
}

@Test func chargingKeySelection() {
    #expect(ChargeControl.chargingWrites(enabled: false, available: ["CHTE", "CH0B"]) == [.init("CHTE", [1, 0, 0, 0])])
    #expect(ChargeControl.chargingWrites(enabled: true, available: ["CHTE"]) == [.init("CHTE", [0, 0, 0, 0])])
    #expect(ChargeControl.chargingWrites(enabled: false, available: ["CH0B", "CH0C"]) == [.init("CH0B", [2]), .init("CH0C", [2])])
    #expect(ChargeControl.chargingWrites(enabled: true, available: ["CH0B", "CH0C"]) == [.init("CH0B", [0]), .init("CH0C", [0])])
    // This M4 / macOS 27 Mac: neither inhibit key.
    #expect(ChargeControl.chargingWrites(enabled: false, available: ["CHIE", "ACLC", "CHLT"]) == nil)
}

@Test func adapterKeySelection() {
    #expect(ChargeControl.adapterWrites(enabled: false, available: ["CHIE", "CH0J"]) == [.init("CHIE", [8])])
    #expect(ChargeControl.adapterWrites(enabled: true, available: ["CHIE"]) == [.init("CHIE", [0])])
    #expect(ChargeControl.adapterWrites(enabled: false, available: ["CH0J", "CH0I"]) == [.init("CH0J", [1])])
    #expect(ChargeControl.adapterWrites(enabled: false, available: ["CH0I"]) == [.init("CH0I", [1])])
    #expect(ChargeControl.adapterWrites(enabled: false, available: []) == nil)
    #expect(ChargeControl.ledWrite(.green, available: ["ACLC"]) == .init("ACLC", [3]))
    #expect(ChargeControl.ledWrite(.green, available: []) == nil)
    #expect(ChargeControl.chargingEnabled(from: SMCValue(key: "CHTE", type: "ui32", bytes: [0, 0, 0, 0])) == true)
    #expect(ChargeControl.chargingEnabled(from: SMCValue(key: "CHTE", type: "ui32", bytes: [1, 0, 0, 0])) == false)
}

// MARK: - Helper validation

@Test func helperValidation() {
    #expect(HelperValidation.ledMode(3) == .green)
    #expect(HelperValidation.ledMode(2) == nil)
    #expect(HelperValidation.ledMode(255) == nil)
    #expect(HelperValidation.diagnosticKey("TB0T") == "TB0T")
    #expect(HelperValidation.diagnosticKey("TB0") == nil)
    #expect(HelperValidation.isValidTeamID("ABCDE12345"))
    #expect(!HelperValidation.isValidTeamID("abcde12345"))
    #expect(!HelperValidation.isValidTeamID("ABCDE1234"))
    #expect(HelperValidation.requirement(identifier: "app.winlife.WinLife", teamID: "ABCDE12345")
            == "anchor apple generic and identifier \"app.winlife.WinLife\" and certificate leaf[subject.OU] = \"ABCDE12345\"")
    // Requirement-language injection is refused.
    #expect(HelperValidation.requirement(identifier: "x\" or anchor apple", teamID: "ABCDE12345") == nil)
    #expect(HelperValidation.requirement(identifier: "app.winlife.WinLife", teamID: "ABCDE\"1234") == nil)
}

/// Read-only check against the real AppleSMC (skipped where there is none, e.g. a VM).
@Test func smcReadsLive() throws {
    guard let smc = SMCConnection() else { return }
    let count = try smc.read("#KEY")
    #expect((count.number() ?? 0) > 100)
    #expect(smc.keyInfo("ZZZZ") == nil)
    #expect(throws: SMCError.invalidKey("TOOLONG")) { try smc.read("TOOLONG") }
}
