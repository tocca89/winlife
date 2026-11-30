import CoreGraphics
import Foundation
import Testing
@testable import WinLife

// MARK: Selection & coordinates

@Test func selectionIsNormalizedAndClamped() {
    let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
    // Dragging up-left gives a positive rect.
    #expect(ShotGeometry.selection(from: CGPoint(x: 300, y: 200), to: CGPoint(x: 100, y: 50), clampedTo: bounds)
        == CGRect(x: 100, y: 50, width: 200, height: 150))
    // Dragging past the display edge stops at the edge.
    #expect(ShotGeometry.selection(from: CGPoint(x: 1400, y: 850), to: CGPoint(x: 1600, y: 1000), clampedTo: bounds)
        == CGRect(x: 1400, y: 850, width: 40, height: 50))
    #expect(ShotGeometry.selection(from: CGPoint(x: 10, y: 10), to: CGPoint(x: -50, y: -20), clampedTo: bounds)
        == CGRect(x: 0, y: 0, width: 10, height: 10))
}

@Test func spaceMoveStaysInsideDisplay() {
    let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let r = CGRect(x: 900, y: 10, width: 80, height: 50)
    #expect(ShotGeometry.move(r, by: CGVector(dx: 100, dy: -40), within: bounds) == CGRect(x: 920, y: 0, width: 80, height: 50))
    #expect(ShotGeometry.move(r, by: CGVector(dx: -10, dy: 5), within: bounds) == CGRect(x: 890, y: 15, width: 80, height: 50))
}

@Test func pointPixelConversionScale1And2() {
    #expect(ShotGeometry.scale(imagePixels: 2880, points: 1440) == 2)
    #expect(ShotGeometry.scale(imagePixels: 1920, points: 1920) == 1)
    let p = CGPoint(x: 100.5, y: 40)
    #expect(ShotGeometry.pixel(fromPoint: p, scale: 1) == p)
    #expect(ShotGeometry.pixel(fromPoint: p, scale: 2) == CGPoint(x: 201, y: 80))
    #expect(ShotGeometry.point(fromPixel: CGPoint(x: 201, y: 80), scale: 2) == p)

    let sel = CGRect(x: 10.3, y: 20.6, width: 100, height: 50)
    #expect(ShotGeometry.pixelRect(fromPoints: sel, scale: 1, imageSize: CGSize(width: 1920, height: 1080))
        == CGRect(x: 10, y: 21, width: 100, height: 50))
    #expect(ShotGeometry.pixelRect(fromPoints: sel, scale: 2, imageSize: CGSize(width: 2880, height: 1800))
        == CGRect(x: 21, y: 41, width: 200, height: 100))
    // Clamped to the image.
    #expect(ShotGeometry.pixelRect(fromPoints: CGRect(x: 1400, y: 880, width: 100, height: 100), scale: 2,
                                   imageSize: CGSize(width: 2880, height: 1800)) == CGRect(x: 2800, y: 1760, width: 80, height: 40))

    #expect(ShotGeometry.pixelIndex(fromPoint: CGPoint(x: 10.7, y: 3.2), scale: 2, width: 100, height: 100) == (21, 6))
    #expect(ShotGeometry.pixelIndex(fromPoint: CGPoint(x: 999, y: -5), scale: 1, width: 100, height: 100) == (99, 0))
}

@Test func fileNameFormat() {
    var c = DateComponents()
    c.year = 2026; c.month = 3; c.day = 7; c.hour = 9; c.minute = 5; c.second = 2
    c.timeZone = TimeZone(identifier: "Europe/Rome")
    let date = Calendar(identifier: .gregorian).date(from: c)!
    #expect(ShotGeometry.fileName(for: date, timeZone: TimeZone(identifier: "Europe/Rome")!) == "Screenshot 2026-03-07 09.05.02.png")

    let folder = URL(fileURLWithPath: "/tmp/x")
    let taken: Set<String> = ["/tmp/x/a.png", "/tmp/x/a (2).png"]
    #expect(ShotGeometry.uniqueURL(in: folder, name: "a.png") { taken.contains($0.path) }.lastPathComponent == "a (3).png")
}

// MARK: Annotations

@Test func annotationHitTesting() {
    let line = Annotation(kind: .line, points: [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0)], width: 4)
    #expect(line.hitTest(CGPoint(x: 50, y: 3), tolerance: 2))
    #expect(!line.hitTest(CGPoint(x: 50, y: 10), tolerance: 2))
    #expect(!line.hitTest(CGPoint(x: 120, y: 0), tolerance: 2))

    let rect = Annotation(kind: .rectangle, points: [CGPoint(x: 100, y: 100), CGPoint(x: 10, y: 10)], width: 2)
    #expect(rect.bounds == CGRect(x: 10, y: 10, width: 90, height: 90))
    #expect(rect.hitTest(CGPoint(x: 10, y: 50), tolerance: 3))       // on the left edge
    #expect(!rect.hitTest(CGPoint(x: 55, y: 55), tolerance: 3))      // inside a stroked box: no hit

    let ellipse = Annotation(kind: .ellipse, points: [CGPoint(x: 0, y: 0), CGPoint(x: 200, y: 100)], width: 2)
    #expect(ellipse.hitTest(CGPoint(x: 200, y: 50), tolerance: 3))   // rightmost point
    #expect(ellipse.hitTest(CGPoint(x: 100, y: 1), tolerance: 3))    // top
    #expect(!ellipse.hitTest(CGPoint(x: 100, y: 50), tolerance: 3))  // center
    #expect(!ellipse.hitTest(CGPoint(x: 5, y: 5), tolerance: 3))     // bounding-box corner, outside the ellipse

    let blur = Annotation(kind: .blur, points: [CGPoint(x: 0, y: 0), CGPoint(x: 50, y: 50)])
    #expect(blur.hitTest(CGPoint(x: 25, y: 25), tolerance: 0))

    let marker = Annotation(kind: .marker, points: [CGPoint(x: 50, y: 50)], size: 10)
    #expect(marker.hitTest(CGPoint(x: 58, y: 50), tolerance: 0))
    #expect(!marker.hitTest(CGPoint(x: 70, y: 50), tolerance: 2))

    let free = Annotation(kind: .freehand, points: [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 10), CGPoint(x: 20, y: 0)], width: 2)
    #expect(free.hitTest(CGPoint(x: 15, y: 5), tolerance: 1))
    #expect(!free.hitTest(CGPoint(x: 10, y: 0), tolerance: 1))

    // Topmost wins.
    var doc = AnnotationDocument()
    doc.add(Annotation(kind: .highlighter, points: [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 100)]))
    doc.add(Annotation(kind: .pixelate, points: [CGPoint(x: 40, y: 40), CGPoint(x: 60, y: 60)]))
    #expect(doc.hit(CGPoint(x: 50, y: 50), tolerance: 0)?.kind == .pixelate)
    #expect(doc.hit(CGPoint(x: 10, y: 10), tolerance: 0)?.kind == .highlighter)
    #expect(doc.hit(CGPoint(x: 500, y: 500), tolerance: 0) == nil)
}

@Test func numberedMarkersAutoIncrementAndUndo() {
    var doc = AnnotationDocument()
    for i in 0..<3 { doc.add(Annotation(kind: .marker, points: [CGPoint(x: i * 10, y: 0)], size: 10)) }
    #expect(doc.annotations.map(\.number) == [1, 2, 3])
    #expect(doc.nextMarkerNumber == 4)
    doc.undo()
    #expect(doc.annotations.count == 2)
    #expect(doc.nextMarkerNumber == 3)
    doc.redo()
    #expect(doc.annotations.map(\.number) == [1, 2, 3])
    doc.undo()
    doc.add(Annotation(kind: .marker, points: [.zero], size: 10))
    #expect(doc.annotations.map(\.number) == [1, 2, 3])
    #expect(!doc.canRedo) // a new change clears redo
    // Other annotations don't consume numbers.
    doc.add(Annotation(kind: .arrow, points: [.zero, CGPoint(x: 5, y: 5)]))
    doc.add(Annotation(kind: .marker, points: [.zero], size: 10))
    #expect(doc.annotations.last?.number == 4)
}

@Test func moveDeleteAndCropAreUndoable() {
    var doc = AnnotationDocument()
    let a = Annotation(kind: .line, points: [.zero, CGPoint(x: 10, y: 0)])
    doc.add(a)
    doc.replace(a.moved(by: CGVector(dx: 5, dy: 5)))
    #expect(doc.annotations[0].points == [CGPoint(x: 5, y: 5), CGPoint(x: 15, y: 5)])
    doc.remove(id: a.id)
    #expect(doc.annotations.isEmpty)
    doc.setCrop(CGRect(x: 1, y: 2, width: 3, height: 4))
    doc.undo(); #expect(doc.crop == nil)
    doc.undo(); #expect(doc.annotations.count == 1)
    doc.undo(); #expect(doc.annotations[0].points[0] == .zero)
    // No-op changes are not recorded.
    var d2 = AnnotationDocument()
    d2.setCrop(nil)
    #expect(!d2.canUndo)
}

// MARK: Measure

@Test func measureDistance() {
    let d = Measure.distance(CGPoint(x: 10, y: 10), CGPoint(x: 40, y: 50))
    #expect(d.dx == 30 && d.dy == 40)
    #expect(d.length == 50)
    #expect(d.label == "50 px  (Δx 30, Δy 40)")
}

@Test func autoMeasureFindsEdges() {
    // White 100×60 canvas with a gray box from x 20...69, y 10...39 (50 × 30), plus slight noise inside.
    var bmp = RGBABitmap(width: 100, height: 60, fill: (255, 255, 255))
    for y in 10..<40 { for x in 20..<70 { bmp.set(x, y, (120, 120, 120)) } }
    bmp.set(30, 25, (125, 118, 121)) // within tolerance
    let s = Measure.autoSpan(in: bmp, x: 25, y: 25)
    #expect(s == Measure.Span(left: 20, right: 69, top: 10, bottom: 39))
    #expect(s?.width == 50 && s?.height == 30)
    // From the white margin: the gap between the box and the left edge on that row is 20 px wide.
    let m = Measure.autoSpan(in: bmp, x: 5, y: 25)
    #expect(m?.width == 20)
    #expect(m?.height == 60)
    #expect(Measure.autoSpan(in: bmp, x: 200, y: 0) == nil)
}

// MARK: Scroll stitching

private func syntheticPage(width: Int, height: Int) -> GrayBitmap {
    // Deterministic, non-periodic "document": bands of random height and tone (like lines of text),
    // each with its own horizontal pattern, plus light per-pixel noise.
    var seed: UInt32 = 12345
    func rnd(_ n: Int) -> Int { seed = seed &* 1_103_515_245 &+ 12345; return Int((seed >> 16) % UInt32(n)) }
    var px = [UInt8](repeating: 0, count: width * height)
    var y = 0
    while y < height {
        let h = 3 + rnd(14), tone = rnd(200), period = 2 + rnd(9), phase = rnd(10)
        for yy in y..<min(height, y + h) {
            for x in 0..<width {
                let stripe = ((x + phase) / period) % 2 == 0 ? 40 : 0
                px[yy * width + x] = UInt8(min(255, tone + stripe + rnd(12)))
            }
        }
        y += h
    }
    return GrayBitmap(width: width, height: height, pixels: px)
}

@Test func scrollStitchFindsKnownShift() {
    let page = syntheticPage(width: 64, height: 400)
    let a = page.rows(0, 120), b = page.rows(37, 157)
    let r = ScrollStitch.bestOffset(prev: a, next: b, range: 0...90)
    #expect(r.offset == 37)
    #expect(r.score == 0)
    // Same frame: no movement.
    #expect(ScrollStitch.bestOffset(prev: a, next: a, range: 0...90).offset == 0)
}

@Test func scrollStitchCoarseToFine() {
    let full = syntheticPage(width: 320, height: 1200)
    let a = full.rows(0, 400), b = full.rows(133, 533)
    let factor = 4
    func down(_ g: GrayBitmap) -> GrayBitmap {
        let w = g.width / factor, h = g.height / factor
        var px = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w {
            var s = 0
            for dy in 0..<factor { for dx in 0..<factor { s += Int(g.pixels[(y * factor + dy) * g.width + x * factor + dx]) } }
            px[y * w + x] = UInt8(s / (factor * factor))
        } }
        return GrayBitmap(width: w, height: h, pixels: px)
    }
    let r = ScrollStitch.offset(prevSmall: down(a), nextSmall: down(b), prevFull: a, nextFull: b, factor: factor)
    #expect(r.offset == 133)
    #expect(ScrollStitch.factor(forWidth: 1600) == 10)
    #expect(ScrollStitch.factor(forWidth: 100) == 1)
}

@Test func ocrLinesOrderedTopToBottom() {
    let text = OCR.lines(from: [
        ("second", CGRect(x: 0.1, y: 0.5, width: 0.3, height: 0.05)),
        ("first", CGRect(x: 0.1, y: 0.8, width: 0.3, height: 0.05)),
        ("first-right", CGRect(x: 0.6, y: 0.81, width: 0.3, height: 0.05)),
    ])
    #expect(text == "first\nfirst-right\nsecond")
}

@Test func scrollStitcherBuildsTallImage() throws {
    let page = syntheticPage(width: 320, height: 1200)
    let data = Data(page.pixels) as CFData
    let provider = try #require(CGDataProvider(data: data))
    let img = try #require(CGImage(width: 320, height: 1200, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 320,
                                   space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    var s = ScrollStitcher()
    for top in [0, 0, 133, 260, 260, 401] {   // repeated frames (no scroll) are ignored
        s.add(try #require(img.cropping(to: CGRect(x: 0, y: top, width: 320, height: 400))))
    }
    #expect(s.frameCount == 4)
    #expect(s.totalHeight == 801)
    let out = try #require(s.result())
    #expect(out.width == 320 && out.height == 801)
}

// MARK: Phase 3

@Test func shortcutsPersistWithDefaultsAndClear() throws {
    let suite = "winlife.tests.shot.\(UUID().uuidString)"
    let d = try #require(UserDefaults(suiteName: suite))
    defer { d.removePersistentDomain(forName: suite) }
    #expect(ShotHotkeys.combo(for: .area, defaults: d)?.display == "⇧⌘4")
    #expect(ShotHotkeys.combo(for: .fullscreen, defaults: d)?.display == "⇧⌘1")
    #expect(ShotHotkeys.combo(for: .ocr, defaults: d)?.display == "⌃⌥⌘O")
    #expect(ShotHotkeys.combo(for: .repeatArea, defaults: d) == nil)
    ShotHotkeys.set(KeyCombo(18, [.control, .command], "1"), for: .area, defaults: d)
    #expect(ShotHotkeys.combo(for: .area, defaults: d)?.display == "⌃⌘1")
    ShotHotkeys.set(nil, for: .area, defaults: d)          // cleared stays cleared (doesn't fall back to default)
    #expect(ShotHotkeys.combo(for: .area, defaults: d) == nil)
}

@Test func systemScreenshotShortcutDetection() {
    // Never changed: all enabled.
    #expect(SystemScreenshotHotkeys.enabledIDs(in: nil) == [28, 29, 30, 31, 184])
    let dict: [String: Any] = ["28": ["enabled": false], "30": ["enabled": 0], "31": ["enabled": true]]
    let enabled = SystemScreenshotHotkeys.enabledIDs(in: dict)
    #expect(enabled == [29, 31, 184])
    #expect(SystemScreenshotHotkeys.conflict(keyCode: 20, mods: [.shift, .command], enabled: enabled) == nil)   // ⇧⌘3 off
    #expect(SystemScreenshotHotkeys.conflict(keyCode: 20, mods: [.shift, .command], enabled: [28]) == 28)
    #expect(SystemScreenshotHotkeys.conflict(keyCode: 21, mods: [.control, .shift, .command], enabled: enabled) == 31)
    #expect(SystemScreenshotHotkeys.conflict(keyCode: 18, mods: [.shift, .command], enabled: enabled) == nil)   // ⇧⌘1
}

@Test func framesMatchDetectsMovement() throws {
    let page = syntheticPage(width: 320, height: 1200)
    let provider = try #require(CGDataProvider(data: Data(page.pixels) as CFData))
    let img = try #require(CGImage(width: 320, height: 1200, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 320,
                                   space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    let a = try #require(img.cropping(to: CGRect(x: 0, y: 0, width: 320, height: 400)))
    let a2 = try #require(img.cropping(to: CGRect(x: 0, y: 0, width: 320, height: 400)))
    let b = try #require(img.cropping(to: CGRect(x: 0, y: 280, width: 320, height: 400)))
    #expect(ScrollStitch.framesMatch(a, a2))
    #expect(!ScrollStitch.framesMatch(a, b))
}

@Test func spotlightEraseAndBackdrop() throws {
    var doc = AnnotationDocument()
    doc.add(Annotation(kind: .spotlight, points: [CGPoint(x: 10, y: 10), CGPoint(x: 50, y: 40)]))
    doc.add(Annotation(kind: .erase, points: [CGPoint(x: 60, y: 60), CGPoint(x: 80, y: 70)]))
    #expect(doc.hit(CGPoint(x: 30, y: 20), tolerance: 0)?.kind == .spotlight)
    #expect(doc.hit(CGPoint(x: 70, y: 65), tolerance: 0)?.kind == .erase)
    doc.setBackdrop(true)
    #expect(doc.backdrop)
    doc.undo()
    #expect(!doc.backdrop)

    // Flattening with the backdrop adds the margin on every side.
    let base = try #require(syntheticTextImage("x", width: 200))
    let r = AnnotationRenderer(base: base)
    doc.setBackdrop(true)
    let out = try #require(r.flatten(doc))
    let pad = Int(AnnotationRenderer.backdropPadding(for: CGSize(width: base.width, height: base.height)))
    #expect(out.width == base.width + 2 * pad)
    #expect(out.height == base.height + 2 * pad)

    // Erase fills with the surrounding color: on a white image the region stays white.
    var d2 = AnnotationDocument()
    d2.add(Annotation(kind: .erase, points: [CGPoint(x: 150, y: 2), CGPoint(x: 190, y: 12)]))
    let flat = try #require(AnnotationRenderer(base: base).flatten(d2))
    let bmp = try #require(RGBABitmap(image: flat))
    #expect(bmp.rgb(170, 7) == (255, 255, 255))
}

// MARK: Phase 4: Shottr-style shapes

@Test func fatArrowIsTaperedWithBigHead() {
    let pts = ShapeGeometry.fatArrow(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 300, y: 0), stroke: 8)
    #expect(pts.count == 7)
    #expect(pts[3] == CGPoint(x: 300, y: 0))                     // tip
    let tail = abs(pts[0].y - pts[6].y), body = abs(pts[1].y - pts[5].y), head = abs(pts[2].y - pts[4].y)
    #expect(tail < body && body < head)
    #expect(abs(head - body * 2.8) < 0.01)
    #expect(tail <= body * 0.3)
    #expect(ShapeGeometry.fatArrow(from: .zero, to: .zero, stroke: 8).isEmpty)
    // Width is length-proportional but bounded by the stroke.
    #expect(ShapeGeometry.fatArrowWidths(stroke: 8, length: 30).body == 20)       // min 2.5 × stroke
    #expect(ShapeGeometry.fatArrowWidths(stroke: 8, length: 5000).body == 64)     // max 8 × stroke
    // Fat arrows are easier to hit: the body counts.
    let a = Annotation(kind: .arrow, points: [.zero, CGPoint(x: 300, y: 0)], width: 8)
    #expect(a.hitTest(CGPoint(x: 200, y: 14), tolerance: 2))
    var thin = a
    thin.arrowStyle = .thin
    #expect(!thin.hitTest(CGPoint(x: 200, y: 14), tolerance: 2))
}

@Test func markerPinHasTailAndPixelBlocksAreChunky() {
    let c = CGPoint(x: 100, y: 100)
    let pts = ShapeGeometry.markerPin(center: c, radius: 20)
    let tip = pts.last!
    #expect(tip.x < c.x && tip.y > c.y)                          // tail points down-left
    #expect(abs(hypot(tip.x - c.x, tip.y - c.y) - 28.4) < 0.1)
    #expect(pts.dropLast().allSatisfy { abs(hypot($0.x - c.x, $0.y - c.y) - 20) < 0.001 })
    #expect(ShapeGeometry.pixelBlock(for: CGRect(x: 0, y: 0, width: 60, height: 40)) == 12)
    #expect(ShapeGeometry.pixelBlock(for: CGRect(x: 0, y: 0, width: 800, height: 400)) == 50)
}

@Test func opaqueBoundsFindsTheShadowedWindow() {
    // 10×8 image, opaque pixels from (2,1) to (6,5).
    let box = ShotGeometry.opaqueBounds(width: 10, height: 8) { x, y in (2...6).contains(x) && (1...5).contains(y) ? 255 : 0 }
    #expect(box == CGRect(x: 2, y: 1, width: 5, height: 5))
    #expect(ShotGeometry.opaqueBounds(width: 4, height: 4) { _, _ in 0 } == nil)
}

// MARK: Phase 5

@Test func cropAppliesToExportAndUndoRestores() throws {
    let base = try #require(syntheticTextImage("crop", width: 400))
    let r = AnnotationRenderer(base: base)
    var doc = AnnotationDocument()
    let crop = CGRect(x: 20, y: 10, width: 150, height: 30)
    doc.setCrop(crop)
    #expect(CanvasGeometry.exportRect(imageSize: r.imageSize, crop: doc.crop, annotations: []) == crop)
    let cropped = try #require(r.flatten(doc))
    #expect(cropped.width == 150 && cropped.height == 30)
    doc.undo()
    #expect(doc.crop == nil)
    let full = try #require(r.flatten(doc))
    #expect(full.width == base.width && full.height == base.height)
    // A crop larger than the image is limited to it.
    #expect(CanvasGeometry.exportRect(imageSize: CGSize(width: 100, height: 50), crop: CGRect(x: 50, y: 0, width: 200, height: 200),
                                      annotations: []) == CGRect(x: 50, y: 0, width: 50, height: 50))
}

@Test func canvasGrowsForAnnotationsOutsideTheImage() throws {
    let size = CGSize(width: 1000, height: 600)
    let world = CanvasGeometry.world(imageSize: size, scale: 2)
    #expect(world == CGRect(x: -480, y: -480, width: 1960, height: 1560))   // max(240×2, 0.4×1000) = 480
    var arrow = Annotation(kind: .arrow, points: [CGPoint(x: 900, y: 500), CGPoint(x: 1200, y: 800)], width: 8)
    arrow.shadow = false
    let r = CanvasGeometry.exportRect(imageSize: size, crop: nil, annotations: [arrow], world: world)
    #expect(r.minX == 0 && r.minY == 0)                     // the image stays at its position
    #expect(r.maxX > 1200 && r.maxY > 800)                  // the arrow head fits
    #expect(r.maxX <= world.maxX && r.maxY <= world.maxY)
    // Image edits (pixelate, highlighter…) never grow the canvas; annotations inside don't either.
    let pix = Annotation(kind: .pixelate, points: [CGPoint(x: 900, y: 500), CGPoint(x: 1300, y: 900)])
    let inside = Annotation(kind: .rectangle, points: [CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 200)])
    #expect(CanvasGeometry.exportRect(imageSize: size, crop: nil, annotations: [pix, inside]) == CGRect(origin: .zero, size: size))
    // The export really is larger, with transparent margins.
    let base = try #require(syntheticTextImage("grow", width: 300))
    var doc = AnnotationDocument()
    doc.add(Annotation(kind: .line, points: [CGPoint(x: 10, y: 10), CGPoint(x: 400, y: 10)], width: 4))
    let out = try #require(AnnotationRenderer(base: base).flatten(doc))
    #expect(out.width > base.width)
}

@Test func resizeHandles() {
    let rect = Annotation(kind: .rectangle, points: [CGPoint(x: 10, y: 10), CGPoint(x: 110, y: 60)])
    #expect(Handles.handles(for: rect).count == 4)
    #expect(Handles.hit(CGPoint(x: 111, y: 61), on: rect, radius: 3) == .corner(2))
    let bigger = Handles.apply(.corner(2), to: rect, at: CGPoint(x: 210, y: 160))
    #expect(bigger.bounds == CGRect(x: 10, y: 10, width: 200, height: 150))
    let flipped = Handles.apply(.corner(0), to: rect, at: CGPoint(x: 200, y: 100))   // dragging past the opposite corner
    #expect(flipped.bounds == CGRect(x: 110, y: 60, width: 90, height: 40))
    let arrow = Annotation(kind: .arrow, points: [.zero, CGPoint(x: 50, y: 50)])
    #expect(Handles.apply(.endpoint(1), to: arrow, at: CGPoint(x: 80, y: 10)).points == [.zero, CGPoint(x: 80, y: 10)])
    #expect(Handles.handles(for: Annotation(kind: .marker, points: [.zero], size: 10)).isEmpty)
}

@Test func autoSavePolicy() throws {
    let u = URL(fileURLWithPath: "/tmp/x.png")
    #expect(AutoSave.manualSave(fileURL: nil, dirty: true) == .createNew)
    #expect(AutoSave.manualSave(fileURL: u, dirty: false) == .alreadySaved(u))
    #expect(AutoSave.manualSave(fileURL: u, dirty: true) == .overwrite(u))
    #expect(AutoSave.shouldAutoWrite(fileURL: u, dirty: true, enabled: true))
    #expect(!AutoSave.shouldAutoWrite(fileURL: u, dirty: true, enabled: false))
    #expect(!AutoSave.shouldAutoWrite(fileURL: nil, dirty: true, enabled: true))
    #expect(!AutoSave.shouldAutoWrite(fileURL: u, dirty: false, enabled: true))

    // Overwrite keeps the same file (and name) with the new content.
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("winlife-autosave-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let name = ShotGeometry.fileName(for: Date())
    let url = ShotGeometry.uniqueURL(in: dir, name: name) { FileManager.default.fileExists(atPath: $0.path) }
    #expect(url.lastPathComponent == name)
    let a = try #require(syntheticTextImage("a", width: 100)), b = try #require(syntheticTextImage("b", width: 300))
    try ShotOutput.write(a, scale: 2, to: url)
    try ShotOutput.write(b, scale: 2, to: url)
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == [name])
    let back = try #require(ScreenshotModule.loadImage(url))
    #expect(back.0.width == 300)
    #expect(back.1 == 2)                                     // 144-dpi metadata kept
}

@Test func personalInfoDetection() {
    func found(_ s: String) -> [String] { PersonalInfo.matches(in: s).map { String(s[$0]) } }
    #expect(found("Scrivi a mario.rossi@example.com per info") == ["mario.rossi@example.com"])
    #expect(found("Tel. +39 333 123 4567 dopo le 18") == ["+39 333 123 4567"])
    #expect(found("IBAN IT60X0542811101000000123456") == ["IT60X0542811101000000123456"])
    #expect(found("Carta 4111 1111 1111 1111 scade") == ["4111 1111 1111 1111"])
    #expect(found("server 192.168.1.20 attivo") == ["192.168.1.20"])
    #expect(found("Riunione il 30/11/2026 alle 14:30, prezzo 1.299,00 €").isEmpty)
}

// MARK: Phase 6: Shottr general settings

@Test func afterCaptureSettingsMigration() {
    // Defaults of the old version: editor + auto-save + auto-copy.
    #expect(ShotSettingsMigration.afterFlags(oldAction: nil, autoSave: nil, autoCopy: nil) == (true, true, true))
    // "Copy only" with auto-save off.
    #expect(ShotSettingsMigration.afterFlags(oldAction: 1, autoSave: false, autoCopy: false) == (false, true, false))
    // "Save only".
    #expect(ShotSettingsMigration.afterFlags(oldAction: 2, autoSave: false, autoCopy: false) == (false, false, true))
    #expect(ShotSettingsMigration.afterFlags(oldAction: 0, autoSave: false, autoCopy: true) == (true, true, false))
    #expect(ShotSettingsMigration.windowBackground(oldShadow: nil) == .transparent)
    #expect(ShotSettingsMigration.windowBackground(oldShadow: true) == .transparent)
    #expect(ShotSettingsMigration.windowBackground(oldShadow: false) == .trim)
}

@Test func settingsMigrationWritesOnlyMissingKeys() throws {
    let suite = "winlife.tests.migration.\(UUID().uuidString)"
    let d = try #require(UserDefaults(suiteName: suite))
    defer { d.removePersistentDomain(forName: suite) }
    d.set(1, forKey: ShotPrefs.afterKey)            // old: copy only
    d.set(false, forKey: ShotPrefs.autoSaveKey)
    d.set(false, forKey: ShotPrefs.shadowKey)
    d.set(true, forKey: ShotPrefs.saveKey)            // already chosen in the new UI: kept
    ShotSettingsMigration.migrate(d)
    #expect(d.bool(forKey: ShotPrefs.showKey) == false)
    #expect(d.bool(forKey: ShotPrefs.copyKey) == true)
    #expect(d.bool(forKey: ShotPrefs.saveKey) == true)
    #expect(d.string(forKey: ShotPrefs.windowBgKey) == WindowBackground.trim.rawValue)
    // Running it again changes nothing.
    d.set(WindowBackground.wallpaper.rawValue, forKey: ShotPrefs.windowBgKey)
    ShotSettingsMigration.migrate(d)
    #expect(d.string(forKey: ShotPrefs.windowBgKey) == WindowBackground.wallpaper.rawValue)
}

@Test func thumbnailAutoHideTiming() {
    var manual = ThumbnailTimer(.manual)
    for _ in 0..<1000 { do { let r = manual.tick(1, hovering: false); #expect(!r) } }

    var t = ThumbnailTimer(.after5)
    do { let r = t.tick(4.75, hovering: false); #expect(!r) }
    do { let r = t.tick(0.25, hovering: false); #expect(r) }            // 5 s reached

    // Hovering pauses; leaving gives at least 2 s more.
    var h = ThumbnailTimer(.after10)
    do { let r = h.tick(9.5, hovering: false); #expect(!r) }
    for _ in 0..<40 { do { let r = h.tick(0.25, hovering: true); #expect(!r) } }
    #expect(h.elapsed == 8)
    do { let r = h.tick(1.75, hovering: false); #expect(!r) }
    do { let r = h.tick(0.25, hovering: false); #expect(r) }
    #expect(ThumbnailHide.after30.delay == 30)
    #expect(ThumbnailHide.manual.delay == nil)
}

@Test func scrollSpeedMappingAndWindowBackgroundCompose() throws {
    #expect(ScrollSpeed.stepFraction(0) == 0.45)
    #expect(ScrollSpeed.stepFraction(1) == 0.75)          // never beyond the stitcher's 75 % limit
    #expect(ScrollSpeed.stepFraction(5) == 0.75)
    #expect(ScrollSpeed.settleMilliseconds(0) == 280)
    #expect(ScrollSpeed.settleMilliseconds(1) == 100)

    let win = try #require(syntheticTextImage("window", width: 200))
    let out = try #require(ShotCompose.place(win, padding: 80, on: .color(ColorValue(r: 1, g: 0, b: 0))))
    #expect(out.width == win.width + 160 && out.height == win.height + 160)
    let bmp = try #require(RGBABitmap(image: out))
    #expect(bmp.rgb(5, 5) == (255, 0, 0))                // margin = solid color
    #expect(bmp.rgb(90, 90) == (255, 255, 255))           // window content
}
