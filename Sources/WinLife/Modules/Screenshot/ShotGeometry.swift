import CoreGraphics
import Foundation

/// Pure selection / coordinate math for the capture overlay. Unit-tested.
nonisolated enum ShotGeometry {
    /// Rect spanned by two drag points, normalized (positive size) and clamped to `bounds`.
    static func selection(from a: CGPoint, to b: CGPoint, clampedTo bounds: CGRect) -> CGRect {
        let x0 = min(max(min(a.x, b.x), bounds.minX), bounds.maxX)
        let x1 = min(max(max(a.x, b.x), bounds.minX), bounds.maxX)
        let y0 = min(max(min(a.y, b.y), bounds.minY), bounds.maxY)
        let y1 = min(max(max(a.y, b.y), bounds.minY), bounds.maxY)
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// Moves `rect` by `delta` without letting it leave `bounds` (used for Space-drag).
    static func move(_ rect: CGRect, by delta: CGVector, within bounds: CGRect) -> CGRect {
        var r = rect.offsetBy(dx: delta.dx, dy: delta.dy)
        if r.minX < bounds.minX { r.origin.x = bounds.minX }
        if r.maxX > bounds.maxX { r.origin.x = bounds.maxX - r.width }
        if r.minY < bounds.minY { r.origin.y = bounds.minY }
        if r.maxY > bounds.maxY { r.origin.y = bounds.maxY - r.height }
        return r
    }

    /// Pixels per point of a captured display image: derived from the real image, never assumed.
    static func scale(imagePixels: Int, points: CGFloat) -> CGFloat {
        points > 0 ? CGFloat(imagePixels) / points : 1
    }

    /// View point (top-left origin) → pixel coordinate in the image.
    static func pixel(fromPoint p: CGPoint, scale: CGFloat) -> CGPoint {
        CGPoint(x: p.x * scale, y: p.y * scale)
    }

    /// Pixel → view point.
    static func point(fromPixel p: CGPoint, scale: CGFloat) -> CGPoint {
        CGPoint(x: p.x / scale, y: p.y / scale)
    }

    /// Point rect → whole-pixel rect (edges rounded, so adjacent selections never overlap),
    /// clamped to the image size.
    static func pixelRect(fromPoints r: CGRect, scale: CGFloat, imageSize: CGSize) -> CGRect {
        let x0 = max(0, (r.minX * scale).rounded()), y0 = max(0, (r.minY * scale).rounded())
        let x1 = min(imageSize.width, (r.maxX * scale).rounded()), y1 = min(imageSize.height, (r.maxY * scale).rounded())
        return CGRect(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0))
    }

    /// Integer pixel under a point (floor), clamped inside the image.
    static func pixelIndex(fromPoint p: CGPoint, scale: CGFloat, width: Int, height: Int) -> (x: Int, y: Int) {
        let x = Int((p.x * scale).rounded(.down)), y = Int((p.y * scale).rounded(.down))
        return (min(max(0, x), max(0, width - 1)), min(max(0, y), max(0, height - 1)))
    }

    /// Default capture file name: "Screenshot 2026-11-30 14.05.09.png".
    static func fileName(for date: Date, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "Screenshot \(f.string(from: date)).png"
    }

    /// A file name that doesn't exist yet in `folder` ("… (2).png" on collisions within the same second).
    static func uniqueURL(in folder: URL, name: String, exists: (URL) -> Bool) -> URL {
        var url = folder.appendingPathComponent(name)
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var n = 2
        while exists(url) {
            url = folder.appendingPathComponent("\(base) (\(n)).\(ext)")
            n += 1
        }
        return url
    }
}

// MARK: - Bitmap

/// RGBA8 pixels (sRGB, top-left origin) of an image, for the eyedropper and auto-measure.
nonisolated struct RGBABitmap: Sendable {
    let width: Int
    let height: Int
    var pixels: [UInt8]

    init(width: Int, height: Int, pixels: [UInt8]) {
        self.width = width; self.height = height; self.pixels = pixels
    }

    /// Solid-color bitmap (tests and synthetic images).
    init(width: Int, height: Int, fill: (UInt8, UInt8, UInt8)) {
        self.width = width; self.height = height
        pixels = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) { pixels[i * 4] = fill.0; pixels[i * 4 + 1] = fill.1; pixels[i * 4 + 2] = fill.2 }
    }

    init?(image: CGImage) {
        let w = image.width, h = image.height
        guard w > 0, h > 0, let cs = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ok = buf.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        self.init(width: w, height: h, pixels: buf)
    }

    func rgb(_ x: Int, _ y: Int) -> (r: UInt8, g: UInt8, b: UInt8) {
        let i = (y * width + x) * 4
        return (pixels[i], pixels[i + 1], pixels[i + 2])
    }

    mutating func set(_ x: Int, _ y: Int, _ c: (UInt8, UInt8, UInt8)) {
        let i = (y * width + x) * 4
        pixels[i] = c.0; pixels[i + 1] = c.1; pixels[i + 2] = c.2; pixels[i + 3] = 255
    }

    func color(_ x: Int, _ y: Int) -> ColorValue {
        let c = rgb(x, y)
        return ColorValue(r: Double(c.r) / 255, g: Double(c.g) / 255, b: Double(c.b) / 255)
    }
}


nonisolated extension ShotGeometry {
    /// The image cropped to the bounding box of its non-transparent pixels (nil if fully transparent).
    static func trimmingTransparentEdges(_ img: CGImage) -> CGImage? {
        let w = img.width, h = img.height
        guard w > 0, h > 0,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        let px = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        guard let box = opaqueBounds(width: w, height: h, alpha: { x, y in px[(y * w + x) * 4 + 3] }) else { return nil }
        // The context buffer is top-down (row 0 = top), matching CGImage.cropping's coordinates.
        return img.cropping(to: box)
    }

    /// Bounding box (top-left origin) of pixels with alpha > 0.
    static func opaqueBounds(width w: Int, height h: Int, alpha: (Int, Int) -> UInt8) -> CGRect? {
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            for x in 0..<w where alpha(x, y) > 0 {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        guard maxX >= 0 else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }
}
