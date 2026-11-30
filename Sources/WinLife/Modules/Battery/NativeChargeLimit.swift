import Foundation
import ObjectiveC

// PRIVATE API ISOLATION: the only file of the Battery module that uses an undocumented framework.
// macOS 26+ has a native "Charge Limit" (System Settings › Battery, 80–100 %), implemented by
// PowerUIAgent → powerd → SMC key CHLT. On firmware without the CHTE/CH0B inhibit keys (e.g. M4 on
// macOS 27) this is the only way to stop charging, and AlDente uses it too ("useTahoeNativeLimit").
// The client class is PowerUISmartChargeClient in /System/Library/PrivateFrameworks/PowerUI.framework;
// it is looked up at runtime and every selector is checked with `responds(to:)`, so a missing class or
// method only disables the native backend.

nonisolated struct NativeLimitStatus: Equatable, Sendable {
    var supported: Bool
    var enabled: Bool
    var limit: Int
    var steps: [Int]
}

/// All calls are synchronous XPC round-trips to PowerUIAgent, so they run on a private serial queue.
/// The Objective-C client object is created and used only on that queue, which is why the reference
/// may be shared (`@unchecked Sendable`).
nonisolated final class NativeChargeLimit: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.winlife.battery.powerui")
    private var client: NSObject?
    private var loaded = false

    private typealias BoolGetter = @convention(c) (AnyObject, Selector) -> Bool
    private typealias U8WithError = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSError?>?) -> UInt8
    private typealias U64WithError = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSError?>?) -> UInt64
    private typealias ObjWithError = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSError?>?) -> AnyObject?
    private typealias BoolWithError = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSError?>?) -> Bool
    private typealias SetU8WithError = @convention(c) (AnyObject, Selector, UInt8, UnsafeMutablePointer<NSError?>?) -> Bool

    private func loadOnQueue() -> NSObject? {
        if loaded { return client }
        loaded = true
        guard dlopen("/System/Library/PrivateFrameworks/PowerUI.framework/PowerUI", RTLD_NOW) != nil,
              let cls = NSClassFromString("PowerUISmartChargeClient") as? NSObject.Type else { return nil }
        let initSel = NSSelectorFromString("initWithClientName:")
        guard cls.instancesRespond(to: initSel),
              let raw = cls.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() as? NSObject,
              let obj = raw.perform(initSel, with: "WinLife")?.takeUnretainedValue() as? NSObject
        else { return nil }
        client = obj
        return obj
    }

    private func fn<T>(_ obj: NSObject, _ name: String, as: T.Type) -> (T, Selector)? {
        let sel = NSSelectorFromString(name)
        guard obj.responds(to: sel) else { return nil }
        return (unsafeBitCast(obj.method(for: sel), to: T.self), sel)
    }

    private func statusOnQueue() -> NativeLimitStatus? {
        guard let c = loadOnQueue(), let (supported, s1) = fn(c, "isMCLSupported", as: BoolGetter.self) else { return nil }
        guard supported(c, s1) else { return NativeLimitStatus(supported: false, enabled: false, limit: 100, steps: []) }
        var err: NSError?
        let limit = fn(c, "getMCLLimitWithError:", as: U8WithError.self).map { $0.0(c, $0.1, &err) } ?? 100
        let enabled = fn(c, "isMCLCurrentlyEnabled:", as: U64WithError.self).map { $0.0(c, $0.1, &err) != 0 } ?? false
        let steps = (fn(c, "availableChargeLimitsWithError:", as: ObjWithError.self).flatMap { $0.0(c, $0.1, &err) } as? [NSNumber])?
            .map(\.intValue) ?? [80, 85, 90, 95, 100]
        return NativeLimitStatus(supported: true, enabled: enabled, limit: Int(limit), steps: steps)
    }

    /// Current state, delivered on the main actor (nil = framework unavailable).
    func status(_ done: @escaping @MainActor @Sendable (NativeLimitStatus?) -> Void) {
        queue.async { [self] in
            let s = statusOnQueue()
            DispatchQueue.main.async { done(s) }
        }
    }

    /// Sets the native limit and makes sure it is enabled. Completion gets nil or an error message.
    func setLimit(_ value: Int, _ done: @escaping @MainActor @Sendable (String?) -> Void) {
        queue.async { [self] in
            let e = setOnQueue(value)
            DispatchQueue.main.async { done(e) }
        }
    }

    private func setOnQueue(_ value: Int) -> String? {
        guard (1...100).contains(value) else { return "invalid limit" }
        guard let c = loadOnQueue(), let (set, sel) = fn(c, "setMCLLimit:error:", as: SetU8WithError.self) else {
            return L("Limite di macOS non disponibile")
        }
        var err: NSError?
        guard set(c, sel, UInt8(value), &err) else { return err?.localizedDescription ?? "setMCLLimit failed" }
        var enabledErr: NSError?
        let enabled = fn(c, "isMCLCurrentlyEnabled:", as: U64WithError.self).map { $0.0(c, $0.1, &enabledErr) != 0 } ?? true
        if !enabled, let (enable, s2) = fn(c, "enableMCL:", as: BoolWithError.self) {
            var e2: NSError?
            if !enable(c, s2, &e2) { return e2?.localizedDescription ?? "enableMCL failed" }
        }
        return nil
    }

    /// Turns the native limit off (used to restore the user's previous setting).
    func disable(_ done: @escaping @MainActor @Sendable (String?) -> Void) {
        queue.async { [self] in
            var e: String? = L("Limite di macOS non disponibile")
            if let c = loadOnQueue(), let (dis, sel) = fn(c, "disableMCL:", as: BoolWithError.self) {
                var err: NSError?
                e = dis(c, sel, &err) ? nil : (err?.localizedDescription ?? "disableMCL failed")
            }
            DispatchQueue.main.async { done(e) }
        }
    }
}
