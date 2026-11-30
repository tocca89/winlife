import CoreGraphics
import Foundation

/// One on-screen window as the window server reports it (`CGWindowListCopyWindowInfo`).
/// Bounds, owner and layer need no permission; `title` is filled only with Screen Recording granted.
nonisolated struct WindowInfo: Equatable, Sendable {
    var id: CGWindowID
    var pid: pid_t
    /// AX coordinates (top-left of the primary display).
    var frame: CGRect
    /// 0 = normal app windows; menus, Dock, overlays use higher layers.
    var layer: Int
    var ownerName: String
    var title: String?
    var alpha: Double
    /// False for minimized windows, windows of hidden apps and windows on other Spaces (only in `all()`).
    var isOnScreen: Bool = true
}

/// Window-server enumeration, front-to-back. Thread-safe (pure CoreGraphics calls), so `nonisolated`.
nonisolated enum WindowList {
    /// On-screen windows, frontmost first. `normalOnly`: only layer-0, visible, reasonably sized windows.
    static func onScreen(normalOnly: Bool = true) -> [WindowInfo] {
        let opts: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let raw = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] else { return [] }
        let all = raw.compactMap(parse)
        return normalOnly ? all.filter(isNormal) : all
    }

    /// Every layer-0 window the window server knows (on- and off-screen: minimized, hidden apps, other Spaces).
    /// Used to find the window id of a minimized window that Accessibility reported.
    static func all() -> [WindowInfo] {
        guard let raw = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return raw.compactMap(parse).filter { $0.layer == 0 }
    }

    /// Frontmost normal window containing an AX point.
    static func topmost(at p: CGPoint, excludingPID: pid_t? = nil) -> WindowInfo? {
        onScreen().first { $0.frame.contains(p) && $0.pid != excludingPID }
    }

    static func isNormal(_ w: WindowInfo) -> Bool {
        w.layer == 0 && w.alpha > 0.01 && w.frame.width >= 40 && w.frame.height >= 40
    }

    static func parse(_ d: [String: Any]) -> WindowInfo? {
        guard let id = d[kCGWindowNumber as String] as? CGWindowID,
              let pid = d[kCGWindowOwnerPID as String] as? pid_t,
              let boundsDict = d[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else { return nil }
        return WindowInfo(id: id, pid: pid, frame: bounds,
                          layer: d[kCGWindowLayer as String] as? Int ?? 0,
                          ownerName: d[kCGWindowOwnerName as String] as? String ?? "",
                          title: d[kCGWindowName as String] as? String,
                          alpha: d[kCGWindowAlpha as String] as? Double ?? 1,
                          isOnScreen: d[kCGWindowIsOnscreen as String] as? Bool ?? false)
    }
}

extension WindowList {
    /// Current info for one window id, or nil once it's closed (or no longer on screen when `onScreenOnly`).
    static func info(for id: CGWindowID) -> WindowInfo? {
        guard let raw = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]] else { return nil }
        return raw.compactMap(parse).first { $0.id == id }
    }
}
