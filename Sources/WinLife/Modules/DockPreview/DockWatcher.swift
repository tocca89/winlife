import AppKit
import ApplicationServices

/// The Dock item under the pointer, as Accessibility describes it.
struct DockItem: Equatable {
    let subrole: String?
    let title: String?
    let url: URL?
    /// AX coordinates.
    let frame: CGRect?

    var isApplication: Bool { subrole == AXAttr.applicationDockItemSubrole }

    /// The running app this item stands for (nil when it isn't running or isn't an app).
    var runningApp: NSRunningApplication? {
        guard isApplication, let url else { return nil }
        let path = url.standardizedFileURL.path
        if let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL?.standardizedFileURL.path == path }) {
            return app
        }
        guard let bid = Bundle(url: url)?.bundleIdentifier else { return nil }
        return NSRunningApplication.runningApplications(withBundleIdentifier: bid).first
    }
}

/// Watches which Dock item the pointer is over. The Dock (`com.apple.dock`) exposes its icons as children of an
/// AXList; hovering an icon makes it that list's selected child, and `AXSelectedChildrenChanged` fires.
/// The observer's run loop source goes on the main run loop. Re-attaches when the Dock restarts.
final class DockWatcher {
    /// Called with the hovered item, or nil when the pointer left the Dock.
    var onChange: (DockItem?) -> Void = { _ in }

    private static let dockBundleID = "com.apple.dock"
    private var observer: AXObserver?
    private var list: AXUIElement?
    private var retry: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var running = false

    func start() {
        guard !running else { return }
        running = true
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspaceObservers.append(nc.addMainObserver(forName: name) { [weak self] n in
                guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app.bundleIdentifier == Self.dockBundleID else { return }
                Log.write("Dock riavviato: ricollego l'osservatore")
                self?.detach()
                self?.scheduleRetry()
            })
        }
        if !attach() { scheduleRetry() }
    }

    func stop() {
        guard running else { return }
        running = false
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        workspaceObservers = []
        retry?.invalidate()
        retry = nil
        detach()
    }

    // MARK: Private

    /// Keeps trying every 2 s (Dock still launching, or Accessibility not granted yet).
    private func scheduleRetry() {
        guard retry == nil, running else { return }
        retry = Timer.mainRepeating(every: 2, tolerance: 0.5) { [weak self] in
            guard let self else { return }
            if self.attach() {
                self.retry?.invalidate()
                self.retry = nil
            }
        }
    }

    private func attach() -> Bool {
        guard observer == nil else { return true }
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: Self.dockBundleID).first else { return false }
        let pid = dock.processIdentifier
        let app = AXUIElementCreateApplication(pid)
        guard let list = AXAttr.elements(app, AXAttr.children).first(where: { AXAttr.string($0, AXAttr.role) == AXAttr.listRole }) else {
            return false
        }
        var obs: AXObserver?
        guard AXObserverCreate(pid, DockAXBridge.callback, &obs) == .success, let obs else { return false }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let err = AXObserverAddNotification(obs, list, AXAttr.selectedChildrenChangedNotification as CFString, refcon)
        guard err == .success else {
            Log.write("Dock: AXObserverAddNotification fallito (\(err.rawValue))")
            return false
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes)
        observer = obs
        self.list = list
        Log.write("Dock: osservatore collegato")
        return true
    }

    private func detach() {
        if let observer, let list {
            AXObserverRemoveNotification(observer, list, AXAttr.selectedChildrenChangedNotification as CFString)
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observer = nil
        list = nil
        onChange(nil)
    }

    fileprivate func selectionChanged() {
        guard let list else { return }
        guard let e = AXAttr.elements(list, AXAttr.selectedChildren).first else { onChange(nil); return }
        let frame: CGRect? = {
            guard let p = AXAttr.point(e, AXAttr.position), let s = AXAttr.size(e, AXAttr.size) else { return nil }
            return CGRect(origin: p, size: s)
        }()
        onChange(DockItem(subrole: AXAttr.string(e, AXAttr.subrole), title: AXAttr.string(e, AXAttr.title),
                          url: AXAttr.url(e, AXAttr.url), frame: frame))
    }
}

/// The AXObserver C callback. `nonisolated`: C function pointers can't carry actor isolation.
nonisolated enum DockAXBridge {
    static let callback: AXObserverCallback = { _, _, _, refcon in
        guard let refcon else { return }
        let address = UInt(bitPattern: refcon)
        // The observer's run loop source is added to the main run loop (DockWatcher.attach), so this callback
        // always runs on the main thread.
        MainActor.assumeIsolated {
            // `refcon` is the DockWatcher, alive until `detach()` removes the notification.
            guard let raw = UnsafeMutableRawPointer(bitPattern: address) else { return }
            Unmanaged<DockWatcher>.fromOpaque(raw).takeUnretainedValue().selectionChanged()
        }
    }
}
