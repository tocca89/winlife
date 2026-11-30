import CoreGraphics
import Vision

/// Text and QR/barcode recognition with Vision, in one pass over the image.
nonisolated enum OCR {
    /// Explicit languages: automatic language detection adds work on every request.
    static let languages = ["it-IT", "en-US", "es-ES"]

    enum Result: Equatable, Sendable {
        case barcode(String)
        case text(String)
        case nothing
    }

    /// `perform` blocks, so it runs on GCD rather than the cooperative pool (CONCURRENCY.md).
    static func recognize(_ image: CGImage) async throws -> Result {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Result, Error>) in
            DispatchQueue.global(qos: .userInteractive).async {
                do { cont.resume(returning: try recognizeAll(image)) } catch { cont.resume(throwing: error) }
            }
        }
    }

    /// Barcodes win over text (a QR code's payload is what the user wants).
    static func recognizeAll(_ image: CGImage) throws -> Result {
        let text = textRequest()
        let codes = VNDetectBarcodesRequest()
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([text, codes])
        if let payload = (codes.results ?? []).compactMap(\.payloadStringValue).first(where: { !$0.isEmpty }) {
            return .barcode(payload)
        }
        let s = lines(from: text)
        return s.isEmpty ? .nothing : .text(s)
    }

    /// Pixel rects (top-left origin) of personal data found in the image: e-mails, phone and card numbers,
    /// IBANs, IP addresses. Runs on GCD (Vision's `perform` blocks).
    static func personalInfoBoxes(_ image: CGImage) async throws -> [CGRect] {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[CGRect], Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do { cont.resume(returning: try personalInfoBoxesSync(image)) } catch { cont.resume(throwing: error) }
            }
        }
    }

    static func personalInfoBoxesSync(_ image: CGImage) throws -> [CGRect] {
        let req = textRequest()
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([req])
        let w = CGFloat(image.width), h = CGFloat(image.height)
        var out: [CGRect] = []
        for o in req.results ?? [] {
            guard let c = o.topCandidates(1).first else { continue }
            for r in PersonalInfo.matches(in: c.string) {
                guard let box = try? c.boundingBox(for: r)?.boundingBox else { continue }
                // Normalized, y-up → pixels, y-down, with a little padding.
                let rect = CGRect(x: box.minX * w, y: (1 - box.maxY) * h, width: box.width * w, height: box.height * h)
                out.append(rect.insetBy(dx: -rect.height * 0.15, dy: -rect.height * 0.15).integral)
            }
        }
        return out
    }

    /// Text only (tests and timing).
    static func recognizeSync(_ image: CGImage) throws -> String {
        let req = textRequest()
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([req])
        return lines(from: req)
    }

    private static func textRequest() -> VNRecognizeTextRequest {
        let req = VNRecognizeTextRequest()
        req.revision = VNRecognizeTextRequest.currentRevision
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true
        req.automaticallyDetectsLanguage = false
        req.recognitionLanguages = languages
        return req
    }

    private static func lines(from req: VNRecognizeTextRequest) -> String {
        lines(from: (req.results ?? []).compactMap { o in o.topCandidates(1).first.map { ($0.string, o.boundingBox) } })
    }

    /// Orders recognized lines top to bottom (Vision's boxes are normalized, y-up).
    static func lines(from items: [(String, CGRect)]) -> String {
        items.sorted { a, b in
            abs(a.1.midY - b.1.midY) > min(a.1.height, b.1.height) / 2 ? a.1.midY > b.1.midY : a.1.minX < b.1.minX
        }.map(\.0).joined(separator: "\n")
    }
}
