import Testing
import Foundation
@testable import WinLife

private func quit(count: Int? = 0, had: Bool = true, id: String? = "com.foo.app", excluded: [String] = [],
                  hidden: Bool = false, own: String? = "app.winlife.WinLife") -> Bool {
    TrueCloseLogic.shouldQuit(windowCount: count, hadStandardWindow: had, bundleID: id, excluded: excluded,
                              isHidden: hidden, ownBundleID: own)
}

@Test func quitsWhenLastWindowGone() { #expect(quit()) }
@Test func staysWhenWindowsRemain() { #expect(!quit(count: 1)) }
@Test func staysWhenAXDidNotAnswer() { #expect(!quit(count: nil)) }
@Test func staysWithoutEverHavingStandardWindow() { #expect(!quit(had: false)) }
@Test func staysWhenExcluded() { #expect(!quit(id: "com.apple.Music", excluded: ["com.apple.Music"])) }
@Test func finderNeverQuitsEvenIfNotListed() { #expect(!quit(id: "com.apple.finder", excluded: [])) }
@Test func neverQuitsItself() { #expect(!quit(id: "app.winlife.WinLife")) }
@Test func staysWhenHidden() { #expect(!quit(hidden: true)) }
@Test func defaultsContainExpectedApps() {
    #expect(TrueCloseLogic.defaultExcluded.contains("com.apple.finder"))
    #expect(!TrueCloseLogic.defaultExcluded.contains("com.apple.Terminal"))
}
@Test func parsesExclusionList() { #expect(TrueCloseLogic.parse(" a \n\nb\n") == ["a", "b"]) }

@Test func minimizeStartFromUnsetStoresUnset() {
    #expect(TrueMinimizeLogic.planStart(current: nil, storedPrevious: nil) == .init(storePrevious: "unset", write: true))
}
@Test func minimizeStartFromFalseStoresFalse() {
    #expect(TrueMinimizeLogic.planStart(current: false, storedPrevious: nil) == .init(storePrevious: "false", write: true))
}
@Test func minimizeStartAlreadyOnChangesNothing() {
    #expect(TrueMinimizeLogic.planStart(current: true, storedPrevious: nil) == .init(storePrevious: nil, write: false))
}
@Test func minimizeStartKeepsOlderStoredValue() {
    #expect(TrueMinimizeLogic.planStart(current: false, storedPrevious: "false") == .init(storePrevious: nil, write: true))
    #expect(TrueMinimizeLogic.planStart(current: true, storedPrevious: "unset") == .init(storePrevious: nil, write: false))
}
@Test func minimizeStopRestores() {
    #expect(TrueMinimizeLogic.planStop(current: true, storedPrevious: "false") == .set(false))
    #expect(TrueMinimizeLogic.planStop(current: true, storedPrevious: "unset") == .remove)
    #expect(TrueMinimizeLogic.planStop(current: false, storedPrevious: "true") == .set(true))
}
@Test func minimizeStopSkipsWhenUnchangedOrNothingStored() {
    #expect(TrueMinimizeLogic.planStop(current: true, storedPrevious: nil) == .none)
    #expect(TrueMinimizeLogic.planStop(current: false, storedPrevious: "false") == .none)
    #expect(TrueMinimizeLogic.planStop(current: nil, storedPrevious: "unset") == .none)
}
