import AppKit
import ImageIO
import SwiftUI

/// Menu bar shell: owns the status item and starts the modules. Feature logic lives in Modules/.
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var aboutWindow: NSWindow?
    private var iconTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Prefs.registerDefaults()
        UserDefaults.standard.register(defaults: ["autoUpdate": false, "firstLaunchDone": false])
        buildMainMenu()

        statusItem = NSStatusBar.winLifeItem("main", length: NSStatusItem.squareLength)
        statusItem.button?.image = Self.statusIcon()
        statusItem.button?.toolTip = "WinLife"
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        NotificationCenter.default.addMainObserver(forName: Jobs.changed) { [weak self] _ in self?.jobsChanged() }

        AXSetup.configure()
        ModuleRegistry.shared.startEnabled()

        // WinLife --edit <png> [zoom]: opens the screenshot editor on a file at a given zoom (testing the live view)
        if let i = CommandLine.arguments.firstIndex(of: "--edit"), i + 1 < CommandLine.arguments.count,
           let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: CommandLine.arguments[i + 1]) as CFURL, nil),
           let img = CGImageSourceCreateImageAtIndex(src, 0, nil) {
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
            let dpi = props?[kCGImagePropertyDPIWidth] as? Double ?? 72
            let c = EditorWindowController.show(image: img, scale: CGFloat(max(1, (dpi / 72).rounded())))
            if CommandLine.arguments.contains("--primary"), let screen = NSScreen.screens.first {
                // Move it to the primary display (the MacBook's Retina screen) to test 2x rendering.
                let f = c.window.frame, v = screen.visibleFrame
                c.window.setFrameOrigin(NSPoint(x: v.midX - f.width / 2, y: v.midY - f.height / 2))
            }
            if i + 2 < CommandLine.arguments.count, let z = Double(CommandLine.arguments[i + 2]) { c.setZoom(z) }
        }
        // WinLife --preview-popover <module id>: shows that module's menu bar popover under the top-right corner of
        // the main screen (the real icons are drawn by the system and can't be clicked from a script).
        if let i = CommandLine.arguments.firstIndex(of: "--preview-popover"), i + 1 < CommandLine.arguments.count {
            let id = CommandLine.arguments[i + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { PopoverPreview.show(id) }
        }
        // WinLife --open-settings <module id|general>: opens that Settings page at launch (testing, screenshots)
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--open-settings"), i + 1 < args.count {
            SettingsWindow.shared.show(module: args[i + 1])
        } else if !UserDefaults.standard.bool(forKey: "firstLaunchDone") {
            UserDefaults.standard.set(true, forKey: "firstLaunchDone")
            SettingsWindow.shared.show()
        }
        Updater.startAutomaticChecks()
    }

    func applicationWillTerminate(_ notification: Notification) {
        ModuleRegistry.shared.stopAll()
    }

    /// Rebuilt every time it opens, so module changes and language changes apply immediately.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        fillStatusMenu(menu)
        buildMainMenu()
    }

    private func fillStatusMenu(_ menu: NSMenu) {
        let registry = ModuleRegistry.shared
        for m in registry.all where registry.running.contains(m.id) {
            let items = m.menuItems()
            guard !items.isEmpty else { continue }
            menu.addItem(NSMenuItem.sectionHeader(title: m.title))
            items.forEach(menu.addItem)
            menu.addItem(.separator())
        }
        if !registry.waitingForPermission.isEmpty {
            menu.addItem(MenuAction.item(L("Alcuni moduli aspettano un permesso…")) { SettingsWindow.shared.show() })
            menu.addItem(.separator())
        }
        func icon(_ item: NSMenuItem, _ symbol: String) -> NSMenuItem {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            return item
        }
        menu.addItem(icon(MenuAction.item(L("Impostazioni…"), key: ",", modifiers: .command) { SettingsWindow.shared.show() }, "gearshape"))
        menu.addItem(icon(MenuAction.item(L("Controlla aggiornamenti…")) { Updater.check(userInitiated: true) }, "arrow.triangle.2.circlepath"))
        menu.addItem(icon(MenuAction.item(L("Informazioni su WinLife")) { [weak self] in self?.showAbout() }, "info.circle"))
        menu.addItem(.separator())
        menu.addItem(icon(NSMenuItem(title: L("Esci da WinLife"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"), "power"))
    }

    func showAbout() {
        aboutWindow = WindowPresenter.present(aboutWindow, title: L("Informazioni su WinLife"), view: AboutView())
    }

    // MARK: Menu bar icon

    private func jobsChanged() {
        if Jobs.shared.active.isEmpty {
            iconTimer?.invalidate()
            iconTimer = nil
            statusItem.button?.image = Self.statusIcon()
            return
        }
        guard iconTimer == nil else { return }
        let start = CACurrentMediaTime()
        iconTimer = Timer.mainRepeating(every: 1.0 / 30.0) { [weak self] in
            self?.statusItem.button?.image = Self.progressIcon(fraction: Jobs.shared.fraction, phase: (CACurrentMediaTime() - start) * 1.2)
        }
    }

    /// Four window tiles: WinLife's menu bar glyph.
    static func statusIcon() -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setFill()
            let s: CGFloat = 6.6, g: CGFloat = 1.8, o: CGFloat = (18 - 2 * s - g) / 2
            for (i, rect) in [
                NSRect(x: o, y: o + s + g, width: s, height: s), NSRect(x: o + s + g, y: o + s + g, width: s, height: s),
                NSRect(x: o, y: o, width: s, height: s), NSRect(x: o + s + g, y: o, width: s, height: s),
            ].enumerated() {
                let p = NSBezierPath(roundedRect: rect, xRadius: 1.8, yRadius: 1.8)
                if i == 0 { p.fill() } else { p.lineWidth = 1.4; NSColor.black.setStroke(); NSBezierPath(roundedRect: rect.insetBy(dx: 0.7, dy: 0.7), xRadius: 1.4, yRadius: 1.4).stroke() }
            }
            return true
        }
        img.isTemplate = true
        return img
    }

    /// Menu-bar icon while jobs run: a ring that fills up (or spins when progress is unknown).
    static func progressIcon(fraction: Double?, phase: Double) -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { r in
            let c = NSPoint(x: r.midX, y: r.midY)
            NSColor.black.withAlphaComponent(0.3).setStroke()
            let bg = NSBezierPath(ovalIn: NSRect(x: c.x - 6.5, y: c.y - 6.5, width: 13, height: 13))
            bg.lineWidth = 2
            bg.stroke()
            NSColor.black.setStroke()
            let arc = NSBezierPath()
            if let f = fraction {
                arc.appendArc(withCenter: c, radius: 6.5, startAngle: 90, endAngle: 90 - 360 * CGFloat(max(0.03, f)), clockwise: true)
            } else {
                let start = CGFloat(-phase * 360).truncatingRemainder(dividingBy: 360)
                arc.appendArc(withCenter: c, radius: 6.5, startAngle: start, endAngle: start + 100)
            }
            arc.lineWidth = 2.6
            arc.lineCapStyle = .round
            arc.stroke()
            NSColor.black.setFill()
            NSBezierPath(ovalIn: NSRect(x: c.x - 1.6, y: c.y - 1.6, width: 3.2, height: 3.2)).fill()
            return true
        }
        img.isTemplate = true
        return img
    }

    // MARK: Main menu (only visible while a WinLife window is focused)

    private func buildMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(MenuAction.item(L("Informazioni su WinLife")) { [weak self] in self?.showAbout() })
        appMenu.addItem(MenuAction.item(L("Impostazioni…"), key: ",", modifiers: .command) { SettingsWindow.shared.show() })
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: L("Esci da WinLife"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: L("Modifica"))
        edit.addItem(NSMenuItem(title: L("Taglia"), action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        edit.addItem(NSMenuItem(title: L("Copia"), action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        edit.addItem(NSMenuItem(title: L("Incolla"), action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        edit.addItem(NSMenuItem(title: L("Seleziona tutto"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        edit.addItem(NSMenuItem(title: L("Chiudi finestra"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }
}
