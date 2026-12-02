import CoreGraphics
import Foundation

// PRIVATE API ISOLATION: the only file that uses CoreGraphics' private Spaces calls (the same ones AltTab uses).
// macOS has no public way to tell "window on another Space" from "window the app keeps ordered out" (many apps
// keep hidden windows after you close them: Notes, Chrome…). Both are off-screen in the public window list; only
// the first belongs to a Space. These symbols have been stable for more than a decade (AltTab and yabai rely on them).

@_silgen_name("CGSMainConnectionID")
nonisolated private func _CGSMainConnectionID() -> Int32

@_silgen_name("CGSCopySpacesForWindows")
nonisolated private func _CGSCopySpacesForWindows(_ cid: Int32, _ mask: Int32, _ windows: CFArray) -> Unmanaged<CFArray>?

nonisolated enum WindowSpaces {
    /// kCGSAllSpacesMask: current, other and fullscreen Spaces.
    private static let allSpacesMask: Int32 = 7

    /// Spaces the window belongs to (empty for windows that are ordered out / not on any Space).
    static func spaces(of windowID: CGWindowID) -> [Int] {
        let ids = [NSNumber(value: windowID)] as CFArray
        let list = _CGSCopySpacesForWindows(_CGSMainConnectionID(), allSpacesMask, ids)?.takeRetainedValue() as? [NSNumber]
        return list?.map(\.intValue) ?? []
    }

    /// True when `pid` has a normal, reasonably sized window currently on screen (any display).
    static func hasOnScreenWindow(pid: pid_t) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return true } // can't tell: assume there is one
        return list.contains { w in
            guard (w[kCGWindowOwnerPID as String] as? pid_t) == pid, (w[kCGWindowLayer as String] as? Int) == 0,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
            return (b["Width"] ?? 0) >= 100 && (b["Height"] ?? 0) >= 100 && (w[kCGWindowAlpha as String] as? Double ?? 1) > 0
        }
    }

    /// True when `pid` has a reasonably sized floating window on screen (panel, overlay, camera bubble: window layers
    /// 1…25, above normal windows). Menu bar apps often have only these, never a layer-0 window.
    static func hasVisibleFloatingWindow(pid: pid_t) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        return list.contains { w in
            guard (w[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  let layer = w[kCGWindowLayer as String] as? Int, (1...25).contains(layer),
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
            return (b["Width"] ?? 0) >= 100 && (b["Height"] ?? 0) >= 100 && (w[kCGWindowAlpha as String] as? Double ?? 1) > 0
        }
    }

    /// True when `pid` has a normal, reasonably sized window that is not on screen but lives on some Space,
    /// i.e. a window on another desktop.
    static func hasWindowOnOtherSpace(pid: pid_t) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        return list.contains { w in
            guard (w[kCGWindowOwnerPID as String] as? pid_t) == pid, (w[kCGWindowLayer as String] as? Int) == 0,
                  (w[kCGWindowIsOnscreen as String] as? Bool) != true,
                  let id = w[kCGWindowNumber as String] as? CGWindowID,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  (b["Width"] ?? 0) >= 100, (b["Height"] ?? 0) >= 100 else { return false }
            return !spaces(of: id).isEmpty
        }
    }
}
