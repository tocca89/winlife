import Foundation
import IOKit
import IOKit.ps
import WinLifeBatteryCore

/// Battery facts for the UI (all public IOKit / IOPS data plus SMC reads, no root needed).
nonisolated struct BatteryInfo: Equatable, Sendable {
    var present = false
    var soc = 0
    var pluggedIn = false
    var isCharging = false
    var cycleCount: Int?
    var maxCapacityPercent: Int?   // full-charge capacity vs design capacity
    var temperature: Double?
    var adapterWatts: Int?
    var lidClosed = false

    /// Parses the AppleSmartBattery registry properties (testable without hardware).
    static func parse(battery p: [String: Any]) -> BatteryInfo {
        var b = BatteryInfo()
        b.present = (p["BatteryInstalled"] as? Bool) ?? !p.isEmpty
        if let cur = p["CurrentCapacity"] as? Int, let max = p["MaxCapacity"] as? Int, max > 0 {
            // On Apple Silicon these are already percentages (MaxCapacity = 100).
            b.soc = max == 100 ? cur : Int((Double(cur) / Double(max) * 100).rounded())
        }
        b.pluggedIn = (p["ExternalConnected"] as? Bool) ?? false
        b.isCharging = (p["IsCharging"] as? Bool) ?? false
        b.cycleCount = p["CycleCount"] as? Int
        let full = p["AppleRawMaxCapacity"] as? Int ?? (p["BatteryData"] as? [String: Any])?["FullChargeCapacity"] as? Int
        let design = p["DesignCapacity"] as? Int ?? (p["BatteryData"] as? [String: Any])?["DesignCapacity"] as? Int
        if let full, let design, design > 0 { b.maxCapacityPercent = Int((Double(full) / Double(design) * 100).rounded()) }
        if let t = p["Temperature"] as? Int, t > 0 { b.temperature = Double(t) / 100 }
        if let a = p["AdapterDetails"] as? [String: Any], let w = a["Watts"] as? Int, w > 0 { b.adapterWatts = w }
        return b
    }
}

nonisolated enum BatteryReader {
    /// Reads everything. Fast (a few registry lookups and SMC reads): fine on the main thread every few seconds.
    static func read(smc: SMCConnection?) -> BatteryInfo {
        var info = BatteryInfo.parse(battery: registryProperties(service: "AppleSmartBattery") ?? [:])
        // IOPS gives the user-visible percentage (matches the menu bar) and power source.
        if let snap = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(snap)?.takeRetainedValue() as? [CFTypeRef] {
            for ps in list {
                guard let d = IOPSGetPowerSourceDescription(snap, ps)?.takeUnretainedValue() as? [String: Any],
                      d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
                info.present = true
                if let cur = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 {
                    info.soc = Int((Double(cur) / Double(max) * 100).rounded())
                }
                if let state = d[kIOPSPowerSourceStateKey] as? String { info.pluggedIn = state == kIOPSACPowerValue }
                if let c = d[kIOPSIsChargingKey] as? Bool { info.isCharging = c }
            }
        }
        if info.adapterWatts == nil, let a = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any],
           let w = a[kIOPSPowerAdapterWattsKey] as? Int, w > 0 {
            info.adapterWatts = w
        }
        // Battery temperature: SMC TB0T (Apple Silicon no longer publishes "Temperature" in the registry).
        if let t = smc?.value("TB0T")?.number(), t > 0, t < 100 { info.temperature = t }
        info.lidClosed = (registryProperties(service: "IOPMrootDomain", key: "AppleClamshellState") as? Bool) ?? false
        return info
    }

    private static func registryProperties(service: String) -> [String: Any]? {
        let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(service))
        guard s != 0 else { return nil }
        defer { IOObjectRelease(s) }
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(s, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS else { return nil }
        return props?.takeRetainedValue() as? [String: Any]
    }

    private static func registryProperties(service: String, key: String) -> Any? {
        let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(service))
        guard s != 0 else { return nil }
        defer { IOObjectRelease(s) }
        return IORegistryEntryCreateCFProperty(s, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
}

/// Calls `handler` on the main thread whenever the power source changes (plug / unplug / percentage).
final class PowerSourceObserver {
    private var source: CFRunLoopSource?
    private var token: NSObjectProtocol?
    private static let changed = Notification.Name("WinLifeBatteryPowerSourceChanged")

    init(_ handler: @escaping @MainActor () -> Void) {
        token = NotificationCenter.default.addMainObserver(forName: Self.changed) { _ in handler() }
        // The callback is a C function pointer (no captures): it only posts a notification on main.
        source = IOPSNotificationCreateRunLoopSource({ _ in
            DispatchQueue.main.async { NotificationCenter.default.post(name: PowerSourceObserver.changed, object: nil) }
        }, nil)?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode) }
    }

    func invalidate() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode) }
        source = nil
        if let token { NotificationCenter.default.removeObserver(token) }
        token = nil
    }
}
