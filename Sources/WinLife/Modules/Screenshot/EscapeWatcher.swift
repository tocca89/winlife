import AppKit

/// Watches for Esc (and optionally Return) while a capture UI is on screen, whether or not WinLife is the
/// active app. The capture panels are non-activating, so they don't always get keyboard focus: a local monitor
/// handles keys when they do (and swallows them), a global monitor when another app keeps the focus
/// (global key monitors need Accessibility, which the screenshot flows already use).
final class EscapeWatcher {
    private var monitors: [Any] = []

    func start(onEscape: @escaping () -> Void, onReturn: (() -> Void)? = nil) {
        stop()
        let handle: (NSEvent) -> Bool = { e in
            switch Int(e.keyCode) {
            case 53: onEscape(); return true
            case 36, 76: if let onReturn { onReturn(); return true }; return false
            default: return false
            }
        }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { e in handle(e) ? nil : e }) {
            monitors.append(m)
        }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { e in _ = handle(e) }) {
            monitors.append(m)
        }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
    }
}
