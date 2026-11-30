import AppKit
import Carbon
import SwiftUI

/// Key names for shortcut display, independent of the Shift state ("1" for ⇧1, not "!").
/// Main actor: the Text Input Sources API must be used on the main thread.
enum KeyNames {
    private static let special: [Int: String] = [
        kVK_Return: "↩", kVK_Tab: "⇥", kVK_Space: L("Spazio"), kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "⎋",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8",
        kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15",
        kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
        kVK_ANSI_Keypad0: "0", kVK_ANSI_Keypad1: "1", kVK_ANSI_Keypad2: "2", kVK_ANSI_Keypad3: "3", kVK_ANSI_Keypad4: "4",
        kVK_ANSI_Keypad5: "5", kVK_ANSI_Keypad6: "6", kVK_ANSI_Keypad7: "7", kVK_ANSI_Keypad8: "8", kVK_ANSI_Keypad9: "9",
    ]

    static func isFunctionKey(_ keyCode: Int) -> Bool {
        guard let s = special[keyCode] else { return false }
        return s.count > 1 && s.hasPrefix("F")
    }

    /// Label for a key code: special glyph, else the character the current layout produces without modifiers.
    static func label(for keyCode: Int, fallback: String = "?") -> String {
        if let s = special[keyCode] { return s }
        return translated(keyCode)?.uppercased() ?? fallback.uppercased()
    }

    private static func translated(_ keyCode: Int) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        var dead: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var len = 0
        let status = data.withUnsafeBytes { raw -> OSStatus in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return -1 }
            return UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, chars.count, &len, &chars)
        }
        guard status == noErr, len > 0 else { return nil }
        let s = String(utf16CodeUnits: chars, count: len).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }
}

/// "Record Shortcut" field: click, press a combination, × clears. Esc cancels recording, ⌫ clears.
/// A combination needs ⌘, ⌃ or ⌥ (function keys may be used alone).
struct ShortcutRecorder: NSViewRepresentable {
    var combo: KeyCombo?
    var onChange: (KeyCombo?) -> Void
    /// True while recording: owners can suspend their own hot keys so pressing them doesn't fire the action.
    var onRecordingChange: (Bool) -> Void = { _ in }

    func makeNSView(context: Context) -> ShortcutRecorderControl {
        let v = ShortcutRecorderControl()
        v.combo = combo
        v.onChange = onChange
        v.onRecordingChange = onRecordingChange
        return v
    }

    func updateNSView(_ v: ShortcutRecorderControl, context: Context) {
        v.combo = combo
        v.onChange = onChange
        v.onRecordingChange = onRecordingChange
    }
}

final class ShortcutRecorderControl: NSView {
    var combo: KeyCombo? { didSet { if combo != oldValue { needsDisplay = true } } }
    var onChange: (KeyCombo?) -> Void = { _ in }
    var onRecordingChange: (Bool) -> Void = { _ in }
    private var recording = false {
        didSet {
            guard recording != oldValue else { return }
            needsDisplay = true
            onRecordingChange(recording)
        }
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 150, height: 24) }
    override var acceptsFirstResponder: Bool { true }
    override var focusRingType: NSFocusRingType { get { .none } set {} }

    private var clearRect: CGRect { CGRect(x: bounds.maxX - 22, y: (bounds.height - 16) / 2, width: 16, height: 16) }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
        NSColor.controlBackgroundColor.setFill()
        path.fill()
        (recording ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
        path.lineWidth = recording ? 2 : 1
        path.stroke()

        let text: String
        let color: NSColor
        if recording { text = L("Premi i tasti…"); color = .secondaryLabelColor }
        else if let c = combo { text = c.display; color = .labelColor }
        else { text = L("Registra scorciatoia"); color = .tertiaryLabelColor }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: combo != nil && !recording ? .medium : .regular),
            .foregroundColor: color,
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(at: CGPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2),
                                withAttributes: attrs)

        if combo != nil, !recording,
           let x = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: L("Cancella")) {
            let cfg = NSImage.SymbolConfiguration(paletteColors: [.secondaryLabelColor])
            (x.withSymbolConfiguration(cfg) ?? x).draw(in: clearRect)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if combo != nil, !recording, clearRect.insetBy(dx: -3, dy: -3).contains(p) {
            onChange(nil)
            return
        }
        if recording { recording = false; return }
        window?.makeFirstResponder(self)
        recording = true
    }

    override func resignFirstResponder() -> Bool {
        recording = false
        return super.resignFirstResponder()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { recording = false }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording else { return super.performKeyEquivalent(with: event) }
        handle(event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard recording else { super.keyDown(with: event); return }
        handle(event)
    }

    private func handle(_ event: NSEvent) {
        let code = Int(event.keyCode)
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if mods.isEmpty, code == kVK_Escape { recording = false; return }
        if mods.isEmpty, code == kVK_Delete || code == kVK_ForwardDelete { recording = false; onChange(nil); return }
        let hasMain = !mods.intersection([.command, .control, .option]).isEmpty
        guard hasMain || KeyNames.isFunctionKey(code) else { NSSound.beep(); return }
        let label = KeyNames.label(for: code, fallback: event.charactersIgnoringModifiers ?? "?")
        recording = false
        window?.makeFirstResponder(nil)
        onChange(KeyCombo(code, mods, label))
    }
}
