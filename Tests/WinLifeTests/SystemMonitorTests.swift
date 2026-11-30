import Testing
import Foundation
@testable import WinLife

@Test func cpuDeltaPercent() {
    let a = CPUTicks(user: 100, system: 50, idle: 800, nice: 0)
    let b = CPUTicks(user: 130, system: 70, idle: 900, nice: 0)
    let u = CPUUsage.between(a, b)
    #expect(abs(u.user - 20) < 0.001)
    #expect(abs(u.system - 13.3333) < 0.01)
    #expect(abs(u.total - 33.3333) < 0.01)
}

@Test func cpuDeltaEdgeCases() {
    let a = CPUTicks(user: 10, system: 10, idle: 10, nice: 0)
    #expect(CPUUsage.between(a, a) == .zero)
    #expect(CPUUsage.between(CPUTicks(user: 20, system: 0, idle: 0, nice: 0), a) == .zero)
}

@Test func memoryMath() {
    let m = MemoryUsage.from(active: 100, wired: 50, compressed: 50, pageSize: 16384, total: 16384 * 400)
    #expect(m.used == 200 * 16384)
    #expect(m.percent == 50)
    #expect(MemoryUsage(used: 1, total: 0).percent == 0)
}

@Test func ringBufferKeepsLast() {
    var r = RingBuffer<Int>(capacity: 3)
    for i in 1...5 { r.append(i) }
    #expect(r.items == [3, 4, 5])
}

@Test func formatting() {
    #expect(MonitorFormat.percent(12.4) == "12%")
    #expect(MonitorFormat.temperature(nil) == "—")
    #expect(MonitorFormat.temperature(48.4) == "48°")
    #expect(MonitorFormat.gigabytes(8 * 1_073_741_824) == "8.0 GB")
    #expect(MonitorFormat.statusText(cpu: 12, ram: 61, temp: 48, showCPU: true, showRAM: true, showTemp: true) == "CPU 12% RAM 61% 48°")
    #expect(MonitorFormat.statusText(cpu: 12, ram: 61, temp: nil, showCPU: false, showRAM: true, showTemp: true) == "RAM 61% —")
    #expect(MonitorFormat.statusText(cpu: 1, ram: 1, temp: 1, showCPU: false, showRAM: false, showTemp: false) == "—")
}

@Test func processParsing() {
    let out = """
      PID  %CPU COMM
      123  45.2 Google Chrome Helper
       45   3.0 WindowServer
        1   0.0 launchd
    """
    let rows = ProcessRow.parse(out, limit: 2)
    #expect(rows.count == 2)
    #expect(rows[0].name == "Google Chrome Helper")
    #expect(rows[0].cpu == 45.2)
    #expect(rows[1].pid == 45)
}

@Test func samplerReturnsPlausibleValues() {
    #expect(SystemSampler.cpuTicks() != nil)
    let m = SystemSampler.memory()
    #expect(m != nil && m!.used > 0 && m!.used <= m!.total)
}
