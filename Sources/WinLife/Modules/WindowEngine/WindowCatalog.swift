import AppKit

// MARK: - Pure pieces (unit-tested)

/// Stable identity of a window across listings. Window-server ids are preferred; a minimized window whose id
/// couldn't be found falls back to its app and title.
nonisolated enum WindowKey: Hashable, Sendable {
    case window(CGWindowID)
    case ax(pid: pid_t, title: String)
}

/// Whether a window can be seen right now.
nonisolated enum WindowState: Sendable, Equatable {
    case normal
    case minimized
    /// Its app is hidden (⌘H).
    case hidden
}

/// Most-recently-used list: `touch` moves a key to the front. Bounded so stale ids don't accumulate.
nonisolated struct MRUList<Key: Hashable & Sendable>: Sendable, Equatable {
    private(set) var keys: [Key] = []
    var capacity = 300

    init(capacity: Int = 300) { self.capacity = capacity }

    mutating func touch(_ key: Key) {
        keys.removeAll { $0 == key }
        keys.insert(key, at: 0)
        if keys.count > capacity { keys.removeLast(keys.count - capacity) }
    }

    mutating func remove(_ key: Key) { keys.removeAll { $0 == key } }

    func rank(of key: Key) -> Int? { keys.firstIndex(of: key) }

    /// Stable sort by recency: tracked items first (most recent first), untracked ones after, in their input order.
    func sorted<T>(_ items: [T], key: (T) -> Key) -> [T] {
        var ranks: [Key: Int] = [:]
        for (i, k) in keys.enumerated() where ranks[k] == nil { ranks[k] = i }
        return items.enumerated().sorted { a, b in
            let ra = ranks[key(a.element)] ?? Int.max, rb = ranks[key(b.element)] ?? Int.max
            return ra != rb ? ra < rb : a.offset < b.offset
        }.map(\.element)
    }
}

nonisolated enum WindowOrdering {
    /// Switcher order: visible windows by recency, then minimized / hidden ones by recency.
    /// `items` should arrive front-to-back (window-server order), which breaks ties for untracked windows.
    static func arrange<T>(_ items: [T], mru: MRUList<WindowKey>, key: (T) -> WindowKey, isVisible: (T) -> Bool) -> [T] {
        mru.sorted(items.filter(isVisible), key: key) + mru.sorted(items.filter { !isVisible($0) }, key: key)
    }

    /// Frame-matching score between two windows (sum of edge differences): used to pair window-server windows
    /// with Accessibility windows, which share AX coordinates.
    static func frameDistance(_ a: CGRect, _ b: CGRect) -> CGFloat {
        abs(a.minX - b.minX) + abs(a.minY - b.minY) + abs(a.width - b.width) + abs(a.height - b.height)
    }
}

// MARK: - Listing

/// One window the user can switch to (Alt-Tab, Dock Preview).
struct SwitchableWindow {
    let key: WindowKey
    /// Window-server id, used for thumbnails. Nil when unknown (some minimized windows).
    let windowID: CGWindowID?
    let pid: pid_t
    let app: NSRunningApplication
    let title: String
    /// AX coordinates. For minimized windows, the frame they had before.
    let frame: CGRect
    let ax: AXWindow?
    let state: WindowState

    var appName: String { app.localizedName ?? "" }
    var appIcon: NSImage { app.icon ?? NSWorkspace.shared.icon(for: .application) }
    /// "Title" or the app name when the window has none.
    var displayTitle: String { title.isEmpty ? appName : title }
}

enum WindowCatalog {
    /// Windows of regular apps on the **current Space** (the window server only lists those as on-screen; other
    /// Spaces would need private APIs), plus minimized windows and windows of hidden apps when asked.
    /// Ordered most-recently-used first (see `WindowActivity`). `pid`: only that app's windows.
    static func switchable(pid onlyPID: pid_t? = nil, includeMinimized: Bool, includeHidden: Bool) -> [SwitchableWindow] {
        let me = ProcessInfo.processInfo.processIdentifier
        var appCache: [pid_t: NSRunningApplication?] = [:]
        func regularApp(_ pid: pid_t) -> NSRunningApplication? {
            if let cached = appCache[pid] { return cached }
            let app = NSRunningApplication(processIdentifier: pid).flatMap { $0.activationPolicy == .regular ? $0 : nil }
            appCache[pid] = app
            return app
        }
        var axCache: [pid_t: [AXSnapshot]] = [:]
        func axWindows(_ pid: pid_t) -> [AXSnapshot] {
            if let cached = axCache[pid] { return cached }
            let list = AXWindow.windows(ofPID: pid).map(AXSnapshot.init)
            axCache[pid] = list
            return list
        }
        var usedAX = Set<AXWindow>()
        var result: [SwitchableWindow] = []

        // 1. On-screen windows, front to back.
        for w in WindowList.onScreen() where w.pid != me && (onlyPID == nil || w.pid == onlyPID) {
            guard let app = regularApp(w.pid), !app.isHidden else { continue }
            let match = axWindows(w.pid)
                .filter { !usedAX.contains($0.window) && $0.frame != nil }
                .map { ($0, WindowOrdering.frameDistance($0.frame!, w.frame)) } // frame != nil filtered above
                .min { $0.1 < $1.1 }
                .flatMap { $0.1 < 40 ? $0.0 : nil }
            if let match {
                // Palettes, popovers and other non-document windows are not switch targets.
                guard match.isSwitchable else { continue }
                usedAX.insert(match.window)
            } else if (w.title ?? "").isEmpty {
                continue // no AX twin and no title: an overlay or helper window
            }
            result.append(SwitchableWindow(key: .window(w.id), windowID: w.id, pid: w.pid, app: app,
                                           title: match?.title ?? w.title ?? "", frame: w.frame,
                                           ax: match?.window, state: .normal))
        }

        // 2. Minimized windows and windows of hidden apps (Accessibility lists them, the window server doesn't).
        if includeMinimized || includeHidden {
            var offScreen: [pid_t: [WindowInfo]]?
            let apps = NSWorkspace.shared.runningApplications.filter {
                $0.activationPolicy == .regular && $0.processIdentifier != me
                    && (onlyPID == nil || $0.processIdentifier == onlyPID)
            }
            for app in apps {
                let pid = app.processIdentifier
                for s in axWindows(pid) where !usedAX.contains(s.window) && s.isSwitchable {
                    let state: WindowState
                    if s.minimized { guard includeMinimized else { continue }; state = .minimized }
                    else if app.isHidden { guard includeHidden else { continue }; state = .hidden }
                    else { continue } // visible but not on screen: another Space
                    if offScreen == nil { offScreen = Dictionary(grouping: WindowList.all().filter { !$0.isOnScreen }, by: \.pid) }
                    let id = offScreen?[pid]?.first { cg in
                        !result.contains { $0.windowID == cg.id } && (cg.title ?? "") == (s.title ?? "")
                            && s.frame.map { abs($0.width - cg.frame.width) <= 2 && abs($0.height - cg.frame.height) <= 2 } ?? true
                    }?.id
                    usedAX.insert(s.window)
                    result.append(SwitchableWindow(key: id.map(WindowKey.window) ?? .ax(pid: pid, title: s.title ?? ""),
                                                   windowID: id, pid: pid, app: app, title: s.title ?? "",
                                                   frame: s.frame ?? .zero, ax: s.window, state: state))
                }
            }
        }

        return WindowOrdering.arrange(result, mru: WindowActivity.shared.mru, key: \.key, isVisible: { $0.state == .normal })
    }

    /// Switches to the window and records it as the most recent.
    static func focus(_ w: SwitchableWindow) {
        if w.app.isHidden { w.app.unhide() }
        if let ax = w.ax { ax.focus() } else { w.app.activate() }
        WindowActivity.shared.touch(w.key)
    }

    /// AX attributes read once per listing (each read is an IPC round trip to the app).
    private struct AXSnapshot {
        let window: AXWindow
        let frame: CGRect?
        let subrole: String?
        let title: String?
        let minimized: Bool

        init(_ w: AXWindow) {
            window = w
            frame = w.frame
            subrole = w.subrole
            title = w.title
            minimized = w.isMinimized
        }

        var isSwitchable: Bool { subrole == AXAttr.standardWindowSubrole || subrole == AXAttr.dialogSubrole }
    }
}

// MARK: - Recency tracking

/// Tracks which window had focus most recently. The frontmost layer-0 window of the frontmost app is the focused
/// one, so it is sampled on every app activation and twice a second (to catch window changes inside one app,
/// such as ⌘`). Shared by the modules that need it: each `retain`s it while running.
final class WindowActivity {
    static let shared = WindowActivity()

    private(set) var mru = MRUList<WindowKey>()
    private var owners = Set<String>()
    private var timer: Timer?
    private var observer: NSObjectProtocol?

    func retain(_ owner: String) {
        owners.insert(owner)
        guard timer == nil else { return }
        seed()
        timer = Timer.mainRepeating(every: 0.5, tolerance: 0.2) { [weak self] in self?.sample() }
        observer = NSWorkspace.shared.notificationCenter.addMainObserver(forName: NSWorkspace.didActivateApplicationNotification) { [weak self] _ in
            self?.sample()
            // The app's window usually reaches the front a moment after the activation notification.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self?.sample() }
        }
    }

    func release(_ owner: String) {
        owners.remove(owner)
        guard owners.isEmpty else { return }
        timer?.invalidate()
        timer = nil
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
    }

    func touch(_ key: WindowKey) { mru.touch(key) }

    /// Starts from the current stacking order, so windows used before launch are ordered sensibly.
    private func seed() {
        for w in WindowList.onScreen().reversed() where isRegular(w.pid) { mru.touch(.window(w.id)) }
    }

    private func sample() {
        guard let front = NSWorkspace.shared.frontmostApplication, front.activationPolicy == .regular,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let top = WindowList.onScreen().first, top.pid == front.processIdentifier else { return }
        if mru.keys.first != .window(top.id) { mru.touch(.window(top.id)) }
        // Keep a recent image of the focused window: once it is minimized it can no longer be captured.
        WindowThumbnails.shared.remember(top.id, windowSize: top.frame.size)
        pruneCounter += 1
        if pruneCounter >= 120 { // about once a minute
            pruneCounter = 0
            WindowThumbnails.shared.prune(keeping: Set(WindowList.all().map(\.id)))
        }
    }

    private var pruneCounter = 0

    private func isRegular(_ pid: pid_t) -> Bool {
        pid != ProcessInfo.processInfo.processIdentifier && NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular
    }
}
