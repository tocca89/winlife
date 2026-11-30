import AppKit

/// Pixel loupe drawn next to the cursor during area selection.
enum Magnifier {
    static let pixelsAcross = 15
    static let zoom: CGFloat = 8

    /// `pixel`: pixel under the cursor in `image`. `cursor`: cursor in the (flipped) view. `lines`: readout text.
    static func draw(image: CGImage, pixel: (x: Int, y: Int), cursor: CGPoint, viewBounds: CGRect, lines: [String]) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let side = CGFloat(pixelsAcross) * zoom
        let textH: CGFloat = CGFloat(lines.count) * 16 + 8
        var origin = CGPoint(x: cursor.x + 24, y: cursor.y + 24)
        if origin.x + side > viewBounds.maxX - 4 { origin.x = cursor.x - 24 - side }
        if origin.y + side + textH > viewBounds.maxY - 4 { origin.y = cursor.y - 24 - side - textH }
        let box = CGRect(origin: origin, size: CGSize(width: side, height: side))

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 8, color: CGColor(gray: 0, alpha: 0.5))
        ctx.setFillColor(CGColor(gray: 0.1, alpha: 1))
        ctx.fill(CGRect(x: box.minX, y: box.minY, width: side, height: side + textH))
        ctx.restoreGState()

        // Pixels around the cursor (the crop is clamped at image edges: place it so the center stays centered).
        let half = pixelsAcross / 2
        let src = CGRect(x: pixel.x - half, y: pixel.y - half, width: pixelsAcross, height: pixelsAcross)
        let clamped = src.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        ctx.saveGState()
        ctx.clip(to: box)
        if !clamped.isNull, let crop = image.cropping(to: clamped) {
            let dst = CGRect(x: box.minX + (clamped.minX - src.minX) * zoom, y: box.minY + (clamped.minY - src.minY) * zoom,
                             width: clamped.width * zoom, height: clamped.height * zoom)
            ctx.interpolationQuality = .none
            AnnotationRenderer.drawUpright(crop, in: dst, ctx: ctx)
        }
        // Grid
        ctx.setStrokeColor(CGColor(gray: 0.5, alpha: 0.25))
        ctx.setLineWidth(0.5)
        for i in 1..<pixelsAcross {
            let o = CGFloat(i) * zoom
            ctx.move(to: CGPoint(x: box.minX + o, y: box.minY)); ctx.addLine(to: CGPoint(x: box.minX + o, y: box.maxY))
            ctx.move(to: CGPoint(x: box.minX, y: box.minY + o)); ctx.addLine(to: CGPoint(x: box.maxX, y: box.minY + o))
        }
        ctx.strokePath()
        // Center pixel
        let c = CGRect(x: box.minX + CGFloat(half) * zoom, y: box.minY + CGFloat(half) * zoom, width: zoom, height: zoom)
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 1)); ctx.setLineWidth(2); ctx.stroke(c.insetBy(dx: -1, dy: -1))
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 1)); ctx.setLineWidth(1); ctx.stroke(c)
        ctx.restoreGState()

        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.6))
        ctx.setLineWidth(1)
        ctx.stroke(box)

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        for (i, l) in lines.enumerated() {
            (l as NSString).draw(at: CGPoint(x: box.minX + 6, y: box.maxY + 4 + CGFloat(i) * 16), withAttributes: attrs)
        }
    }

    /// sRGB hex of one pixel.
    static func hex(of image: CGImage, x: Int, y: Int) -> String? {
        guard x >= 0, y >= 0, x < image.width, y < image.height,
              let one = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)),
              let bmp = RGBABitmap(image: one) else { return nil }
        return bmp.color(0, 0).hex()
    }
}
