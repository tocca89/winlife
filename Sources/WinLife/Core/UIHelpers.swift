import AppKit
import SwiftUI

/// NSMenuItems that run a closure (no target/selector plumbing in every module).
enum MenuAction {
    private final class Target: NSObject {
        let handler: () -> Void
        init(_ handler: @escaping () -> Void) { self.handler = handler }
        @objc func fire() { handler() }
    }

    static func item(_ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = [],
                     _ handler: @escaping () -> Void) -> NSMenuItem {
        let target = Target(handler)
        let i = NSMenuItem(title: title, action: #selector(Target.fire), keyEquivalent: key)
        if !key.isEmpty { i.keyEquivalentModifierMask = modifiers }
        i.target = target
        i.representedObject = target // `target` is weak: this keeps the closure alive as long as the item
        return i
    }
}

enum WindowPresenter {
    /// Shows `existing` or a new titled, closable window hosting `view`, and brings WinLife to the front.
    static func present<V: View>(_ existing: NSWindow?, title: String, view: V,
                                 style: NSWindow.StyleMask = [.titled, .closable]) -> NSWindow {
        let w = existing ?? {
            let w = NSWindow(contentViewController: NSHostingController(rootView: view))
            w.styleMask = style
            w.isReleasedWhenClosed = false
            w.center()
            return w
        }()
        w.title = title
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        return w
    }
}
