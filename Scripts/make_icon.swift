import AppKit
// Renders the 1024×1024 WinLife app icon: a deep blue squircle with four glassy "window" tiles in a 2×2 grid
// (the menu bar glyph, made colorful): each tile is a tiny window with traffic lights, one of them lit in the
// accent color — "all your Mac utilities in one place".
// Usage: swift Scripts/make_icon.swift out.png

let size: CGFloat = 1024
func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { r in
    // macOS icon grid: 824 pt body centered in 1024, continuous-corner radius ≈ 185.
    let body = r.insetBy(dx: 100, dy: 100)
    let squircle = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)

    // Shadow + base gradient (indigo → blue).
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowBlurRadius = 34
    shadow.shadowOffset = NSSize(width: 0, height: -12)
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.40)
    shadow.set()
    NSGradient(colors: [rgb(74, 108, 247), rgb(52, 46, 168)])!.draw(in: squircle, angle: -60)
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.saveGraphicsState()
    squircle.addClip()
    // Soft highlight from the top-left, like Liquid Glass.
    NSGradient(colors: [NSColor.white.withAlphaComponent(0.28), NSColor.white.withAlphaComponent(0)])!
        .draw(in: NSRect(x: body.minX, y: body.midY - 40, width: body.width, height: body.height / 2 + 40), angle: -90)
    // Subtle bottom glow.
    NSGradient(colors: [rgb(140, 92, 255, 0.0), rgb(140, 92, 255, 0.35)])!
        .draw(in: NSRect(x: body.minX, y: body.minY, width: body.width, height: body.height * 0.45), angle: -90)

    // 2×2 window tiles.
    let gap: CGFloat = 46
    let tile: CGFloat = (body.width - 2 * 118 - gap) / 2
    let origin = NSPoint(x: body.minX + 118, y: body.minY + 118)
    for row in 0..<2 {
        for col in 0..<2 {
            let i = row * 2 + col // 0 = top-left
            let x = origin.x + CGFloat(col) * (tile + gap)
            let y = origin.y + CGFloat(1 - row) * (tile + gap)
            let rect = NSRect(x: x, y: y, width: tile, height: tile)
            let path = NSBezierPath(roundedRect: rect, xRadius: 46, yRadius: 46)

            NSGraphicsContext.saveGraphicsState()
            let s = NSShadow()
            s.shadowBlurRadius = 20
            s.shadowOffset = NSSize(width: 0, height: -8)
            s.shadowColor = NSColor.black.withAlphaComponent(0.28)
            s.set()
            if i == 0 {
                NSGradient(colors: [rgb(255, 214, 102), rgb(255, 150, 48)])!.draw(in: path, angle: -90)
            } else {
                NSGradient(colors: [NSColor.white.withAlphaComponent(0.92), NSColor.white.withAlphaComponent(0.70)])!
                    .draw(in: path, angle: -90)
            }
            NSGraphicsContext.restoreGraphicsState()

            // Glass rim.
            NSColor.white.withAlphaComponent(0.55).setStroke()
            let rim = NSBezierPath(roundedRect: rect.insetBy(dx: 2, dy: 2), xRadius: 44, yRadius: 44)
            rim.lineWidth = 3
            rim.stroke()

            // Title bar with traffic lights.
            let dot: CGFloat = 22, dotY = rect.maxY - 44
            let lights = i == 0 ? [rgb(255, 255, 255, 0.95), rgb(255, 255, 255, 0.75), rgb(255, 255, 255, 0.55)]
                                : [rgb(255, 95, 87), rgb(254, 188, 46), rgb(40, 200, 64)]
            for (k, c) in lights.enumerated() {
                c.setFill()
                NSBezierPath(ovalIn: NSRect(x: rect.minX + 34 + CGFloat(k) * (dot + 12), y: dotY, width: dot, height: dot)).fill()
            }
            // Content lines.
            let lineColor = i == 0 ? NSColor.white.withAlphaComponent(0.85) : rgb(74, 92, 200, 0.35)
            lineColor.setFill()
            for (k, w) in [0.62, 0.78, 0.48].enumerated() {
                let lr = NSRect(x: rect.minX + 34, y: rect.maxY - 100 - CGFloat(k) * 40, width: (tile - 68) * w, height: 18)
                NSBezierPath(roundedRect: lr, xRadius: 9, yRadius: 9).fill()
            }
        }
    }
    NSGraphicsContext.restoreGraphicsState()

    // Outer hairline for definition on light backgrounds.
    NSColor.white.withAlphaComponent(0.18).setStroke()
    let edge = NSBezierPath(roundedRect: body.insetBy(dx: 1.5, dy: 1.5), xRadius: 184, yRadius: 184)
    edge.lineWidth = 3
    edge.stroke()
    return true
}

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
img.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
print("✓ icon written to \(CommandLine.arguments[1])")
