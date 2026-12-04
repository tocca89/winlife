import AppKit
import ApplicationServices
import SwiftUI

/// Quits an app when its last window is closed, like Windows (modeled on Swift Quit).
/// One AXObserver per regular app: `AXWindowCreated` on the app element, `AXUIElementDestroyed` on each window.
final class TrueCloseModule: WinLifeModule {
    let id = "trueClose"
    var title: String { L("Chiudi davvero") }
    let symbol = "xmark.square"
    var summary: String { L("Chiudendo l'ultima finestra di un'app, l'app si chiude (come su Windows).") }
    let inspiredBy = "Swift Quit"
    let permissions: [Permission] = [.accessibility]

    static let excludedKey = "trueClose.excluded"
    static let delayKey = "trueClose.delay"
    static let defaultDelay = 0.3
    static var defaultExcludedRaw: String { TrueCloseLogic.defaultExcluded.joined(separator: "\n") }

    /// Read by the C callback (which only has a pid in its refcon). Set in start(), cleared in stop().
    static weak var current: TrueCloseModule?

    final class AppWatch {
        let pid: pid_t
        var observer: AXObserver?
        var hadStandardWindow = false
        var retries = 0
        init(pid: pid_t) { self.pid = pid }
    }

    private var watches: [pid_t: AppWatch] = [:]
    private var checks: [pid_t: DispatchWorkItem] = [:]
    private var queue: [NSRunningApplication] = []
    private var pumping = false
    private var generation = 0
    private var observers: [NSObjectProtocol] = []
    private(set) var lastExternalApp: NSRunningApplication?

    // MARK: Lifecycle

    func start() {
        guard Self.current == nil else { return }
        Self.current = self
        generation += 1
        let ws = NSWorkspace.shared.notificationCenter
        observers.append(ws.addMainObserver(forName: NSWorkspace.didLaunchApplicationNotification) { [weak self] n in
            if let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication { self?.enqueue([app]) }
        })
        observers.append(ws.addMainObserver(forName: NSWorkspace.didTerminateApplicationNotification) { [weak self] n in
            if let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication { self?.detach(app.processIdentifier) }
        })
        observers.append(ws.addMainObserver(forName: NSWorkspace.didActivateApplicationNotification) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
            self?.lastExternalApp = app
        })
        enqueue(NSWorkspace.shared.runningApplications)
    }

    func stop() {
        guard Self.current === self else { return }
        Self.current = nil
        generation += 1
        queue.removeAll()
        pumping = false
        for o in observers { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        observers.removeAll()
        for w in checks.values { w.cancel() }
        checks.removeAll()
        for pid in Array(watches.keys) { detach(pid) }
    }

    func settingsView() -> AnyView {
        AnyView(TrueCloseSettingsView(frontmostBundleID: { [weak self] in self?.lastExternalApp?.bundleIdentifier }))
    }

    // MARK: Attaching observers (one app per run-loop turn: an unresponsive app can cost up to the 0.5 s AX timeout)

    private func enqueue(_ apps: [NSRunningApplication]) {
        let own = ProcessInfo.processInfo.processIdentifier
        queue.append(contentsOf: apps.filter { $0.activationPolicy == .regular && $0.processIdentifier != own && watches[$0.processIdentifier] == nil })
        guard !pumping else { return }
        pumping = true
        pump(generation)
    }

    private func pump(_ gen: Int) {
        guard gen == generation else { return }
        guard !queue.isEmpty else { pumping = false; return }
        let app = queue.removeFirst()
        if !app.isTerminated { attach(app) }
        DispatchQueue.main.async { [weak self] in self?.pump(gen) }
    }

    private func attach(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard watches[pid] == nil else { return }
        var obs: AXObserver?
        guard AXObserverCreate(pid, trueCloseCallback, &obs) == .success, let obs else { return }
        // The source goes on the main run loop, so the callback runs on the main thread.
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes)
        let w = AppWatch(pid: pid)
        w.observer = obs
        watches[pid] = w
        register(w)
    }

    private func register(_ w: AppWatch) {
        guard watches[w.pid] === w, let obs = w.observer else { return }
        let appEl = AXUIElementCreateApplication(w.pid)
        let r = AXObserverAddNotification(obs, appEl, "AXWindowCreated" as CFString, Self.refcon(w.pid))
        if r == .cannotComplete, w.retries < 5 {
            // Just launched, the app doesn't answer Accessibility yet: try again shortly.
            w.retries += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.register(w) }
            return
        }
        for win in AXWindow.windows(ofPID: w.pid) { watch(win.element, of: w) }
    }

    private func watch(_ element: AXUIElement, of w: AppWatch) {
        guard let obs = w.observer else { return }
        if AXWindow(element).isStandard { w.hadStandardWindow = true }
        AXObserverAddNotification(obs, element, "AXUIElementDestroyed" as CFString, Self.refcon(w.pid))
    }

    private func detach(_ pid: pid_t) {
        checks.removeValue(forKey: pid)?.cancel()
        guard let w = watches.removeValue(forKey: pid) else { return }
        if let obs = w.observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes) }
        w.observer = nil
    }

    static func refcon(_ pid: pid_t) -> UnsafeMutableRawPointer? { UnsafeMutableRawPointer(bitPattern: Int(pid)) }

    // MARK: Events

    fileprivate func handle(pid: pid_t, notification: String, element: AXUIElement) {
        guard let w = watches[pid] else { return }
        switch notification {
        case "AXWindowCreated":
            watch(element, of: w)
        case "AXUIElementDestroyed":
            scheduleCheck(pid)
        default: break
        }
    }

    private func scheduleCheck(_ pid: pid_t) {
        checks[pid]?.cancel()
        let raw = UserDefaults.standard.object(forKey: Self.delayKey) as? Double ?? Self.defaultDelay
        let delay = min(5, max(0, raw))
        // Hidden-ness is read when the window closes, not after the delay: some apps (Gemini) hide themselves right
        // after their last window closes, which must not count as the user hiding them with ⌘H.
        let hiddenAtClose = NSRunningApplication(processIdentifier: pid)?.isHidden ?? false
        let work = DispatchWorkItem { [weak self] in self?.evaluate(pid, hiddenAtClose: hiddenAtClose) }
        checks[pid] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func evaluate(_ pid: pid_t, hiddenAtClose: Bool) {
        checks[pid] = nil
        guard let w = watches[pid], let app = NSRunningApplication(processIdentifier: pid) else { return }
        let excluded = Self.excluded
        let windows = AXWindowCount.windows(ofPID: pid)
        // A window counts only if the user can get back to it: on screen, minimized, or on another Space.
        // Apps often keep closed windows alive but hidden (Chrome even exposes one to Accessibility; Notes keeps
        // them in the window server): those are off-screen and on no Space, and must not block the quit.
        // Accessibility only lists the current Space, hence the separate other-Space check.
        let minimized = windows?.contains { $0.isMinimized } ?? false
        let onScreen = (windows?.isEmpty == false) && WindowSpaces.hasOnScreenWindow(pid: pid)
        let otherSpace = WindowSpaces.hasWindowOnOtherSpace(pid: pid)
        let count: Int? = windows.map { _ in (minimized || onScreen || otherSpace) ? 1 : 0 }
        // Menu bar apps (Cap, Loom, Shottr…) live on with no windows: an icon in the menu bar, or a floating panel
        // (camera bubble, recording controls) that the layer-0 window check above doesn't see.
        let menuBarPresence = AXMenuBarExtras.hasStatusItem(pid: pid) || WindowSpaces.hasVisibleFloatingWindow(pid: pid)
        Log.write("trueClose: \(app.bundleIdentifier ?? String(pid)) AX=\(windows.map { String($0.count) } ?? "?") visibili=\(onScreen) ridotte=\(minimized) altraScrivania=\(otherSpace) barraMenu=\(menuBarPresence) nascostaAllaChiusura=\(hiddenAtClose) nascostaOra=\(app.isHidden) standard=\(w.hadStandardWindow)")
        guard TrueCloseLogic.shouldQuit(windowCount: count, hadStandardWindow: w.hadStandardWindow, bundleID: app.bundleIdentifier,
                                        excluded: excluded, isHidden: hiddenAtClose, isTerminated: app.isTerminated,
                                        ownBundleID: Bundle.main.bundleIdentifier, hasMenuBarPresence: menuBarPresence) else { return }
        w.hadStandardWindow = false // asked once; a new standard window re-arms it
        Log.write("trueClose: chiudo \(app.bundleIdentifier ?? String(pid))")
        app.terminate() // polite quit: apps with unsaved documents show their own save prompt
    }

    static var excluded: [String] {
        TrueCloseLogic.parse(UserDefaults.standard.string(forKey: excludedKey) ?? defaultExcludedRaw)
    }
}

/// AXObserver callback. Documented to run on the run loop the observer's source was added to: that is the main run loop
/// (see `attach`), so `assumeIsolated` is valid. `nonisolated` because a C function pointer can't be main-actor isolated.
nonisolated private func trueCloseCallback(_ observer: AXObserver, _ element: AXUIElement, _ notification: CFString,
                                           _ refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    let pid = pid_t(Int(bitPattern: refcon))
    let name = notification as String
    // Same thread (main run loop), so handing the non-Sendable AXUIElement into the main-actor closure is safe.
    nonisolated(unsafe) let element = element
    MainActor.assumeIsolated {
        TrueCloseModule.current?.handle(pid: pid, notification: name, element: element)
    }
}

/// An app's AX windows. nil when Accessibility doesn't answer (never treat that as "no windows").
enum AXWindowCount {
    static func windows(ofPID pid: pid_t) -> [AXWindow]? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), AXAttr.windows as CFString, &ref) == .success,
              let list = ref as? [AnyObject] else { return nil }
        return list.compactMap { obj in
            guard CFGetTypeID(obj) == AXUIElementGetTypeID() else { return nil }
            return AXWindow(obj as! AXUIElement) // type checked on the line above
        }
    }
}

/// Menu bar icons an app owns, read through Accessibility ("AXExtrasMenuBar" is the app's status-item bar).
enum AXMenuBarExtras {
    static func hasStatusItem(pid: pid_t) -> Bool {
        var bar: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), "AXExtrasMenuBar" as CFString, &bar) == .success,
              let bar, CFGetTypeID(bar) == AXUIElementGetTypeID() else { return false }
        var children: CFTypeRef?
        guard AXUIElementCopyAttributeValue(bar as! AXUIElement, "AXChildren" as CFString, &children) == .success, // type checked above
              let list = children as? [AnyObject] else { return false }
        return !list.isEmpty
    }
}

// MARK: - Settings

struct TrueCloseSettingsView: View {
    var frontmostBundleID: () -> String?

    @AppStorage(TrueCloseModule.excludedKey) private var excludedRaw = TrueCloseModule.defaultExcludedRaw
    @AppStorage(TrueCloseModule.delayKey) private var delay = TrueCloseModule.defaultDelay

    var body: some View {
        Section {
            LabeledContent(L("Ritardo")) {
                HStack(spacing: 8) {
                    Slider(value: $delay, in: 0...5).frame(width: 180)
                    Text(String(format: "%.1f s", delay)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
        }
        Section {
            LabeledContent(L("App escluse")) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(TrueCloseLogic.parse(excludedRaw), id: \.self) { bid in
                        HStack(spacing: 6) {
                            Text(bid).font(.system(.body, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                            if TrueCloseLogic.alwaysExcluded.contains(bid) {
                                Image(systemName: "lock").foregroundStyle(.secondary)
                            } else {
                                Button { remove(bid) } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain)
                            }
                        }
                    }
                    HStack(spacing: 8) {
                        Button(L("Aggiungi app in primo piano")) { if let b = frontmostBundleID() { add(b) } }
                        Button(L("Scegli app…")) { chooseApp() }
                    }
                }
            }
        } footer: {
            Text(L("Queste app restano aperte anche senza finestre. Finder non viene mai chiuso. Le app con documenti non salvati chiedono comunque se salvare."))
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: 360, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func add(_ bid: String) {
        var ids = TrueCloseLogic.parse(excludedRaw)
        if !ids.contains(bid) { ids.append(bid) }
        excludedRaw = ids.joined(separator: "\n")
    }

    private func remove(_ bid: String) {
        excludedRaw = TrueCloseLogic.parse(excludedRaw).filter { $0 != bid }.joined(separator: "\n")
    }

    private func chooseApp() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.application]
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        if p.runModal() == .OK, let u = p.url, let b = Bundle(url: u)?.bundleIdentifier { add(b) }
    }
}
