import AppKit
import CoreGraphics

/// Active keyboard event tap (keyDown / keyUp / flagsChanged) on the main run loop. Carbon hot keys can't see a
/// modifier being released or swallow Tab only while ⌥ is held, so the switcher needs this. Requires
/// Accessibility. The handler runs on the main thread and returns true to swallow the event; it must be quick
/// (macOS disables a tap that keeps the event stream waiting, and we turn it back on when that happens).
final class KeyEventTap {
    typealias Handler = (KeyInput) -> Bool

    private let handler: Handler
    private var port: CFMachPort?
    private var source: CFRunLoopSource?

    init(handler: @escaping Handler) { self.handler = handler }

    var isRunning: Bool { port != nil }

    /// Installs the tap. False when macOS refuses it (Accessibility not granted).
    @discardableResult
    func start() -> Bool {
        guard port == nil else { return true }
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: KeyTapBridge.callback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            Log.write("event tap rifiutato (Accessibilità?)")
            return false
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        self.port = port
        self.source = source
        return true
    }

    /// Removes the tap and its run loop source. Idempotent.
    func stop() {
        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        port = nil
        source = nil
    }

    fileprivate func reenable() {
        Log.write("event tap disattivato da macOS: lo riattivo")
        if let port { CGEvent.tapEnable(tap: port, enable: true) }
    }

    fileprivate func receive(_ input: KeyInput) -> Bool { handler(input) }
}

/// The C callback. `nonisolated`: C function pointers can't carry actor isolation.
nonisolated enum KeyTapBridge {
    static let callback: CGEventTapCallBack = { _, type, event, refcon in
        guard let refcon else { return Unmanaged.passUnretained(event) }
        let disabled = type == .tapDisabledByTimeout || type == .tapDisabledByUserInput
        let kind: KeyInput.Kind? = switch type {
        case .keyDown: .down
        case .keyUp: .up
        case .flagsChanged: .flagsChanged
        default: nil
        }
        guard disabled || kind != nil else { return Unmanaged.passUnretained(event) }
        let input = kind.map {
            KeyInput(kind: $0, keyCode: Int(event.getIntegerValueField(.keyboardEventKeycode)), modifiers: ModifierSet(event.flags))
        }
        // The tap's run loop source is added to the main run loop (KeyEventTap.start), so this callback always
        // runs on the main thread.
        let address = UInt(bitPattern: refcon)
        let swallow = MainActor.assumeIsolated { () -> Bool in
            // `refcon` is the KeyEventTap, kept alive by its owner until `stop()` removes the tap.
            guard let raw = UnsafeMutableRawPointer(bitPattern: address) else { return false }
            let tap = Unmanaged<KeyEventTap>.fromOpaque(raw).takeUnretainedValue()
            if disabled { tap.reenable(); return false }
            guard let input else { return false }
            return tap.receive(input)
        }
        return swallow ? nil : Unmanaged.passUnretained(event)
    }
}
