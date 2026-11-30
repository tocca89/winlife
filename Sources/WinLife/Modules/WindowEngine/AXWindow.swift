import AppKit
import ApplicationServices

/// A top-level window of any app, seen through the Accessibility API (needs `.accessibility`).
/// Frames are in **AX coordinates** (top-left of the primary display, y down): convert with `Displays`.
///
/// Main-actor only (the module default): AX calls are synchronous IPC to the target app, keep them on one thread.
/// Process-wide Accessibility setup. Without it a hung app blocks every AX call (and WinLife's main thread)
/// for macOS's default ~6 s timeout: with 0.5 s a frozen app only costs a short hitch.
enum AXSetup {
    static func configure() {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.5) // system-wide element = global default
    }
}

struct AXWindow: Hashable {
    let element: AXUIElement

    init(_ element: AXUIElement) { self.element = element }

    // Two AXUIElements for the same window are different objects: compare with CFEqual / CFHash.
    static func == (a: AXWindow, b: AXWindow) -> Bool { CFEqual(a.element, b.element) }
    func hash(into h: inout Hasher) { h.combine(CFHash(element)) }

    // MARK: Finding windows

    /// Focused window of the frontmost app. `excludingOwnApp`: return nil when WinLife itself is frontmost.
    static func focused(excludingOwnApp: Bool = false) -> AXWindow? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        if excludingOwnApp, app.processIdentifier == ProcessInfo.processInfo.processIdentifier { return nil }
        return focused(ofPID: app.processIdentifier)
    }

    /// Focused (else main) window of an app.
    static func focused(ofPID pid: pid_t) -> AXWindow? {
        let app = AXUIElementCreateApplication(pid)
        if let w: AXUIElement = AXAttr.element(app, AXAttr.focusedWindow) { return AXWindow(w) }
        if let w: AXUIElement = AXAttr.element(app, AXAttr.mainWindow) { return AXWindow(w) }
        return nil
    }

    /// All windows of an app (every Space where the app exposes them; minimized ones included).
    static func windows(ofPID pid: pid_t) -> [AXWindow] {
        let app = AXUIElementCreateApplication(pid)
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, AXAttr.windows as CFString, &ref) == .success,
              let list = ref as? [AnyObject] else { return [] }
        return list.compactMap { obj in
            guard CFGetTypeID(obj) == AXUIElementGetTypeID() else { return nil }
            return AXWindow(obj as! AXUIElement) // type checked on the line above
        }
    }

    /// The window of `pid` whose frame is closest to `axFrame` (used to pair a CGWindow/SCWindow with its AX element).
    static func matching(pid: pid_t, axFrame: CGRect) -> AXWindow? {
        func score(_ f: CGRect) -> CGFloat {
            abs(f.minX - axFrame.minX) + abs(f.minY - axFrame.minY) + abs(f.width - axFrame.width) + abs(f.height - axFrame.height)
        }
        return windows(ofPID: pid)
            .compactMap { w in w.frame.map { (w, score($0)) } }
            .min { $0.1 < $1.1 }
            .flatMap { $0.1 < 40 ? $0.0 : nil }
    }

    /// The top-level window under an AX point (e.g. `Displays.axMouseLocation`).
    /// Asks Accessibility for the element there and climbs to its window; falls back to the window server's
    /// window list (some apps don't answer hit-testing) matched to the app's AX windows by frame.
    static func at(axPoint p: CGPoint, excludingPID: pid_t? = ProcessInfo.processInfo.processIdentifier) -> AXWindow? {
        var hit: AXUIElement?
        let systemWide = AXUIElementCreateSystemWide()
        if AXUIElementCopyElementAtPosition(systemWide, Float(p.x), Float(p.y), &hit) == .success, let hit {
            if let w = window(containing: hit), w.pid != excludingPID { return w }
        }
        guard let info = WindowList.topmost(at: p, excludingPID: excludingPID) else { return nil }
        return matching(pid: info.pid, axFrame: info.frame)
    }

    /// Climbs from any UI element to the window that contains it.
    static func window(containing element: AXUIElement) -> AXWindow? {
        if AXAttr.string(element, AXAttr.role) == AXAttr.windowRole { return AXWindow(element) }
        if let w: AXUIElement = AXAttr.element(element, AXAttr.window) { return AXWindow(w) }
        var current = element
        for _ in 0..<32 {
            guard let parent: AXUIElement = AXAttr.element(current, AXAttr.parent) else { return nil }
            if AXAttr.string(parent, AXAttr.role) == AXAttr.windowRole { return AXWindow(parent) }
            current = parent
        }
        return nil
    }

    // MARK: Properties

    var pid: pid_t? {
        var p: pid_t = 0
        return AXUIElementGetPid(element, &p) == .success ? p : nil
    }

    var app: NSRunningApplication? { pid.flatMap { NSRunningApplication(processIdentifier: $0) } }
    var title: String? { AXAttr.string(element, AXAttr.title) }
    var role: String? { AXAttr.string(element, AXAttr.role) }
    var subrole: String? { AXAttr.string(element, AXAttr.subrole) }
    /// Normal document/app windows (not sheets, panels, popovers).
    var isStandard: Bool { subrole == AXAttr.standardWindowSubrole }
    var isMinimized: Bool { AXAttr.bool(element, AXAttr.minimized) ?? false }
    var isFullScreen: Bool { AXAttr.bool(element, AXAttr.fullScreen) ?? false }
    /// False once the window has been closed (the element no longer answers).
    var isAlive: Bool {
        var ref: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, AXAttr.role as CFString, &ref) != .invalidUIElement
    }

    var position: CGPoint? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, AXAttr.position as CFString, &ref) == .success,
              let ref, CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(ref as! AXValue, .cgPoint, &p) ? p : nil // type checked above
    }

    var size: CGSize? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, AXAttr.size as CFString, &ref) == .success,
              let ref, CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(ref as! AXValue, .cgSize, &s) ? s : nil // type checked above
    }

    /// Frame in AX coordinates.
    var frame: CGRect? {
        guard let p = position, let s = size else { return nil }
        return CGRect(origin: p, size: s)
    }

    // MARK: Actions

    @discardableResult
    func setPosition(_ p: CGPoint) -> Bool {
        var p = p
        guard let v = AXValueCreate(.cgPoint, &p) else { return false }
        return AXUIElementSetAttributeValue(element, AXAttr.position as CFString, v) == .success
    }

    @discardableResult
    func setSize(_ s: CGSize) -> Bool {
        var s = s
        guard let v = AXValueCreate(.cgSize, &s) else { return false }
        return AXUIElementSetAttributeValue(element, AXAttr.size as CFString, v) == .success
    }

    /// Moves and resizes the window to an AX frame.
    ///
    /// Ported from Rectangle (AccessibilityElement.setFrame, MIT License, © 2019 Ryan Hanson):
    /// size → position → size, because macOS clamps a resize that would cross a display edge at the old
    /// position, and the app's "enhanced user interface" (turned on by VoiceOver/some utilities) is switched off
    /// meanwhile, otherwise the app animates the change and ignores part of it.
    @discardableResult
    func setFrame(_ r: CGRect) -> Bool {
        let r = ScreenGeometry.integral(r)
        let appElement = pid.map { AXUIElementCreateApplication($0) }
        let enhanced = appElement.flatMap { AXAttr.bool($0, AXAttr.enhancedUserInterface) } ?? false
        if enhanced, let appElement { AXUIElementSetAttributeValue(appElement, AXAttr.enhancedUserInterface as CFString, kCFBooleanFalse) }
        defer {
            if enhanced, let appElement { AXUIElementSetAttributeValue(appElement, AXAttr.enhancedUserInterface as CFString, kCFBooleanTrue) }
        }
        setSize(r.size)
        let moved = setPosition(r.origin)
        let sized = setSize(r.size)
        return moved && sized
    }

    /// Brings the window to the front and activates its app.
    func raise() {
        AXUIElementSetAttributeValue(element, AXAttr.main as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(element, AXAttr.raiseAction as CFString)
        app?.activate()
    }

    /// Full "switch to this window": unhides the app, restores the window if minimized, raises it and makes its
    /// app frontmost. Since macOS 14 `NSRunningApplication.activate()` from a background app may be ignored,
    /// so the app is also brought forward through Accessibility (`AXFrontmost`), which the system honors.
    func focus() {
        let app = self.app
        if app?.isHidden == true { app?.unhide() }
        if isMinimized { setMinimized(false) }
        if let pid { AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), AXAttr.frontmost as CFString, kCFBooleanTrue) }
        raise()
    }

    @discardableResult
    func setMinimized(_ on: Bool) -> Bool {
        AXUIElementSetAttributeValue(element, AXAttr.minimized as CFString, on ? kCFBooleanTrue : kCFBooleanFalse) == .success
    }

    /// Presses the window's close button (the app may still ask to save).
    @discardableResult
    func close() -> Bool {
        guard let button = AXAttr.element(element, AXAttr.closeButton) else { return false }
        return AXUIElementPerformAction(button, AXAttr.pressAction as CFString) == .success
    }
}

/// Accessibility attribute names (the `kAX…` CFSTR macros, spelled out) and typed readers.
enum AXAttr {
    static let focusedWindow = "AXFocusedWindow"
    static let mainWindow = "AXMainWindow"
    static let windows = "AXWindows"
    static let window = "AXWindow"
    static let parent = "AXParent"
    static let role = "AXRole"
    static let subrole = "AXSubrole"
    static let title = "AXTitle"
    static let position = "AXPosition"
    static let size = "AXSize"
    static let minimized = "AXMinimized"
    static let fullScreen = "AXFullScreen"
    static let main = "AXMain"
    static let enhancedUserInterface = "AXEnhancedUserInterface"
    static let raiseAction = "AXRaise"
    static let windowRole = "AXWindow"
    static let standardWindowSubrole = "AXStandardWindow"
    static let dialogSubrole = "AXDialog"
    static let closeButton = "AXCloseButton"
    static let pressAction = "AXPress"
    static let frontmost = "AXFrontmost"
    static let children = "AXChildren"
    static let selectedChildren = "AXSelectedChildren"
    static let url = "AXURL"
    static let listRole = "AXList"
    static let applicationDockItemSubrole = "AXApplicationDockItem"
    static let selectedChildrenChangedNotification = "AXSelectedChildrenChanged"

    /// An array attribute of UI elements (children, selected children…); non-element values are skipped.
    static func elements(_ e: AXUIElement, _ attr: String) -> [AXUIElement] {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attr as CFString, &ref) == .success,
              let list = ref as? [AnyObject] else { return [] }
        return list.compactMap { obj in
            guard CFGetTypeID(obj) == AXUIElementGetTypeID() else { return nil }
            return (obj as! AXUIElement) // type checked on the line above
        }
    }

    static func url(_ e: AXUIElement, _ attr: String) -> URL? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attr as CFString, &ref) == .success else { return nil }
        if let u = ref as? URL { return u }
        if let s = ref as? String { return URL(string: s) }
        return nil
    }

    static func point(_ e: AXUIElement, _ attr: String) -> CGPoint? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attr as CFString, &ref) == .success,
              let ref, CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(ref as! AXValue, .cgPoint, &p) ? p : nil // type checked above
    }

    static func size(_ e: AXUIElement, _ attr: String) -> CGSize? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attr as CFString, &ref) == .success,
              let ref, CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(ref as! AXValue, .cgSize, &s) ? s : nil // type checked above
    }

    static func element(_ e: AXUIElement, _ attr: String) -> AXUIElement? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attr as CFString, &ref) == .success,
              let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return (ref as! AXUIElement) // type checked above
    }

    static func string(_ e: AXUIElement, _ attr: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attr as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    static func bool(_ e: AXUIElement, _ attr: String) -> Bool? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attr as CFString, &ref) == .success else { return nil }
        return (ref as? NSNumber)?.boolValue
    }
}
