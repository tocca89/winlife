import AppKit
import SwiftUI

/// A menu bar icon that toggles a transient popover. Shared by Clipboard and Color Picker.
/// The previously frontmost app is recorded BEFORE WinLife activates itself, so paste can go back to it.
final class PopoverStatusItem: NSObject, NSPopoverDelegate {
    private var item: NSStatusItem?
    private let popover = NSPopover()
    private let symbol: String
    private let label: String
    private let id: String
    private var dot: NSView?
    private var keyMonitor: Any?

    /// Frontmost app (other than WinLife) at the moment the popover was opened.
    private(set) var previousApp: NSRunningApplication?
    var onWillShow: (() -> Void)?
    var onDidClose: (() -> Void)?
    /// Return true to consume a key event typed while the popover is key.
    var keyHandler: ((NSEvent) -> Bool)?

    var isInstalled: Bool { item != nil }
    var isShown: Bool { popover.isShown }

    init(id: String, symbol: String, label: String, size: NSSize, content: NSViewController) {
        self.id = id
        self.symbol = symbol
        self.label = label
        super.init()
        popover.behavior = .transient
        popover.animates = false
        popover.contentSize = size
        popover.contentViewController = content
        popover.delegate = self
    }

    func install() {
        guard item == nil else { return }
        let i = NSStatusBar.winLifeItem(id, length: NSStatusItem.squareLength)
        if let b = i.button {
            let img = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            img?.isTemplate = true
            b.image = img
            b.target = self
            b.action = #selector(clicked)
            b.toolTip = label
        }
        item = i
    }

    func remove() {
        close()
        dot?.removeFromSuperview()
        dot = nil
        if let item { NSStatusBar.removeWinLifeItem(item) }
        item = nil
    }

    @objc private func clicked() { isShown ? close() : show() }

    func show() {
        guard let button = item?.button, !popover.isShown else { return }
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.bundleIdentifier == Bundle.main.bundleIdentifier ? nil : front
        onWillShow?()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
        popover.contentViewController?.view.window?.makeKey()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            // Local monitors are called on the main thread.
            let consumed = MainActor.assumeIsolated {
                guard let self, e.window === self.popover.contentViewController?.view.window else { return false }
                return self.keyHandler?(e) ?? false
            }
            return consumed ? nil : e
        }
    }

    func close() {
        if popover.isShown { popover.performClose(nil) }
        removeMonitor()
    }

    func popoverDidClose(_ notification: Notification) {
        removeMonitor()
        onDidClose?()
    }

    private func removeMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    /// Small colored dot over the icon (nil removes it).
    func setDot(_ color: NSColor?) {
        guard let button = item?.button else { return }
        guard let color else { dot?.isHidden = true; return }
        if dot == nil {
            let d = NSView(frame: NSRect(x: button.bounds.maxX - 10, y: 3, width: 7, height: 7))
            d.wantsLayer = true
            d.layer?.cornerRadius = 3.5
            d.layer?.borderWidth = 0.5
            d.layer?.borderColor = NSColor.black.withAlphaComponent(0.4).cgColor
            button.addSubview(d)
            dot = d
        }
        dot?.isHidden = false
        dot?.layer?.backgroundColor = color.cgColor
    }
}
