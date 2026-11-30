import AppKit
import SwiftUI

/// Screenshots modeled on Shottr: full screen, area (frozen screen + magnifier), window, active window,
/// scrolling capture with automatic scrolling, instant text/QR recognition, then an annotation editor.
final class ScreenshotModule: WinLifeModule {
    let id = "screenshot"
    var title: String { L("Screenshot") }
    let symbol = "camera.viewfinder"
    var summary: String { L("Catture di area, finestra, schermo, con scorrimento e OCR, con editor per annotare, misurare e fissare.") }
    let inspiredBy = "Shottr"
    var permissions: [Permission] { [.screenRecording] }

    private var running = false
    private var busy = false
    private var countdown: CountdownPanel?
    /// Last area capture, for "Ripeti l'ultima area".
    private var lastArea: (display: CGDirectDisplayID, rect: CGRect)?
    /// App that was frontmost before the capture; refocused when no editor opens.
    private weak var previousApp: NSRunningApplication?

    func start() {
        ShotSettingsMigration.migrate(.standard)
        running = true
        registerHotkeys()
        ShotStatus.shared.refreshSystem()
    }

    func stop() {
        running = false
        HotkeyManager.shared.unregisterAll(owner: id)
        ShotStatus.shared.conflicts = [:]
        countdown?.close()
        countdown = nil
        ScrollingCapture.cancelActive()
        CaptureOverlay.cancelActive()
        EditorWindowController.closeAll()
        PinWindow.closeAll()
        ShotThumbnail.closeAll()
        busy = false
    }

    /// (Re)registers every assigned shortcut and records conflicts for the settings page.
    private func registerHotkeys() {
        HotkeyManager.shared.unregisterAll(owner: id)
        var conflicts: [ShotAction: String] = [:]
        for a in ShotAction.allCases {
            guard let combo = ShotHotkeys.combo(for: a) else { continue }
            let err = HotkeyManager.shared.register(id: a.hotkeyID, owner: id, title: a.title, combo: combo) { [weak self] in
                self?.perform(a)
            }
            switch err {
            case .usedInWinLife(let other): conflicts[a] = L("Già usata da %@", other)
            case .usedElsewhere: conflicts[a] = L("Già usata da un'altra app")
            case nil: break
            }
        }
        ShotStatus.shared.conflicts = conflicts
        ShotStatus.shared.revision += 1
    }

    private func setCombo(_ c: KeyCombo?, for a: ShotAction) {
        ShotHotkeys.set(c, for: a)
        if running { registerHotkeys() } else { ShotStatus.shared.revision += 1 }
    }

    func menuItems() -> [NSMenuItem] {
        var items = ShotAction.allCases.map { a in
            let combo = ShotHotkeys.combo(for: a)
            let key = combo.map(\.label).flatMap { $0.count == 1 ? $0.lowercased() : nil } ?? ""
            return MenuAction.item(a.title, key: key, modifiers: combo?.flags ?? []) { [weak self] in self?.perform(a) }
        }
        items.append(MenuAction.item(L("Area tra 3 s")) { [weak self] in self?.perform(.area, delay: 3) })
        items.append(MenuAction.item(L("Apri cartella screenshot")) { Self.openFolder() })
        return items
    }

    func settingsView() -> AnyView {
        AnyView(ScreenshotSettingsView(
            setCombo: { [weak self] a, c in self?.setCombo(c, for: a) },
            recording: { [weak self] on in
                guard let self, self.running else { return }
                // Suspend our shortcuts while recording so pressing one doesn't take a screenshot.
                if on { HotkeyManager.shared.unregisterAll(owner: self.id) } else { self.registerHotkeys() }
            }))
    }

    static func openFolder() {
        let f = ShotPrefs.folder
        try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        NSWorkspace.shared.open(f)
    }

    // MARK: Capture flows

    func perform(_ action: ShotAction, delay: Int = 0) {
        // Pressing a shortcut while an overlay is up dismisses it.
        if CaptureOverlay.isActive { CaptureOverlay.cancelActive(); return }
        guard !busy, !ScrollingCapture.isActive else { return }
        if action == .clipboard { openFromClipboard(); return }
        if action == .repeatArea, lastArea == nil { perform(.area, delay: delay); return }
        guard Permission.screenRecording.isGranted else {
            HUD.shared.failure(L("Serve il permesso Registrazione schermo"))
            Permission.screenRecording.request()
            return
        }
        let front = NSWorkspace.shared.frontmostApplication
        if delay > 0 {
            busy = true
            countdown = CountdownPanel.run(seconds: delay) { [weak self] in
                self?.countdown = nil
                self?.busy = false
                self?.perform(action)
            }
            return
        }
        previousApp = front?.processIdentifier == getpid() ? nil : front
        busy = true
        Task { [weak self] in
            await self?.run(action, front: front)
            self?.busy = false
        }
    }

    private func run(_ action: ShotAction, front: NSRunningApplication?) async {
        let frames = ScreenCapture.screenFrames()
        do {
            switch action {
            case .fullscreen:
                let id = Displays.screenUnderCursor.flatMap(ScreenCapture.displayID(of:))
                let shots = try await ScreenCapture.captureDisplays(frames: frames, only: id)
                guard let s = shots.first else { return }
                deliver(s.image, scale: s.scale)

            case .area where ShotPrefs.classicSelector:
                // Classic selector: live screen (no freeze), then capture just the selected region.
                guard case .liveRegion(let id, _, let rect) = await pick(.live(pickWindowOnClick: false)) else {
                    restoreFocus(); return
                }
                lastArea = (id, rect)
                let img = try await ScreenCapture.captureRegion(display: id, rect: rect)
                deliver(img, scale: ShotGeometry.scale(imagePixels: img.width, points: rect.width), area: true)

            case .area:
                let t0 = Date()
                let shots = try await ScreenCapture.captureDisplays(frames: frames)
                Log.write(String(format: "screenshot: freeze %.2f s", Date().timeIntervalSince(t0)))
                switch await pick(.area, shots: shots) {
                case .region(let s, let px, let pt):
                    lastArea = (s.displayID, pt)
                    if let crop = s.image.cropping(to: px) { deliver(crop, scale: s.scale, area: true) }
                case .fullDisplay(let s):
                    deliver(s.image, scale: s.scale)
                default:
                    restoreFocus()
                }

            case .repeatArea:
                guard let last = lastArea else { return }
                let img = try await ScreenCapture.captureRegion(display: last.display, rect: last.rect)
                deliver(img, scale: ShotGeometry.scale(imagePixels: img.width, points: last.rect.width), area: true)

            case .anyWindow:
                guard case .window(let w) = await pick(.window) else { restoreFocus(); return }
                try await captureWindow(w)

            case .activeWindow:
                guard let pid = front?.processIdentifier, pid != getpid(),
                      let w = WindowList.onScreen().first(where: { $0.pid == pid }) else {
                    HUD.shared.failure(L("Nessuna finestra attiva da catturare"))
                    return
                }
                try await captureWindow(w)

            case .scrolling:
                guard case .liveRegion(let id, let frame, let rect) = await pick(.live(pickWindowOnClick: true)) else {
                    restoreFocus(); return
                }
                ScrollingCapture.begin(display: id, frame: frame, rect: rect) { [weak self] img, scale in
                    guard let img else { self?.restoreFocus(); return }
                    self?.deliver(img, scale: scale)
                }

            case .ocr:
                guard case .liveRegion(let id, _, let rect) = await pick(.live(pickWindowOnClick: false)) else {
                    restoreFocus(); return
                }
                restoreFocus()
                HUD.shared.working(L("Riconoscimento…"))
                let t0 = Date()
                let img = try await ScreenCapture.captureRegion(display: id, rect: rect)
                let t1 = Date()
                let result = try await OCR.recognize(img)
                Log.write(String(format: "screenshot ocr: capture %.2f s, vision %.2f s",
                                 t1.timeIntervalSince(t0), Date().timeIntervalSince(t1)))
                show(result)

            case .clipboard:
                openFromClipboard()
            }
        } catch {
            HUD.shared.failure(L("Cattura non riuscita: %@", error.localizedDescription))
        }
    }

    private func captureWindow(_ w: WindowInfo) async throws {
        let (img, scale) = try await ScreenCapture.captureWindow(id: w.id, background: ShotPrefs.windowBackground,
                                                                 color: ShotPrefs.windowBackgroundColor)
        deliver(img, scale: scale)
    }

    private func pick(_ mode: CaptureOverlay.Mode, shots: [DisplayShot] = []) async -> CaptureOverlay.Result {
        await withCheckedContinuation { cont in
            CaptureOverlay.begin(mode: mode, shots: shots) { cont.resume(returning: $0) }
        }
    }

    private func show(_ result: OCR.Result) {
        let pb = NSPasteboard.general
        switch result {
        case .barcode(let payload):
            pb.clearContents()
            pb.setString(payload, forType: .string)
            HUD.shared.success(L("Codice QR copiato: %@", String(payload.prefix(80))), urls: [])
        case .text(let text):
            pb.clearContents()
            pb.setString(text, forType: .string)
            let preview = text.replacingOccurrences(of: "\n", with: " ")
            HUD.shared.success(L("Testo copiato: %@", String(preview.prefix(80))), urls: [])
        case .nothing:
            HUD.shared.failure(L("Nessun testo o codice trovato"))
        }
    }

    private func openFromClipboard() {
        guard let ns = NSImage(pasteboard: NSPasteboard.general),
              let cg = ns.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            HUD.shared.failure(L("Negli appunti non c'è un'immagine"))
            return
        }
        let scale = ns.size.width > 0 ? max(1, CGFloat(cg.width) / ns.size.width) : 1
        EditorWindowController.show(image: cg, scale: scale)
    }

    /// Applies the "after capture" preference.
    /// "Dopo lo screenshot": Salva / Copia, then Mostra (editor, or the floating thumbnail for area captures).
    private func deliver(_ image: CGImage, scale: CGFloat, area: Bool = false) {
        ShotOutput.playShutter()
        let url = ShotPrefs.autoSave ? ShotOutput.saveToFolder(image, scale: scale) : nil
        if ShotPrefs.autoCopy { ShotOutput.copy(image, scale: scale) }
        if ShotPrefs.showAfter {
            if area && ShotPrefs.areaThumbnail {
                ShotThumbnail.show(image: image, scale: scale, fileURL: url)
                restoreFocus()
            } else {
                previousApp = nil
                EditorWindowController.show(image: image, scale: scale, fileURL: url)
            }
            return
        }
        if let url {
            HUD.shared.success(L("Salvato in %@", url.deletingLastPathComponent().lastPathComponent), urls: [url])
        } else if ShotPrefs.autoCopy {
            HUD.shared.success(L("Screenshot copiato"), urls: [])
        } else {
            HUD.shared.failure(L("Nessuna azione dopo lo screenshot: attiva Mostra, Copia o Salva nelle impostazioni"))
        }
        restoreFocus()
    }

    private func restoreFocus() {
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() { previousApp?.activate() }
        previousApp = nil
    }
}

// MARK: - Countdown for delayed captures

/// Small "3, 2, 1" bubble near the cursor; closed before the screen is captured.
final class CountdownPanel: NSPanel {
    private var remaining: Int
    private var timer: Timer?
    private let label = NSTextField(labelWithString: "")
    private var done: (() -> Void)?

    static func run(seconds: Int, then done: @escaping () -> Void) -> CountdownPanel {
        let m = NSEvent.mouseLocation
        let p = CountdownPanel(seconds: seconds, frame: CGRect(x: m.x + 20, y: m.y - 80, width: 60, height: 60))
        p.done = done
        p.orderFrontRegardless()
        p.timer = Timer.mainRepeating(every: 1) { [weak p] in p?.tick() }
        return p
    }

    private init(seconds: Int, frame: CGRect) {
        remaining = seconds
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
        let bg = NSView(frame: CGRect(origin: .zero, size: frame.size))
        bg.wantsLayer = true
        bg.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.7).cgColor
        bg.layer?.cornerRadius = 30
        label.font = .monospacedDigitSystemFont(ofSize: 28, weight: .bold)
        label.textColor = .white
        label.alignment = .center
        label.frame = CGRect(x: 0, y: 12, width: 60, height: 36)
        bg.addSubview(label)
        contentView = bg
        label.stringValue = "\(seconds)"
    }

    private func tick() {
        remaining -= 1
        if remaining > 0 { label.stringValue = "\(remaining)"; return }
        timer?.invalidate()
        timer = nil
        orderOut(nil)
        // Give the window server a moment to remove the bubble before freezing the screen.
        let d = done
        done = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { d?() }
    }

    override func close() {
        timer?.invalidate()
        timer = nil
        done = nil
        super.close()
    }
}
