import Carbon
import CoreGraphics
import Foundation

// Pure keyboard / selection logic of the switcher, independent of the event tap and the UI (unit-tested).

/// Modifier keys, independent of CGEventFlags / NSEvent.ModifierFlags.
nonisolated struct ModifierSet: OptionSet, Sendable, Hashable {
    let rawValue: Int
    static let control = ModifierSet(rawValue: 1)
    static let option = ModifierSet(rawValue: 2)
    static let shift = ModifierSet(rawValue: 4)
    static let command = ModifierSet(rawValue: 8)

    init(rawValue: Int) { self.rawValue = rawValue }

    init(_ flags: CGEventFlags) {
        var m: ModifierSet = []
        if flags.contains(.maskControl) { m.insert(.control) }
        if flags.contains(.maskAlternate) { m.insert(.option) }
        if flags.contains(.maskShift) { m.insert(.shift) }
        if flags.contains(.maskCommand) { m.insert(.command) }
        self = m
    }

    var symbols: String {
        var s = ""
        if contains(.control) { s += "⌃" }
        if contains(.option) { s += "⌥" }
        if contains(.shift) { s += "⇧" }
        if contains(.command) { s += "⌘" }
        return s
    }
}

/// One keyboard event as the tap sees it.
nonisolated struct KeyInput: Sendable, Equatable {
    enum Kind: Sendable { case down, up, flagsChanged }
    var kind: Kind
    var keyCode: Int
    var modifiers: ModifierSet
}

/// The shortcut that opens the switcher: hold `hold`, press `keyCode`.
nonisolated enum SwitcherShortcut: String, CaseIterable, Sendable, Identifiable {
    case optionTab, controlTab, optionGrave

    var id: String { rawValue }

    var hold: ModifierSet {
        switch self {
        case .optionTab, .optionGrave: .option
        case .controlTab: .control
        }
    }

    var keyCode: Int {
        switch self {
        case .optionTab, .controlTab: kVK_Tab
        case .optionGrave: kVK_ANSI_Grave
        }
    }

    var display: String {
        switch self {
        case .optionTab: "⌥Tab"
        case .controlTab: "⌃Tab"
        case .optionGrave: "⌥`"
        }
    }
}

nonisolated enum SwitcherDirection: Sendable, Equatable { case left, right, up, down }

/// What the switcher should do in response to a key.
nonisolated enum SwitcherCommand: Sendable, Equatable {
    case open(reverse: Bool)
    case step(Int)
    case arrow(SwitcherDirection)
    /// Hold modifier released: switch to the selection.
    case confirm
    case cancel
    case closeWindow
    case minimizeWindow
    case quitApp
    case hideApp
}

/// Decides, for every key event, whether the switcher swallows it and what it means.
/// While the switcher is open every key press is swallowed (so nothing leaks into the frontmost app);
/// modifier changes always pass through.
nonisolated struct SwitcherKeyMachine: Sendable {
    private(set) var isActive = false
    /// Keys whose keyDown was swallowed: their keyUp is swallowed too, even after the switcher closed (a quick
    /// tap usually releases ⌥ before Tab), so apps never see an unmatched key release.
    private var swallowedDowns: Set<Int> = []

    mutating func reset() { isActive = false }

    /// - Returns: `consume` true to swallow the event, and the command to run (if any).
    mutating func handle(_ e: KeyInput, shortcut: SwitcherShortcut) -> (consume: Bool, command: SwitcherCommand?) {
        if e.kind == .up, swallowedDowns.remove(e.keyCode) != nil { return (true, nil) }
        let result = decide(e, shortcut: shortcut)
        if e.kind == .down {
            // A key passed through again: forget a stale entry whose keyUp we never saw.
            if result.consume { swallowedDowns.insert(e.keyCode) } else { swallowedDowns.remove(e.keyCode) }
        }
        return result
    }

    private mutating func decide(_ e: KeyInput, shortcut: SwitcherShortcut) -> (consume: Bool, command: SwitcherCommand?) {
        let holdDown = e.modifiers.isSuperset(of: shortcut.hold)
        if !isActive {
            guard e.kind == .down, e.keyCode == shortcut.keyCode, holdDown,
                  e.modifiers.subtracting(shortcut.hold.union(.shift)).isEmpty else { return (false, nil) }
            isActive = true
            return (true, .open(reverse: e.modifiers.contains(.shift)))
        }
        switch e.kind {
        case .flagsChanged:
            if !holdDown { isActive = false; return (false, .confirm) }
            return (false, nil)
        case .up:
            return (true, nil)
        case .down:
            // The modifier was released without us seeing it (tap briefly disabled): treat as release.
            if !holdDown { isActive = false; return (false, .confirm) }
            switch e.keyCode {
            case shortcut.keyCode: return (true, .step(e.modifiers.contains(.shift) ? -1 : 1))
            case kVK_LeftArrow: return (true, .arrow(.left))
            case kVK_RightArrow: return (true, .arrow(.right))
            case kVK_UpArrow: return (true, .arrow(.up))
            case kVK_DownArrow: return (true, .arrow(.down))
            case kVK_Escape: isActive = false; return (true, .cancel)
            case kVK_Return, kVK_ANSI_KeypadEnter, kVK_Space: isActive = false; return (true, .confirm)
            case kVK_ANSI_W: return (true, .closeWindow)
            case kVK_ANSI_M: return (true, .minimizeWindow)
            case kVK_ANSI_Q: return (true, .quitApp)
            case kVK_ANSI_H: return (true, .hideApp)
            default: return (true, nil)
            }
        }
    }
}

nonisolated enum SwitcherSelection {
    /// Moves by `delta` with wrap-around (Tab past the last item goes back to the first).
    static func step(_ index: Int, by delta: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return ((index + delta) % count + count) % count
    }

    /// Selection when the switcher opens: the previous window (index 1) when the first item is the window that
    /// already has focus, else the first; the last one when opened with ⇧.
    static func initial(count: Int, firstIsFocused: Bool, reverse: Bool) -> Int {
        guard count > 0 else { return 0 }
        if reverse { return count - 1 }
        return firstIsFocused && count > 1 ? 1 : 0
    }

    /// Arrow-key movement in a row-major grid with `columns` columns. Left/right wrap through the whole list;
    /// up/down move one row and wrap to the same column at the other end (or the nearest existing cell).
    static func move(_ index: Int, _ direction: SwitcherDirection, columns: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let cols = max(1, columns)
        switch direction {
        case .left: return step(index, by: -1, count: count)
        case .right: return step(index, by: 1, count: count)
        case .down:
            let t = index + cols
            if t < count { return t }
            return index % cols // first row, same column
        case .up:
            let t = index - cols
            if t >= 0 { return t }
            let col = index % cols
            var last = ((count - 1) / cols) * cols + col
            if last >= count { last -= cols }
            return max(0, last)
        }
    }
}

nonisolated enum SwitcherTiming {
    /// Releasing the modifier sooner than this after opening switches straight to the previous window, without
    /// ever showing the panel (like AltTab's default).
    static let quickTapDelay: TimeInterval = 0.15

    /// Whether the panel should be on screen `now`, for a switcher opened at `openedAt` and still active.
    static func shouldShowPanel(openedAt: TimeInterval, now: TimeInterval, delay: TimeInterval = quickTapDelay) -> Bool {
        now - openedAt >= delay
    }

    /// Whether a release at `releasedAt` counts as a quick tap.
    static func isQuickTap(openedAt: TimeInterval, releasedAt: TimeInterval, delay: TimeInterval = quickTapDelay) -> Bool {
        !shouldShowPanel(openedAt: openedAt, now: releasedAt, delay: delay)
    }
}
