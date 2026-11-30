import AppKit
import ImageIO
import UniformTypeIdentifiers

/// PNG encoding, pasteboard and file output for captures.
enum ShotOutput {
    /// PNG data; the DPI tag (72 × scale) makes Retina captures open at their point size in Preview.
    static func png(_ image: CGImage, scale: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        let dpi = 72 * max(1, scale)
        CGImageDestinationAddImage(dest, image, [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    static func copy(_ image: CGImage, scale: CGFloat) {
        guard let data = png(image, scale: scale) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(data, forType: .png)
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = CGSize(width: CGFloat(image.width) / max(1, scale), height: CGFloat(image.height) / max(1, scale))
        if let tiff = rep.tiffRepresentation { pb.setData(tiff, forType: .tiff) }
    }

    /// Saves into the configured folder with the default name. Returns the file URL.
    @discardableResult
    static func saveToFolder(_ image: CGImage, scale: CGFloat) -> URL? {
        let folder = ShotPrefs.folder
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = ShotGeometry.uniqueURL(in: folder, name: ShotGeometry.fileName(for: Date())) {
                FileManager.default.fileExists(atPath: $0.path)
            }
            try write(image, scale: scale, to: url)
            return url
        } catch {
            HUD.shared.failure(L("Impossibile salvare lo screenshot: %@", error.localizedDescription))
            return nil
        }
    }

    static func write(_ image: CGImage, scale: CGFloat, to url: URL) throws {
        guard let data = png(image, scale: scale) else { throw OpError(L("Codifica PNG non riuscita")) }
        try data.write(to: url, options: .atomic)
    }

    static func playShutter() {
        guard ShotPrefs.playSound else { return }
        let path = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif"
        let s = FileManager.default.fileExists(atPath: path) ? NSSound(contentsOfFile: path, byReference: true) : NSSound(named: "Tink")
        s?.play()
    }
}
