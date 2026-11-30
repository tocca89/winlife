import Foundation
import Darwin

// Pure, testable logic for the System Monitor. Everything here is nonisolated value types.

/// Cumulative CPU ticks from `host_statistics(HOST_CPU_LOAD_INFO)`.
nonisolated struct CPUTicks: Equatable, Sendable {
    var user: UInt64
    var system: UInt64
    var idle: UInt64
    var nice: UInt64
}

nonisolated struct CPUUsage: Equatable, Sendable {
    /// All values are percentages 0...100.
    var user: Double
    var system: Double
    var total: Double { min(100, user + system) }
    static let zero = CPUUsage(user: 0, system: 0)

    /// Percent of non-idle time between two tick snapshots. Counter going backwards or no elapsed ticks gives zero.
    static func between(_ prev: CPUTicks, _ cur: CPUTicks) -> CPUUsage {
        guard cur.user >= prev.user, cur.system >= prev.system, cur.idle >= prev.idle, cur.nice >= prev.nice else { return .zero }
        let u = Double(cur.user - prev.user) + Double(cur.nice - prev.nice)
        let s = Double(cur.system - prev.system)
        let i = Double(cur.idle - prev.idle)
        let all = u + s + i
        guard all > 0 else { return .zero }
        return CPUUsage(user: u / all * 100, system: s / all * 100)
    }
}

nonisolated struct MemoryUsage: Equatable, Sendable {
    var used: UInt64
    var total: UInt64
    var percent: Double { total == 0 ? 0 : min(100, Double(used) / Double(total) * 100) }

    /// "Used" as Stats computes it: active + wired + compressed pages.
    static func from(active: UInt64, wired: UInt64, compressed: UInt64, pageSize: UInt64, total: UInt64) -> MemoryUsage {
        MemoryUsage(used: min(total, (active + wired + compressed) * pageSize), total: total)
    }
}

/// Fixed-capacity buffer keeping the most recent values.
nonisolated struct RingBuffer<T: Sendable>: Sendable {
    let capacity: Int
    private(set) var items: [T] = []
    init(capacity: Int) { self.capacity = max(1, capacity) }
    mutating func append(_ v: T) {
        items.append(v)
        if items.count > capacity { items.removeFirst(items.count - capacity) }
    }
}

nonisolated struct ProcessRow: Identifiable, Equatable, Sendable {
    let pid: Int
    let name: String
    let cpu: Double
    var id: Int { pid }

    /// Parses `ps -Aceo pid,pcpu,comm -r` output, keeping the first `limit` rows.
    static func parse(_ output: String, limit: Int) -> [ProcessRow] {
        var rows: [ProcessRow] = []
        for line in output.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count == 3, let pid = Int(parts[0]), let cpu = Double(parts[1].replacingOccurrences(of: ",", with: ".")) else { continue }
            rows.append(ProcessRow(pid: pid, name: String(parts[2]).trimmingCharacters(in: .whitespaces), cpu: cpu))
            if rows.count == limit { break }
        }
        return rows
    }
}

nonisolated enum MonitorFormat {
    static func percent(_ v: Double) -> String { "\(Int(v.rounded()))%" }
    static func gigabytes(_ bytes: UInt64) -> String { String(format: "%.1f GB", Double(bytes) / 1_073_741_824) }
    static func temperature(_ t: Double?) -> String { t.map { "\(Int($0.rounded()))°" } ?? "—" }

    /// Compact menu bar text, e.g. "CPU 12% RAM 61% 48°". Empty selection gives a placeholder.
    static func statusText(cpu: Double, ram: Double, temp: Double?, showCPU: Bool, showRAM: Bool, showTemp: Bool) -> String {
        var parts: [String] = []
        if showCPU { parts.append("CPU \(percent(cpu))") }
        if showRAM { parts.append("RAM \(percent(ram))") }
        if showTemp { parts.append(temperature(temp)) }
        return parts.isEmpty ? "—" : parts.joined(separator: " ")
    }
}

/// Raw system reads (cheap Mach calls).
nonisolated enum SystemSampler {
    /// Each `mach_host_self()` call adds a send right that is never released: get it once.
    private static let host = mach_host_self()

    static func cpuTicks() -> CPUTicks? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard r == KERN_SUCCESS else { return nil }
        // cpu_ticks is a C tuple (user, system, idle, nice).
        return CPUTicks(user: UInt64(info.cpu_ticks.0), system: UInt64(info.cpu_ticks.1),
                        idle: UInt64(info.cpu_ticks.2), nice: UInt64(info.cpu_ticks.3))
    }

    static func memory() -> MemoryUsage? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard r == KERN_SUCCESS else { return nil }
        let page = UInt64(sysconf(_SC_PAGESIZE))
        return .from(active: UInt64(stats.active_count), wired: UInt64(stats.wire_count),
                     compressed: UInt64(stats.compressor_page_count), pageSize: page,
                     total: ProcessInfo.processInfo.physicalMemory)
    }

    static func topProcesses(limit: Int) -> [ProcessRow] {
        guard let out = try? Shell.run("/bin/ps", ["-Aceo", "pid,pcpu,comm", "-r"]) else { return [] }
        return ProcessRow.parse(out, limit: limit)
    }
}
