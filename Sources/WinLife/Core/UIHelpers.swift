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

// MARK: - Menu bar icons

extension NSStatusBar {
    /// A menu bar icon with its own stable autosave name, so each WinLife icon can be ⌘-dragged on its own and
    /// macOS remembers where it was put. Without a name, macOS saves positions as "Item-0", "Item-1"… in creation
    /// order, and modules start (or get toggled) in varying order, so icons swapped places after a relaunch.
    static func winLifeItem(_ id: String, length: CGFloat) -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: length)
        item.autosaveName = "WinLife." + id
        winLifeItems.setObject(item, forKey: id as NSString)
        return item
    }

    /// Live WinLife icons by id (weak), for the `--popover <id>` test hook.
    static let winLifeItems = NSMapTable<NSString, NSStatusItem>.strongToWeakObjects()

    /// Removes the icon but keeps where the user put it: removeStatusItem can drop the saved position, and
    /// modules remove their icons on quit and when switched off.
    static func removeWinLifeItem(_ item: NSStatusItem) {
        let name = item.autosaveName
        let keys = ["NSStatusItem Preferred Position \(name)", "NSStatusItem Visible \(name)"]
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        NSStatusBar.system.removeStatusItem(item)
        for (k, v) in zip(keys, saved) where v != nil && UserDefaults.standard.object(forKey: k) == nil {
            UserDefaults.standard.set(v, forKey: k)
        }
    }
}
