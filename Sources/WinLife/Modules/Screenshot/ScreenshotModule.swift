import AppKit
import SwiftUI

/// Screenshots modeled on Shottr: area (frozen screen + magnifier), window, full screen, scrolling capture and OCR,
/// then an annotation editor with ruler, eyedropper, pixelate/blur and pinning.
final class ScreenshotModule: WinLifeModule {
    let id = "screenshot"
    var title: String { L("Screenshot") }
    let symbol = "camera.viewfinder"
    var summary: String { L("Catture di area, finestra, schermo, con scorrimento e OCR, con editor per annotare, misurare e fissare.") }
    let inspiredBy = "Shottr"
    var permissions: [Permission] { [.screenRecording] }

    private var busy = false
    /// App that was frontmost before the overlay activated WinLife; refocused when no editor opens.
    private weak var previousApp: NSRunningApplication?
    private var countdown: CountdownPanel?

    func start() {
        var conflicts: [CaptureMode: String] = [:]
        for m in CaptureMode.allCases {
            let err = HotkeyManager.shared.register(id: m.hotkeyID, owner: id, title: m.title, combo: m.combo) { [weak self] in
                self?.capture(m)
            }
            switch err {
            case .usedInWinLife(let other): conflicts[m] = L("Già usata da %@", other)
            case .usedElsewhere: conflicts[m] = L("Già usata da un'altra app")
            case nil: break
            }
        }
        ShotStatus.shared.conflicts = conflicts
        if !conflicts.isEmpty {
            HUD.shared.failure(L("Scorciatoia %@ già in uso", conflicts.keys.map(\.combo.display).sorted().joined(separator: ", ")))
        }
    }

    func stop() {
        HotkeyManager.shared.unregisterAll(owner: id)
        ShotStatus.shared.conflicts = [:]
        countdown?.close()
        countdown = nil
        ScrollingCapture.cancelActive()
        CaptureOverlay.cancelActive()
        EditorWindowController.closeAll()
        PinWindow.closeAll()
        busy = false
    }

    func menuItems() -> [NSMenuItem] {
        var items = CaptureMode.allCases.map { m in
            MenuAction.item(m.title, key: m.combo.label, modifiers: m.combo.flags) { [weak self] in self?.capture(m) }
        }
        items.append(MenuAction.item(L("Area tra 3 s")) { [weak self] in self?.capture(.area, delay: 3) })
        items.append(MenuAction.item(L("Apri cartella screenshot")) { Self.openFolder() })
        return items
    }

    func settingsView() -> AnyView { AnyView(ScreenshotSettingsView()) }

    static func openFolder() {
        let f = ShotPrefs.folder
        try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        NSWorkspace.shared.open(f)
    }

    // MARK: Capture flows

    func capture(_ mode: CaptureMode, delay: Int = 0) {
        guard !busy, !CaptureOverlay.isActive, !ScrollingCapture.isActive else { return }
        guard Permission.screenRecording.isGranted else {
            HUD.shared.failure(L("Serve il permesso Registrazione schermo"))
            Permission.screenRecording.request()
            return
        }
        if delay > 0 {
            busy = true
            countdown = CountdownPanel.run(seconds: delay) { [weak self] in
                self?.countdown = nil
                self?.busy = false
                self?.capture(mode)
            }
            return
        }
        busy = true
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.processIdentifier == getpid() ? nil : front
        Task { [weak self] in
            await self?.run(mode)
            self?.busy = false
        }
    }

    private func run(_ mode: CaptureMode) async {
        let frames = ScreenCapture.screenFrames()
        do {
            switch mode {
            case .fullScreen:
                let id = Displays.screenUnderCursor.flatMap(ScreenCapture.displayID(of:))
                let shots = try await ScreenCapture.captureDisplays(frames: frames, only: id)
                guard let s = shots.first else { return }
                deliver(s.image, scale: s.scale)
            case .area, .ocr, .scrolling:
                let shots = try await ScreenCapture.captureDisplays(frames: frames)
                let result = await pick(.area, shots: shots)
                handleArea(result, mode: mode)
            case .window:
                let result = await pick(.window, shots: [])
                guard case .window(let w) = result else { restoreFocus(); return }
                let (img, scale) = try await ScreenCapture.captureWindow(id: w.id, includeShadow: ShotPrefs.includeShadow)
                deliver(img, scale: scale)
            }
        } catch {
            HUD.shared.failure(L("Cattura non riuscita: %@", error.localizedDescription))
        }
    }

    private func pick(_ mode: CaptureOverlay.Mode, shots: [DisplayShot]) async -> CaptureOverlay.Result {
        await withCheckedContinuation { cont in
            CaptureOverlay.begin(mode: mode, shots: shots) { cont.resume(returning: $0) }
        }
    }

    private func handleArea(_ result: CaptureOverlay.Result, mode: CaptureMode) {
        switch result {
        case .cancelled, .window:
            restoreFocus()
        case .fullDisplay(let s):
            if mode == .ocr { recognize(s.image); restoreFocus() } else { deliver(s.image, scale: s.scale) }
        case .region(let s, let px, let pt):
            switch mode {
            case .scrolling:
                ScrollingCapture.begin(display: s.displayID, frame: s.frame, rect: pt) { [weak self] img, scale in
                    guard let img else { self?.restoreFocus(); return }
                    self?.deliver(img, scale: scale)
                }
            case .ocr:
                if let crop = s.image.cropping(to: px) { recognize(crop) }
                restoreFocus()
            default:
                if let crop = s.image.cropping(to: px) { deliver(crop, scale: s.scale) }
            }
        }
    }

    private func recognize(_ image: CGImage) {
        HUD.shared.working(L("Riconoscimento testo…"))
        Task {
            do {
                let text = try await OCR.recognize(image)
                guard !text.isEmpty else { HUD.shared.failure(L("Nessun testo trovato")); return }
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(text, forType: .string)
                let preview = text.replacingOccurrences(of: "\n", with: " ")
                HUD.shared.success(L("Testo copiato: %@", String(preview.prefix(80))), urls: [])
            } catch {
                HUD.shared.failure(L("OCR non riuscito: %@", error.localizedDescription))
            }
        }
    }

    /// Applies the "after capture" preference.
    private func deliver(_ image: CGImage, scale: CGFloat) {
        ShotOutput.playShutter()
        switch ShotPrefs.afterCapture {
        case .openEditor:
            EditorWindowController.show(image: image, scale: scale)
        case .copyOnly:
            ShotOutput.copy(image, scale: scale)
            HUD.shared.success(L("Screenshot copiato"), urls: [])
            restoreFocus()
        case .saveOnly:
            if let url = ShotOutput.saveToFolder(image, scale: scale) {
                HUD.shared.success(L("Salvato in %@", url.deletingLastPathComponent().lastPathComponent), urls: [url])
            }
            restoreFocus()
        }
    }

    private func restoreFocus() {
        previousApp?.activate()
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
