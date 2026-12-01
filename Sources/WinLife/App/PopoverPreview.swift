import AppKit
import SwiftUI

/// Test hook: a real NSPopover with a module's popover content, anchored under the top-right of the main screen.
enum PopoverPreview {
    private static var anchor: NSWindow?
    private static var popover: NSPopover?

    static func show(_ id: String) {
        guard let module = ModuleRegistry.shared.all.first(where: { $0.id == id }), let view = module.popoverPreview(),
              let screen = NSScreen.screens.first else {
            FileHandle.standardError.write(Data("no popover for \(id)\n".utf8))
            return
        }
        let menuBar = screen.frame.maxY - screen.visibleFrame.maxY
        let w = NSWindow(contentRect: NSRect(x: screen.frame.maxX - 240, y: screen.frame.maxY - menuBar, width: 24, height: 2),
                         styleMask: .borderless, backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.level = .statusBar
        w.orderFrontRegardless()
        let p = NSPopover()
        p.behavior = .applicationDefined
        p.contentViewController = NSHostingController(rootView: view)
        NSApp.activate(ignoringOtherApps: true)
        p.show(relativeTo: w.contentView!.bounds, of: w.contentView!, preferredEdge: .minY)
        p.contentViewController?.view.window?.makeKey()
        // A script-launched app isn't always allowed to take focus at once: ask again shortly after.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            NSRunningApplication.current.activate(options: [.activateAllWindows])
            p.contentViewController?.view.window?.makeKeyAndOrderFront(nil)
        }
        anchor = w
        popover = p
    }
}
