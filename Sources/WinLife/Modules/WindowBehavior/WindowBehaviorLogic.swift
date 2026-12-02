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
    /// - hasMenuBarPresence: the app has a menu bar icon or a visible floating panel. Menu bar apps (screen recorders,
    ///   clipboard managers…) keep running with no windows on purpose, so closing their last window must not quit them.
    static func shouldQuit(windowCount: Int?, hadStandardWindow: Bool, bundleID: String?, excluded: [String],
                           isHidden: Bool, isTerminated: Bool = false, ownBundleID: String? = nil,
                           hasMenuBarPresence: Bool = false) -> Bool {
        guard let windowCount, windowCount == 0 else { return false }
        guard hadStandardWindow, !isHidden, !isTerminated, !hasMenuBarPresence else { return false }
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
