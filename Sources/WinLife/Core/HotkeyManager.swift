import AppKit
import Carbon

/// A global keyboard shortcut. Uses Carbon's RegisterEventHotKey: no permission needed,
/// and macOS refuses a combination another app already registered.
struct KeyCombo: Hashable, Codable, Sendable {
    var keyCode: UInt32
    var modifiers: NSEvent.ModifierFlags.RawValue
    /// Key label for display ("R", "V", "1", "Tab"…).
    var label: String

    init(_ keyCode: Int, _ modifiers: NSEvent.ModifierFlags, _ label: String) {
        self.keyCode = UInt32(keyCode)
        self.modifiers = modifiers.intersection([.control, .option, .shift, .command]).rawValue
        self.label = label
    }

    var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }

    /// "⌃⌥R": modifiers in Apple's canonical order.
    var display: String {
        var s = ""
        if flags.contains(.control) { s += "⌃" }
        if flags.contains(.option) { s += "⌥" }
        if flags.contains(.shift) { s += "⇧" }
        if flags.contains(.command) { s += "⌘" }
        return s + label
    }

    var carbonModifiers: UInt32 {
        var m = 0
        if flags.contains(.control) { m |= controlKey }
        if flags.contains(.option) { m |= optionKey }
        if flags.contains(.shift) { m |= shiftKey }
        if flags.contains(.command) { m |= cmdKey }
        return UInt32(m)
    }
}

/// Single owner of every global hot key in WinLife, so modules can't silently steal each other's shortcuts.
@Observable
final class HotkeyManager {
    static let shared = HotkeyManager()

    struct Binding {
        let id: String
        let owner: String
        let title: String
        let combo: KeyCombo
        let action: () -> Void
    }

    enum RegisterError: Error, Equatable {
        /// Another WinLife shortcut already uses this combination (its title).
        case usedInWinLife(String)
        /// Another app or macOS already owns it.
        case usedElsewhere
    }

    private(set) var bindings: [String: Binding] = [:]
    @ObservationIgnored private var refs: [String: EventHotKeyRef] = [:]
    @ObservationIgnored private var numericIDs: [UInt32: String] = [:]
    @ObservationIgnored private var nextID: UInt32 = 1
    @ObservationIgnored private var handlerInstalled = false

    /// Registers (or replaces) the shortcut `id`. `owner` is the module id, used by `unregisterAll(owner:)`.
    @discardableResult
    func register(id: String, owner: String, title: String, combo: KeyCombo, action: @escaping () -> Void) -> RegisterError? {
        unregister(id: id)
        if let other = bindings.values.first(where: { $0.combo == combo }) { return .usedInWinLife(other.title) }
        installHandlerIfNeeded()
        let n = nextID
        nextID += 1
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(combo.keyCode, combo.carbonModifiers, EventHotKeyID(signature: Self.signature, id: n),
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else {
            Log.write("hot key \(combo.display) per \(id) rifiutata (\(status))")
            return .usedElsewhere
        }
        refs[id] = ref
        numericIDs[n] = id
        bindings[id] = Binding(id: id, owner: owner, title: title, combo: combo, action: action)
        return nil
    }

    func unregister(id: String) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
        bindings.removeValue(forKey: id)
        numericIDs = numericIDs.filter { $0.value != id }
    }

    func unregisterAll(owner: String) {
        for b in bindings.values where b.owner == owner { unregister(id: b.id) }
    }

    fileprivate func fire(_ n: UInt32) {
        guard let id = numericIDs[n], let b = bindings[id] else { return }
        b.action()
    }

    private static let signature = OSType(0x5749_4E4C) // "WINL"

    private func installHandlerIfNeeded() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let n = hk.id
            DispatchQueue.main.async { HotkeyManager.shared.fire(n) }
            return noErr
        }, 1, &spec, nil, nil)
    }
}
