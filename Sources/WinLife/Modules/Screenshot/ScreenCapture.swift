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

    /// Captures the given displays (all when `only` is nil) at their native pixel resolution, in parallel.
    @concurrent static func captureDisplays(frames: [CGDirectDisplayID: CGRect], only: CGDirectDisplayID? = nil,
                                            excludingOwnWindows: Bool = false) async throws -> [DisplayShot] {
        let ids = frames.keys.filter { only == nil || $0 == only }
        let shots = try await withThrowingTaskGroup(of: DisplayShot?.self) { group in
            for id in ids {
                guard let frame = frames[id] else { continue }
                group.addTask {
                    // ScreenCaptureKit objects aren't Sendable: each child fetches its own content.
                    let img = try await captureDisplay(id, excludingOwnWindows: excludingOwnWindows)
                    return img.map { DisplayShot(displayID: id, image: $0, frame: frame) }
                }
            }
            var out: [DisplayShot] = []
            for try await s in group { if let s { out.append(s) } }
            return out
        }
        if shots.isEmpty { throw CaptureError(message: L("Nessuno schermo da catturare")) }
        return shots
    }

    @concurrent private static func captureDisplay(_ id: CGDirectDisplayID, excludingOwnWindows: Bool) async throws -> CGImage? {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let d = content.displays.first(where: { $0.displayID == id }) else { return nil }
        let filter = excludingOwnWindows
            ? SCContentFilter(display: d, excludingApplications: content.applications.filter { $0.processID == getpid() },
                              exceptingWindows: [])
            : SCContentFilter(display: d, excludingWindows: [])
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        config.width = Int((filter.contentRect.width * scale).rounded())
        config.height = Int((filter.contentRect.height * scale).rounded())
        config.showsCursor = false
        config.captureResolution = .best
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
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
        config.showsCursor = false
        config.captureResolution = .best
        guard includeShadow else {
            config.width = Int((w.frame.width * scale).rounded())
            config.height = Int((w.frame.height * scale).rounded())
            let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            return (img, scale)
        }
        // The shadow extends beyond the window frame, and `contentRect` does NOT include it: sizing the buffer to
        // it squeezed the shadowed window by ~9 % and blurred the text. Capture into a larger buffer without
        // scaling, then trim the transparent margin, so every window pixel stays 1:1.
        let margin: CGFloat = 120
        config.width = Int(((w.frame.width + 2 * margin) * scale).rounded())
        config.height = Int(((w.frame.height + 2 * margin) * scale).rounded())
        config.scalesToFit = false
        config.backgroundColor = .clear
        let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return (ShotGeometry.trimmingTransparentEdges(img) ?? img, scale)
    }
}
