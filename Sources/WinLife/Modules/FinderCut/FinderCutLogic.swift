import Foundation

/// Keys the Finder cut/paste tap cares about.
nonisolated enum CutKey: Equatable { case cmdX, cmdC, cmdV, esc, other }

nonisolated enum CutKeyMap {
    static let keyX = 7, keyC = 8, keyV = 9, keyEsc = 53

    static func classify(keyCode: Int, command: Bool, option: Bool, shift: Bool, control: Bool) -> CutKey {
        if keyCode == keyEsc, !command, !option, !shift, !control { return .esc }
        guard command, !option, !shift, !control else { return .other }
        switch keyCode {
        case keyX: return .cmdX
        case keyC: return .cmdC
        case keyV: return .cmdV
        default: return .other
        }
    }
}

/// What the event tap should do with a key press.
nonisolated enum CutAction: Equatable {
    /// Let the event through untouched.
    case passthrough
    /// Swallow ⌘X, post ⌘C, then call `copyFinished`.
    case copyForCut
    /// Swallow ⌘V, post ⌥⌘V.
    case moveHere
}

/// The cut/paste state machine. Pure: the tap feeds it keys, frontmost/focus facts and the pasteboard changeCount.
nonisolated struct FinderCutMachine: Equatable {
    /// changeCount of the pasteboard after our ⌘C; non-nil while a cut is pending.
    private(set) var pendingChangeCount: Int?
    /// changeCount before our synthetic ⌘C, while we wait to see whether the copy happened.
    private(set) var awaitingCopyFrom: Int?

    var isPending: Bool { pendingChangeCount != nil }

    mutating func handle(_ key: CutKey, finderFrontmost: Bool, textFieldFocused: Bool, pasteboardChangeCount: Int) -> CutAction {
        guard finderFrontmost else { return .passthrough }
        switch key {
        case .esc:
            clear()
            return .passthrough
        case .cmdC:
            if !textFieldFocused { clear() }
            return .passthrough
        case .cmdX:
            if textFieldFocused { return .passthrough }
            clear()
            awaitingCopyFrom = pasteboardChangeCount
            return .copyForCut
        case .cmdV:
            if textFieldFocused { return .passthrough }
            guard let pending = pendingChangeCount else { return .passthrough }
            clear()
            return pending == pasteboardChangeCount ? .moveHere : .passthrough
        case .other:
            return .passthrough
        }
    }

    /// Call shortly after `copyForCut`: the cut becomes pending only if the pasteboard actually changed (something was selected).
    /// Returns true when pending.
    @discardableResult
    mutating func copyFinished(pasteboardChangeCount: Int) -> Bool {
        defer { awaitingCopyFrom = nil }
        guard let before = awaitingCopyFrom, pasteboardChangeCount != before else { return false }
        pendingChangeCount = pasteboardChangeCount
        return true
    }

    mutating func clear() {
        pendingChangeCount = nil
        awaitingCopyFrom = nil
    }

    /// AX roles where ⌘X/⌘V mean text editing (renaming, search field).
    static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"]
    static func isTextRole(_ role: String?) -> Bool { role.map(textRoles.contains) ?? false }
}
