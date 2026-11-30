import AppKit
import SwiftUI

/// Offscreen renders of the editor and of the exported image, for design and quality checks:
/// `WinLife --snapshot-editor <in.png> <out.png> [--demo]` and `WinLife --snapshot-export <in.png> <out.png> [--demo]`.
extension ScreenshotModule {
    static func snapshot(args: [String]) -> Int32 {
        guard args.count >= 3 else { return 2 }
        if args[1].hasSuffix("settings") { return snapshotSettings(to: URL(fileURLWithPath: args[2])) }
        let demo = args.contains("--demo")
        let input = URL(fileURLWithPath: args[1]), output = URL(fileURLWithPath: args[2])
        guard let (image, scale) = input.path.hasSuffix("/capture") ? captureForSnapshot() : loadImage(input) else {
            FileHandle.standardError.write(Data("immagine non leggibile: \(input.path)\n".utf8))
            return 1
        }
        print("input \(image.width)×\(image.height) px, scale \(scale)")
        if args[0] == "--snapshot-export" {
            let r = AnnotationRenderer(base: image)
            var doc = AnnotationDocument()
            if demo { for a in demoAnnotations(size: r.imageSize, scale: scale) { doc.add(a) } }
            guard let flat = r.flatten(doc) else { return 1 }
            do { try ShotOutput.write(flat, scale: scale, to: output) } catch { return 1 }
            print("export \(flat.width)×\(flat.height) px")
            return 0
        }
        if args.contains("--thumbnail") { return snapshotThumbnail(image: image, scale: scale, to: output) }
        let c = EditorWindowController.makeOffscreen(image: image, scale: scale)
        if demo {
            c.canvas.mutateDocument { doc in
                for a in demoAnnotations(size: c.canvas.renderer.imageSize, scale: scale) { doc.add(a) }
            }
            c.canvas.tool = .arrow
        }
        if args.contains("--crop") {
            let r = c.canvas.imageRect
            c.canvas.mutateDocument { $0.setCrop(CGRect(x: r.width * 0.3, y: r.height * 0.2, width: r.width * 0.4, height: r.height * 0.45).integral) }
            c.zoomToFit()
        }
        // The theme frame includes the title bar and its toolbar.
        guard let root = c.window.contentView?.superview ?? c.window.contentView else { return 1 }
        root.layoutSubtreeIfNeeded()
        // Render at 2x like a Retina display (the offscreen window would otherwise be 1x).
        let size = root.bounds.size
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return 1 }
        rep.size = size
        root.cacheDisplay(in: root.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return 1 }
        do { try png.write(to: output) } catch { return 1 }
        print("editor \(Int(root.bounds.width))×\(Int(root.bounds.height)) pt, rep \(rep.pixelsWide)×\(rep.pixelsHigh) px")
        return 0
    }

    /// Renders a view at 2x into a PNG.
    private static func write2x(_ v: NSView, to url: URL) -> Int32 {
        let size = v.bounds.size
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return 1 }
        rep.size = size
        v.cacheDisplay(in: v.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]), (try? png.write(to: url)) != nil else { return 1 }
        print("snapshot \(Int(size.width))×\(Int(size.height)) pt")
        return 0
    }

    /// `--snapshot-editor settings <out.png> -`: the module's settings page in a columns form.
    static func snapshotSettings(to url: URL) -> Int32 {
        let form = Form { ScreenshotSettingsView(setCombo: { _, _ in }, recording: { _ in }) }
            .formStyle(.columns)
            .padding(20)
            .frame(width: 640)
        let host = NSHostingView(rootView: form)
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        let win = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        win.contentView = host
        host.layoutSubtreeIfNeeded()
        return write2x(host, to: url)
    }

    /// `--snapshot-editor <in.png> <out.png> --thumbnail`: the floating thumbnail (with hover buttons) on a desktop.
    static func snapshotThumbnail(image: CGImage, scale: CGFloat, to url: URL) -> Int32 {
        let t = ShotThumbnail.show(image: image, scale: scale, fileURL: nil, hide: .manual, animated: false)
        let content = t.snapshotContent(hover: true)
        let bg = NSView(frame: CGRect(x: 0, y: 0, width: content.bounds.width + 80, height: content.bounds.height + 60))
        bg.wantsLayer = true
        bg.layer?.backgroundColor = NSColor(calibratedRed: 0.32, green: 0.45, blue: 0.6, alpha: 1).cgColor
        content.removeFromSuperview()
        content.setFrameOrigin(CGPoint(x: 64, y: 16))
        bg.addSubview(content)
        let win = NSWindow(contentRect: bg.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = bg
        let r = write2x(bg, to: url)
        t.dismiss(animated: false)
        return r
    }

    /// Captures the display under the mouse through the real pipeline (ScreenCaptureKit) and reports sizes.
    /// Used as `WinLife --snapshot-editor capture …` (any input path ending in "/capture" or named "capture").
    static func captureForSnapshot() -> (CGImage, CGFloat)? {
        for s in NSScreen.screens {
            print("screen \(Int(s.frame.width))×\(Int(s.frame.height)) pt × \(s.backingScaleFactor) = "
                  + "\(Int(s.frame.width * s.backingScaleFactor))×\(Int(s.frame.height * s.backingScaleFactor)) px")
        }
        let frames = ScreenCapture.screenFrames()
        var result: [DisplayShot]?
        var failure: Error?
        Task {
            do { result = try await ScreenCapture.captureDisplays(frames: frames) } catch { failure = error }
        }
        let deadline = Date().addingTimeInterval(10)
        while result == nil, failure == nil, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        if let failure { print("capture failed: \(failure.localizedDescription)"); return nil }
        guard let shots = result else { return nil }
        for s in shots { print("captured display \(s.displayID): \(s.image.width)×\(s.image.height) px, scale \(s.scale)") }
        let id = Displays.screenUnderCursor.flatMap(ScreenCapture.displayID(of:))
        guard let shot = shots.first(where: { $0.displayID == id }) ?? shots.first else { return nil }
        return (shot.image, shot.scale)
    }

    /// PNG → image + pixels-per-point (from the file's DPI: 144 dpi = 2x).
    static func loadImage(_ url: URL) -> (CGImage, CGFloat)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let dpi = (props?[kCGImagePropertyDPIWidth] as? Double) ?? 72
        return (img, max(1, CGFloat((dpi / 72).rounded())))
    }

    /// One of each annotation, placed relative to the image (pixels).
    static func demoAnnotations(size: CGSize, scale: CGFloat) -> [Annotation] {
        let w = size.width, h = size.height
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: w * x, y: h * y) }
        let stroke = EditorCanvas.defaultStroke * scale
        var list: [Annotation] = [
            Annotation(kind: .arrow, points: [p(0.18, 0.62), p(0.34, 0.42)], color: .red, width: stroke),
            // Starts on the image and ends outside it: the canvas (and the export) grow to include it.
            Annotation(kind: .arrow, points: [p(0.86, 0.80), p(1.10, 1.12)], color: .red, width: stroke),
            Annotation(kind: .rectangle, points: [p(0.42, 0.18), p(0.62, 0.32)], color: .red, width: stroke),
            Annotation(kind: .ellipse, points: [p(0.66, 0.2), p(0.82, 0.34)], color: .red, width: stroke),
            Annotation(kind: .highlighter, points: [p(0.42, 0.40), p(0.70, 0.44)], color: .yellow, width: stroke),
            Annotation(kind: .pixelate, points: [p(0.42, 0.50), p(0.62, 0.66)], width: stroke),
            Annotation(kind: .spotlight, points: [p(0.66, 0.50), p(0.86, 0.66)], width: stroke),
        ]
        for (i, pt) in [p(0.40, 0.16), p(0.64, 0.48), p(0.20, 0.75)].enumerated() {
            var m = Annotation(kind: .marker, points: [pt], color: .red, width: stroke, size: EditorCanvas.markerRadius(stroke: EditorCanvas.defaultStroke, scale: scale))
            m.number = i + 1
            list.append(m)
        }
        let fs = EditorCanvas.fontSize(stroke: EditorCanvas.defaultStroke, scale: scale)
        let text = "Testo di esempio"
        list.append(Annotation(kind: .text, points: [p(0.08, 0.82)], color: .red, width: stroke, text: text, size: fs,
                               textSize: AnnotationRenderer.measure(text, size: fs, bold: true)))
        return list
    }
}
