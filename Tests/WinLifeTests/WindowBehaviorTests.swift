import Testing
import Foundation
@testable import WinLife

private func quit(count: Int? = 0, had: Bool = true, id: String? = "com.foo.app", excluded: [String] = [],
                  hidden: Bool = false, own: String? = "app.winlife.WinLife", menuBar: Bool = false) -> Bool {
    TrueCloseLogic.shouldQuit(windowCount: count, hadStandardWindow: had, bundleID: id, excluded: excluded,
                              isHidden: hidden, ownBundleID: own, hasMenuBarPresence: menuBar)
}

@Test func staysForMenuBarApps() { #expect(!quit(menuBar: true)) }
@Test func quitsAppsWithoutMenuBarPresence() { #expect(quit(menuBar: false)) }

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

// Off-screen window on a Space: another desktop only when no display shows that Space.
@Test func hiddenWindowOnVisibleSpaceIsNotOtherSpace() { #expect(!WindowSpaces.isOnOtherSpace(windowSpaces: [5], visible: [5, 137])) }
@Test func windowOnUnshownSpaceIsOtherSpace() { #expect(WindowSpaces.isOnOtherSpace(windowSpaces: [9], visible: [5, 137])) }
@Test func windowOnNoSpaceIsNotOtherSpace() { #expect(!WindowSpaces.isOnOtherSpace(windowSpaces: [], visible: [5])) }
@Test func unknownVisibleSpacesKeepsOldBehavior() { #expect(WindowSpaces.isOnOtherSpace(windowSpaces: [5], visible: [])) }
