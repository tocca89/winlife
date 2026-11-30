import CoreGraphics
import Vision

/// Text recognition with Vision (accurate, language correction, it/en/es + automatic detection).
nonisolated enum OCR {
    static let languages = ["it-IT", "en-US", "es-ES"]

    /// `perform` blocks, so it runs on GCD rather than the cooperative pool (CONCURRENCY.md).
    static func recognize(_ image: CGImage) async throws -> String {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do { cont.resume(returning: try recognizeSync(image)) } catch { cont.resume(throwing: error) }
            }
        }
    }

    static func recognizeSync(_ image: CGImage) throws -> String {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true
        req.automaticallyDetectsLanguage = true
        let supported = (try? req.supportedRecognitionLanguages()) ?? []
        req.recognitionLanguages = languages.filter { supported.isEmpty || supported.contains($0) }
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([req])
        let obs = req.results ?? []
        return lines(from: obs.compactMap { o in o.topCandidates(1).first.map { ($0.string, o.boundingBox) } })
    }

    /// Orders recognized lines top to bottom (Vision's boxes are normalized, y-up).
    static func lines(from items: [(String, CGRect)]) -> String {
        items.sorted { a, b in
            abs(a.1.midY - b.1.midY) > min(a.1.height, b.1.height) / 2 ? a.1.midY > b.1.midY : a.1.minX < b.1.minX
        }.map(\.0).joined(separator: "\n")
    }
}
