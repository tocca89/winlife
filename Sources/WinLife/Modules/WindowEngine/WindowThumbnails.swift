import AppKit
import ScreenCaptureKit

// MARK: - Pure sizing / layout (unit-tested)

/// Thumbnail size choice shared by the window modules' settings.
nonisolated enum ThumbnailSizePreset: String, CaseIterable, Sendable, Identifiable {
    case small, medium, large

    var id: String { rawValue }

    var label: String {
        switch self {
        case .small: L("Piccole")
        case .medium: L("Medie")
        case .large: L("Grandi")
        }
    }

    /// Width of the image area of one tile, in points.
    var width: CGFloat {
        switch self {
        case .small: 160
        case .medium: 220
        case .large: 300
        }
    }
}

nonisolated enum ThumbnailSizing {
    /// Size of a window scaled to fit inside `box` (aspect preserved, never enlarged), in points.
    static func fit(_ window: CGSize, in box: CGSize) -> CGSize {
        guard window.width > 0, window.height > 0, box.width > 0, box.height > 0 else { return .zero }
        let s = min(box.width / window.width, box.height / window.height, 1)
        return CGSize(width: (window.width * s).rounded(), height: (window.height * s).rounded())
    }

    /// Pixel size to capture a window for a `box`-sized slot on a display with `scale` pixels per point.
    static func pixelSize(window: CGSize, box: CGSize, scale: CGFloat) -> CGSize {
        let pt = fit(window, in: box)
        return CGSize(width: max(1, (pt.width * scale).rounded()), height: max(1, (pt.height * scale).rounded()))
    }
}

/// Grid of equally sized tiles inside a panel. Coordinates are top-left based (y down), like SwiftUI.
nonisolated struct ThumbnailGrid: Equatable, Sendable {
    enum Flow: Sendable {
        /// Fill each row left to right, then the next row (horizontal layouts: Alt-Tab, Dock at the bottom).
        case rows
        /// Fill each column top to bottom, then the next column (Dock on the left or right).
        case columns
    }

    var count: Int
    var columns: Int
    var rows: Int
    var tile: CGSize
    var spacing: CGFloat
    var padding: CGFloat
    var flow: Flow

    var panelSize: CGSize {
        CGSize(width: padding * 2 + CGFloat(columns) * tile.width + CGFloat(max(0, columns - 1)) * spacing,
               height: padding * 2 + CGFloat(rows) * tile.height + CGFloat(max(0, rows - 1)) * spacing)
    }

    /// (column, row) of tile `index`.
    func cell(_ index: Int) -> (column: Int, row: Int) {
        switch flow {
        case .rows: (index % max(1, columns), index / max(1, columns))
        case .columns: (index / max(1, rows), index % max(1, rows))
        }
    }

    func origin(of index: Int) -> CGPoint {
        let c = cell(index)
        return CGPoint(x: padding + CGFloat(c.column) * (tile.width + spacing),
                       y: padding + CGFloat(c.row) * (tile.height + spacing))
    }

    /// Lays out `count` tiles so the panel fits in `maxSize`, shrinking tiles (down to `minScale`) when needed.
    static func layout(count: Int, tile: CGSize, spacing: CGFloat = 12, padding: CGFloat = 16,
                       maxSize: CGSize, flow: Flow, minScale: CGFloat = 0.4) -> ThumbnailGrid {
        let n = max(0, count)
        var scale: CGFloat = 1
        while true {
            let t = CGSize(width: (tile.width * scale).rounded(), height: (tile.height * scale).rounded())
            let fitCols = max(1, Int((maxSize.width - padding * 2 + spacing) / (t.width + spacing)))
            let fitRows = max(1, Int((maxSize.height - padding * 2 + spacing) / (t.height + spacing)))
            var cols: Int, rows: Int
            switch flow {
            case .rows:
                cols = max(1, min(n, fitCols))
                rows = max(1, Int((Double(n) / Double(cols)).rounded(.up)))
            case .columns:
                rows = max(1, min(n, fitRows))
                cols = max(1, Int((Double(n) / Double(rows)).rounded(.up)))
            }
            let g = ThumbnailGrid(count: n, columns: cols, rows: rows, tile: t, spacing: spacing, padding: padding, flow: flow)
            let fits = g.panelSize.width <= maxSize.width + 0.5 && g.panelSize.height <= maxSize.height + 0.5
            if fits || scale <= minScale { return g }
            scale = max(minScale, scale - 0.1)
        }
    }
}

// MARK: - Capture

/// One thumbnail to capture: which window and how many pixels.
nonisolated struct ThumbnailRequest: Sendable, Hashable {
    var windowID: CGWindowID
    var pixelSize: CGSize

    static func == (a: ThumbnailRequest, b: ThumbnailRequest) -> Bool { a.windowID == b.windowID && a.pixelSize == b.pixelSize }
    func hash(into h: inout Hasher) { h.combine(windowID); h.combine(pixelSize.width); h.combine(pixelSize.height) }
}

/// Window thumbnails through ScreenCaptureKit (needs `.screenRecording`), with a short cache so Alt-Tab and
/// Dock Preview can ask again and again without re-capturing. Minimized or hidden windows can't be captured
/// (ScreenCaptureKit refuses off-screen windows), so the last image seen while each window was visible is kept
/// (`lastKnown`) and shown instead, like DockDoor does. `remember(_:)` keeps that image fresh for the focused window.
final class WindowThumbnails {
    static let shared = WindowThumbnails()

    /// How long a capture is reused.
    var lifetime: TimeInterval = 1.5

    private struct Entry {
        let image: CGImage
        let time: Date
    }

    private var cache: [CGWindowID: Entry] = [:]
    /// Last successful capture of each window, kept until the window is gone (capped, oldest dropped first).
    private var lastKnown: [CGWindowID: CGImage] = [:]
    private var lastKnownOrder: [CGWindowID] = []
    private let lastKnownLimit = 200
    private var lastRemembered: [CGWindowID: Date] = [:]
    private var remembering: Set<CGWindowID> = []

    /// Thumbnails for the requested windows (missing ones failed or aren't capturable). Cached images are reused
    /// when fresh and at least ~90 % of the requested width.
    func images(for requests: [ThumbnailRequest]) async -> [CGWindowID: CGImage] {
        let now = Date()
        cache = cache.filter { now.timeIntervalSince($0.value.time) < lifetime }
        var result: [CGWindowID: CGImage] = [:]
        var missing: [ThumbnailRequest] = []
        for r in requests {
            if let e = cache[r.windowID], CGFloat(e.image.width) >= r.pixelSize.width * 0.9 { result[r.windowID] = e.image }
            else { missing.append(r) }
        }
        guard !missing.isEmpty, CGPreflightScreenCaptureAccess() else { return result }
        let fresh = await ThumbnailCapture.capture(missing)
        let time = Date()
        for (id, image) in fresh {
            cache[id] = Entry(image: image, time: time)
            store(id, image)
            result[id] = image
        }
        return result
    }

    func invalidate(_ id: CGWindowID) { cache.removeValue(forKey: id) }

    /// The image the window had the last time it was visible (for minimized / hidden windows).
    func lastKnownImage(_ id: CGWindowID) -> CGImage? { lastKnown[id] }

    /// Captures the window in the background (at most every `interval` seconds per window) so that its image is
    /// available after it gets minimized. Called for the focused window; no-op without Screen Recording.
    func remember(_ id: CGWindowID, windowSize: CGSize, interval: TimeInterval = 4) {
        let now = Date()
        if let t = lastRemembered[id], now.timeIntervalSince(t) < interval { return }
        guard !remembering.contains(id), CGPreflightScreenCaptureAccess(), windowSize.width > 0, windowSize.height > 0 else { return }
        lastRemembered[id] = now
        remembering.insert(id)
        // Large enough for the biggest tile (300 pt) on a Retina display.
        let pixels = ThumbnailSizing.pixelSize(window: windowSize, box: CGSize(width: 300, height: 190), scale: 2)
        Task {
            let fresh = await ThumbnailCapture.capture([ThumbnailRequest(windowID: id, pixelSize: pixels)])
            remembering.remove(id)
            if let image = fresh[id] { store(id, image) }
        }
    }

    /// Drops images of windows that no longer exist.
    func prune(keeping alive: Set<CGWindowID>) {
        lastKnownOrder.removeAll { !alive.contains($0) }
        lastKnown = lastKnown.filter { alive.contains($0.key) }
        lastRemembered = lastRemembered.filter { alive.contains($0.key) }
    }

    private func store(_ id: CGWindowID, _ image: CGImage) {
        // Keep the larger image: a small tile capture shouldn't replace a sharper remembered one.
        if let old = lastKnown[id], old.width > image.width, lastKnownOrder.contains(id) {
            lastKnownOrder.removeAll { $0 == id }
            lastKnownOrder.append(id)
            return
        }
        lastKnown[id] = image
        lastKnownOrder.removeAll { $0 == id }
        lastKnownOrder.append(id)
        while lastKnownOrder.count > lastKnownLimit { lastKnown.removeValue(forKey: lastKnownOrder.removeFirst()) }
    }
}

/// The ScreenCaptureKit calls, off the main actor.
nonisolated enum ThumbnailCapture {
    /// `SCWindow` is an immutable snapshot (ScreenCaptureKit never mutates it after creating it), so handing it
    /// to the capture child tasks is safe.
    private struct WindowBox: @unchecked Sendable {
        let window: SCWindow
    }

    @concurrent
    static func capture(_ requests: [ThumbnailRequest]) async -> [CGWindowID: CGImage] {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        } catch {
            Log.write("SCShareableContent: \(error.localizedDescription)")
            return [:]
        }
        var byID: [CGWindowID: WindowBox] = [:]
        for w in content.windows { byID[w.windowID] = WindowBox(window: w) }
        let jobs = requests.compactMap { r in byID[r.windowID].map { (r, $0) } }
        return await withTaskGroup(of: (CGWindowID, CGImage?).self) { group in
            for (request, box) in jobs {
                group.addTask {
                    let config = SCStreamConfiguration()
                    config.width = Int(request.pixelSize.width)
                    config.height = Int(request.pixelSize.height)
                    config.scalesToFit = true
                    config.preservesAspectRatio = true
                    config.showsCursor = false
                    config.ignoreShadowsSingleWindow = true
                    config.backgroundColor = CGColor.clear
                    let filter = SCContentFilter(desktopIndependentWindow: box.window)
                    let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    return (request.windowID, image)
                }
            }
            var out: [CGWindowID: CGImage] = [:]
            for await (id, image) in group { if let image { out[id] = image } }
            return out
        }
    }
}
