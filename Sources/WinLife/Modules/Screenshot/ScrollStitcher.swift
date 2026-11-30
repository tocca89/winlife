import CoreGraphics
import Foundation

/// 8-bit grayscale pixels, top-left origin. Used to compare scrolling frames.
nonisolated struct GrayBitmap: Sendable, Equatable {
    let width: Int
    let height: Int
    var pixels: [UInt8]

    init(width: Int, height: Int, pixels: [UInt8]) {
        self.width = width; self.height = height; self.pixels = pixels
    }

    /// Draws `image` (scaled to `width`×`height`) into a gray buffer.
    init?(image: CGImage, width: Int, height: Int) {
        guard width > 0, height > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: width * height)
        let ok = buf.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { return nil }
        self.init(width: width, height: height, pixels: buf)
    }

    /// Rows `[y0, y1)`.
    func rows(_ y0: Int, _ y1: Int) -> GrayBitmap {
        GrayBitmap(width: width, height: y1 - y0, pixels: Array(pixels[(y0 * width)..<(y1 * width)]))
    }
}

/// Finds how far content moved between two frames of a scrolling capture and builds the tall image.
/// Best effort: sticky headers, animations and non-linear scrolling confuse it.
nonisolated enum ScrollStitch {
    /// Mean absolute difference between `next` rows `[0, h-d)` and `prev` rows `[d, h)` (content moved up by `d`).
    /// `columnStep` subsamples columns for speed.
    static func score(prev: GrayBitmap, next: GrayBitmap, offset d: Int, columnStep: Int = 1) -> Double {
        let w = min(prev.width, next.width), h = min(prev.height, next.height)
        let overlap = h - d
        guard overlap > 0 else { return .infinity }
        var sum = 0, count = 0
        prev.pixels.withUnsafeBufferPointer { pp in
            next.pixels.withUnsafeBufferPointer { np in
                for y in 0..<overlap {
                    let pr = (y + d) * prev.width, nr = y * next.width
                    var x = 0
                    while x < w {
                        sum += abs(Int(pp[pr + x]) - Int(np[nr + x]))
                        count += 1
                        x += columnStep
                    }
                }
            }
        }
        return count > 0 ? Double(sum) / Double(count) : .infinity
    }

    /// Best upward shift in `range` (rows). Returns the offset and its score.
    static func bestOffset(prev: GrayBitmap, next: GrayBitmap, range: ClosedRange<Int>, columnStep: Int = 1) -> (offset: Int, score: Double) {
        var best = (offset: range.lowerBound, score: Double.infinity)
        for d in range {
            let s = score(prev: prev, next: next, offset: d, columnStep: columnStep)
            if s < best.score { best = (d, s) }
        }
        return best
    }

    /// Coarse search on downscaled frames, then refinement at full resolution around the best few coarse
    /// candidates (repetitive content can make the single best coarse match wrong).
    /// `minOverlapFraction`: content must still share at least this much of the frame.
    static func offset(prevSmall: GrayBitmap, nextSmall: GrayBitmap, prevFull: GrayBitmap, nextFull: GrayBitmap,
                       factor: Int, minOverlapFraction: Double = 0.25, candidates: Int = 3) -> (offset: Int, score: Double) {
        let maxSmall = max(0, Int(Double(prevSmall.height) * (1 - minOverlapFraction)))
        let coarse = (0...maxSmall).map { (offset: $0, score: score(prev: prevSmall, next: nextSmall, offset: $0)) }
            .sorted { $0.score < $1.score }
        let maxFull = max(0, Int(Double(prevFull.height) * (1 - minOverlapFraction)))
        let step = max(1, prevFull.width / 400)
        var best = (offset: 0, score: Double.infinity)
        var tried = Set<Int>()
        for c in coarse {
            if tried.count >= candidates { break }
            // Skip neighbours of a candidate already refined.
            if tried.contains(where: { abs($0 - c.offset) <= 1 }) { continue }
            tried.insert(c.offset)
            let center = c.offset * factor
            let lo = max(0, center - factor), hi = min(maxFull, center + factor)
            guard lo <= hi else { continue }
            let r = bestOffset(prev: prevFull, next: nextFull, range: lo...hi, columnStep: step)
            if r.score < best.score { best = r }
        }
        return best.score.isFinite ? best : (0, .infinity)
    }

    /// Downscale factor so the coarse comparison works on ~160 px wide frames.
    static func factor(forWidth w: Int) -> Int { max(1, w / 160) }

    /// Small grayscale copy for quick comparisons.
    static func thumbnail(_ img: CGImage) -> GrayBitmap? {
        let f = factor(forWidth: img.width)
        return GrayBitmap(image: img, width: max(1, img.width / f), height: max(1, img.height / f))
    }

    /// True when two thumbnails show the same content in place (mean difference below `threshold`).
    static func same(_ a: GrayBitmap, _ b: GrayBitmap, threshold: Double = 1.5) -> Bool {
        a.width == b.width && a.height == b.height && score(prev: a, next: b, offset: 0) < threshold
    }

    /// Whether two frames of the same region are (nearly) identical: content stopped moving.
    static func framesMatch(_ a: CGImage, _ b: CGImage) -> Bool {
        guard a.width == b.width, a.height == b.height, let ta = thumbnail(a), let tb = thumbnail(b) else { return false }
        return same(ta, tb)
    }
}

/// Incremental state of a scrolling capture: keeps the first frame plus the new bottom strip of each frame.
/// A value type, processed off the main actor one frame at a time.
nonisolated struct ScrollStitcher: Sendable {
    private(set) var pieces: [CGImage] = []
    private(set) var totalHeight = 0
    private(set) var width = 0
    private var lastSmall: GrayBitmap?
    private var lastFull: GrayBitmap?
    private var factor = 1
    /// Frames whose best match is worse than this mean difference are dropped (content changed, not scrolled).
    static let maxScore = 18.0

    var frameCount: Int { pieces.count }

    mutating func add(_ frame: CGImage) {
        let w = frame.width, h = frame.height
        guard w > 0, h > 0 else { return }
        if pieces.isEmpty { factor = ScrollStitch.factor(forWidth: w) }
        guard let small = GrayBitmap(image: frame, width: max(1, w / factor), height: max(1, h / factor)),
              let full = GrayBitmap(image: frame, width: w, height: h) else { return }
        guard let ps = lastSmall, let pf = lastFull else {
            pieces = [frame]; totalHeight = h; width = w
            lastSmall = small; lastFull = full
            return
        }
        guard w == width, pf.height == h else { return }
        let r = ScrollStitch.offset(prevSmall: ps, nextSmall: small, prevFull: pf, nextFull: full, factor: factor)
        guard r.offset > 0, r.score <= Self.maxScore else { return }
        // The last `offset` rows of the new frame are new content.
        guard let strip = frame.cropping(to: CGRect(x: 0, y: h - r.offset, width: w, height: r.offset)) else { return }
        pieces.append(Self.copy(strip) ?? strip)
        totalHeight += r.offset
        lastSmall = small; lastFull = full
    }

    /// Detaches a cropped strip from its parent frame so whole frames aren't kept alive.
    private static func copy(_ img: CGImage) -> CGImage? {
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        return ctx.makeImage()
    }

    /// The stitched image (top to bottom).
    func result() -> CGImage? {
        guard !pieces.isEmpty, width > 0, totalHeight > 0, let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: totalHeight, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        var top = 0
        for p in pieces {
            // CGContext is y-up: a piece starting `top` rows from the top sits at y = total - top - height.
            ctx.draw(p, in: CGRect(x: 0, y: totalHeight - top - p.height, width: p.width, height: p.height))
            top += p.height
        }
        return ctx.makeImage()
    }
}
