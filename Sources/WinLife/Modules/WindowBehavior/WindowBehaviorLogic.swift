import Foundation

/// Pure decisions for True Close, kept free of AppKit/AX so they can be unit-tested.
nonisolated enum TrueCloseLogic {
    /// Apps the user expects to keep running with no windows. Finder is added by `shouldQuit` regardless of this list.
    static let defaultExcluded = [
        "com.apple.finder", "com.apple.Music", "com.apple.mail", "com.apple.MobileSMS", "com.apple.iCal",
    ]
    /// Never quit, whatever the user's list says.
    static let alwaysExcluded: Set<String> = ["com.apple.finder"]

    /// - windowCount: windows the app has right now (minimized ones included); nil if Accessibility didn't answer.
    /// - hadStandardWindow: the app had at least one AXStandardWindow during this session (so a panel closed at launch doesn't count).
    static func shouldQuit(windowCount: Int?, hadStandardWindow: Bool, bundleID: String?, excluded: [String],
                           isHidden: Bool, isTerminated: Bool = false, ownBundleID: String? = nil) -> Bool {
        guard let windowCount, windowCount == 0 else { return false }
        guard hadStandardWindow, !isHidden, !isTerminated else { return false }
        if let bundleID {
            if alwaysExcluded.contains(bundleID) || excluded.contains(bundleID) { return false }
            if let ownBundleID, bundleID == ownBundleID { return false }
        }
        return true
    }

    static func parse(_ raw: String) -> [String] {
        raw.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

/// True Minimize: remembers the Dock's previous "minimize-to-application" value so stop() can put it back.
nonisolated enum TrueMinimizeLogic {
    /// Stored as a string: "true", "false" or "unset" (the key didn't exist).
    static func encode(_ v: Bool?) -> String { v.map { $0 ? "true" : "false" } ?? "unset" }
    static func decode(_ s: String) -> Bool? { s == "true" ? true : s == "false" ? false : nil }

    struct StartPlan: Equatable {
        /// Value to save under `trueMinimize.previous`; nil = leave what is already stored.
        var storePrevious: String?
        /// Whether to write `true` (and restart the Dock).
        var write: Bool
    }

    static func planStart(current: Bool?, storedPrevious: String?) -> StartPlan {
        if current == true { return StartPlan(storePrevious: nil, write: false) }
        // Keep an older stored value (left by a run that never reached stop()): it is the user's real original.
        return StartPlan(storePrevious: storedPrevious == nil ? encode(current) : nil, write: true)
    }

    enum StopAction: Equatable { case none, set(Bool), remove }

    /// `none` when nothing was stored or the Dock already has the original value (no needless restart).
    static func planStop(current: Bool?, storedPrevious: String?) -> StopAction {
        guard let storedPrevious else { return .none }
        let original = decode(storedPrevious)
        if current == original { return .none }
        if let original { return .set(original) }
        return .remove
    }
}
