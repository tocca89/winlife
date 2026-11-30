import AppKit
import ScreenCaptureKit

/// One captured display: the image plus where it sits on screen.
nonisolated struct DisplayShot: Sendable {
    let displayID: CGDirectDisplayID
    let image: CGImage
    /// Display frame in Cocoa coordinates (points).
    let frame: CGRect
    /// Pixels per point, measured from the captured image.
    var scale: CGFloat { ShotGeometry.scale(imagePixels: image.width, points: frame.width) }
}

/// ScreenCaptureKit wrappers. Each runs off the main actor and returns Sendable values.
nonisolated enum ScreenCapture {
    struct CaptureError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Display id → Cocoa frame, read on the main actor before calling into the background.
    @MainActor static func screenFrames() -> [CGDirectDisplayID: CGRect] {
        var out: [CGDirectDisplayID: CGRect] = [:]
        for s in NSScreen.screens {
            if let n = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                out[CGDirectDisplayID(n.uint32Value)] = s.frame
            }
        }
        return out
    }

    @MainActor static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDirectDisplayID($0.uint32Value) }
    }

    /// Captures the given displays (all when `only` is nil) at their native pixel resolution.
    @concurrent static func captureDisplays(frames: [CGDirectDisplayID: CGRect], only: CGDirectDisplayID? = nil,
                                            excludingOwnWindows: Bool = false) async throws -> [DisplayShot] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let ownApp = content.applications.filter { $0.processID == getpid() }
        var shots: [DisplayShot] = []
        for d in content.displays where only == nil || d.displayID == only {
            guard let frame = frames[d.displayID] else { continue }
            let filter = excludingOwnWindows
                ? SCContentFilter(display: d, excludingApplications: ownApp, exceptingWindows: [])
                : SCContentFilter(display: d, excludingWindows: [])
            let config = SCStreamConfiguration()
            let scale = CGFloat(filter.pointPixelScale)
            config.width = Int((filter.contentRect.width * scale).rounded())
            config.height = Int((filter.contentRect.height * scale).rounded())
            config.showsCursor = false
            config.captureResolution = .best
            let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            shots.append(DisplayShot(displayID: d.displayID, image: img, frame: frame))
        }
        if shots.isEmpty { throw CaptureError(message: L("Nessuno schermo da catturare")) }
        return shots
    }

    /// Captures one region of a display. `rect` is in display-local points, top-left origin.
    /// Our own windows (scrolling-capture frame and panel) are excluded.
    @concurrent static func captureRegion(display id: CGDirectDisplayID, rect: CGRect) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let d = content.displays.first(where: { $0.displayID == id }) else {
            throw CaptureError(message: L("Schermo non trovato"))
        }
        let ownApp = content.applications.filter { $0.processID == getpid() }
        let filter = SCContentFilter(display: d, excludingApplications: ownApp, exceptingWindows: [])
        let scale = CGFloat(filter.pointPixelScale)
        let config = SCStreamConfiguration()
        config.sourceRect = rect
        config.width = Int((rect.width * scale).rounded())
        config.height = Int((rect.height * scale).rounded())
        config.showsCursor = false
        config.captureResolution = .best
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// Captures a single window (independent of what covers it), optionally without its shadow.
    @concurrent static func captureWindow(id: CGWindowID, includeShadow: Bool) async throws -> (CGImage, CGFloat) {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let w = content.windows.first(where: { $0.windowID == id }) else {
            throw CaptureError(message: L("Finestra non trovata"))
        }
        let filter = SCContentFilter(desktopIndependentWindow: w)
        let scale = CGFloat(filter.pointPixelScale)
        let config = SCStreamConfiguration()
        config.ignoreShadowsSingleWindow = !includeShadow
        // contentRect includes the shadow margin; without the shadow only the window frame is drawn.
        let size = includeShadow ? filter.contentRect.size : w.frame.size
        config.width = Int((size.width * scale).rounded())
        config.height = Int((size.height * scale).rounded())
        config.showsCursor = false
        config.captureResolution = .best
        let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return (img, scale)
    }
}
