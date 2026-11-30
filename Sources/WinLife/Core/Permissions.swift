import AppKit
import ApplicationServices
import CoreGraphics

/// System permissions (TCC) that WinLife modules need. They are tied to the app's code signature:
/// build.sh signs with a stable identity so they survive rebuilds.
enum Permission: String, CaseIterable, Identifiable {
    /// Read and move other apps' windows, synthesize key presses, active event taps.
    case accessibility
    /// Window thumbnails, screenshots, the eyedropper.
    case screenRecording
    /// Listen-only keyboard event taps.
    case inputMonitoring

    var id: String { rawValue }

    var title: String {
        switch self {
        case .accessibility: L("Accessibilità")
        case .screenRecording: L("Registrazione schermo")
        case .inputMonitoring: L("Monitoraggio input")
        }
    }

    var symbol: String {
        switch self {
        case .accessibility: "accessibility"
        case .screenRecording: "rectangle.dashed.badge.record"
        case .inputMonitoring: "keyboard"
        }
    }

    var isGranted: Bool {
        switch self {
        case .accessibility: AXIsProcessTrusted()
        case .screenRecording: CGPreflightScreenCaptureAccess()
        case .inputMonitoring: CGPreflightListenEventAccess()
        }
    }

    /// Shows the system prompt the first time; afterwards macOS only allows changing it in System Settings, so open that page.
    func request() {
        let alreadyAsked = UserDefaults.standard.bool(forKey: "permissionAsked.\(rawValue)")
        UserDefaults.standard.set(true, forKey: "permissionAsked.\(rawValue)")
        if alreadyAsked { openSettings(); return }
        switch self {
        case .accessibility:
            // "AXTrustedCheckOptionPrompt" is the value of kAXTrustedCheckOptionPrompt
            // (the global itself is not concurrency-safe to read in Swift 6).
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        case .screenRecording:
            _ = CGRequestScreenCaptureAccess()
        case .inputMonitoring:
            _ = CGRequestListenEventAccess()
        }
    }

    func openSettings() {
        let anchor = switch self {
        case .accessibility: "Privacy_Accessibility"
        case .screenRecording: "Privacy_ScreenCapture"
        case .inputMonitoring: "Privacy_ListenEvent"
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}
