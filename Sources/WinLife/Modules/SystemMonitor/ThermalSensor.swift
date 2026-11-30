import Foundation
import IOKit

// PRIVATE API ISOLATION: this is the only file in the module that touches undocumented symbols.
// Apple Silicon exposes no public temperature API; like Stats (exelban/Stats) we read the
// IOHIDEventSystemClient temperature services (usage page 0xff00, usage 5, event type 15).
// The symbols live in IOKit and are declared here by name. Every call is defensive: on any failure
// `read()` returns nil and the UI shows "—".

private typealias HIDClient = UnsafeMutableRawPointer
private typealias HIDService = UnsafeMutableRawPointer
private typealias HIDEvent = UnsafeMutableRawPointer

@_silgen_name("IOHIDEventSystemClientCreate")
private func _hidClientCreate(_ allocator: CFAllocator?) -> HIDClient?
@_silgen_name("IOHIDEventSystemClientSetMatching")
private func _hidClientSetMatching(_ client: HIDClient, _ matching: CFDictionary) -> Int32
@_silgen_name("IOHIDEventSystemClientCopyServices")
private func _hidClientCopyServices(_ client: HIDClient) -> Unmanaged<CFArray>?
@_silgen_name("IOHIDServiceClientCopyEvent")
private func _hidServiceCopyEvent(_ service: HIDService, _ type: Int64, _ options: Int32, _ timestamp: Int64) -> HIDEvent?
@_silgen_name("IOHIDServiceClientCopyProperty")
private func _hidServiceCopyProperty(_ service: HIDService, _ key: CFString) -> Unmanaged<CFTypeRef>?
@_silgen_name("IOHIDEventGetFloatValue")
private func _hidEventFloat(_ event: HIDEvent, _ field: Int32) -> Double

/// Reads SoC temperature sensors. Call from a single thread at a time (the module uses main; the
/// calls are fast). Not Sendable-shared: owned by the module on the main actor.
final class ThermalSensor {
    private var client: HIDClient?

    init() {
        guard let c = _hidClientCreate(kCFAllocatorDefault) else { return }
        let match: [String: Any] = ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5]
        _ = _hidClientSetMatching(c, match as CFDictionary)
        client = c
    }

    /// Average of the CPU-die sensors ("PMU tdie*"), falling back to every plausible sensor; nil if none.
    func read() -> Double? {
        guard let client, let arr = _hidClientCopyServices(client)?.takeRetainedValue() else { return nil }
        var die: [Double] = [], other: [Double] = []
        for i in 0..<CFArrayGetCount(arr) {
            guard let raw = CFArrayGetValueAtIndex(arr, i) else { continue }
            let service = UnsafeMutableRawPointer(mutating: raw)
            guard let ev = _hidServiceCopyEvent(service, 15, 0, 0) else { continue }
            defer { Unmanaged<AnyObject>.fromOpaque(ev).release() }
            let v = _hidEventFloat(ev, 15 << 16)
            guard v > 0, v < 130 else { continue }
            let name = _hidServiceCopyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String ?? ""
            if name.contains("tdie") { die.append(v) } else { other.append(v) }
        }
        let pick = die.isEmpty ? other : die
        guard !pick.isEmpty else { return nil }
        return pick.reduce(0, +) / Double(pick.count)
    }
}
