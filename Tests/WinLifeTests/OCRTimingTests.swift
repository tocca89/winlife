import CoreGraphics
import CoreImage
import CoreText
import Foundation
import Testing
@testable import WinLife

/// Renders a paragraph like a 2x Retina screenshot of body text.
func syntheticTextImage(_ text: String, width: Int = 1400, fontSize: CGFloat = 26) -> CGImage? {
    let lines = text.components(separatedBy: "\n")
    let lineH = Int(fontSize * 1.5)
    let height = lineH * lines.count + 40
    guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let font = CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)
    for (i, l) in lines.enumerated() {
        let attrs: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font,
                                                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: l, attributes: attrs))
        ctx.textPosition = CGPoint(x: 20, y: CGFloat(height - 20 - (i + 1) * lineH) + fontSize * 0.4)
        CTLineDraw(line, ctx)
    }
    return ctx.makeImage()
}

let ocrParagraph = """
Questa è una prova di riconoscimento del testo per WinLife.
The quick brown fox jumps over the lazy dog, 1234567890.
La cattura dello schermo viene letta con Vision in meno di un secondo.
El reconocimiento de texto funciona también en español.
"""

/// Proves the instant-recognition target (< 1 s for a paragraph, cold and warm) and prints the timings.
@Test func ocrTiming() throws {
    let img = try #require(syntheticTextImage(ocrParagraph))
    let c0 = Date()
    let cold = try OCR.recognizeAll(img)        // first request in the process: loads the models
    let coldTime = Date().timeIntervalSince(c0)
    let t0 = Date()
    let warm = try OCR.recognizeAll(img)
    let warmTime = Date().timeIntervalSince(t0)
    print(String(format: "OCR_TIMING cold %.3f s, warm %.3f s", coldTime, warmTime))
    #expect(cold == warm)
    guard case .text(let text) = warm else { Issue.record("no text"); return }
    #expect(text.contains("quick brown fox"))
    #expect(text.contains("riconoscimento"))
    #expect(text.components(separatedBy: "\n").count == 4)
    #expect(coldTime < 1.0)
    #expect(warmTime < 1.0)
}

@Test func qrCodeWinsOverText() throws {
    let payload = "https://example.com/winlife?q=1"
    let f = try #require(CIFilter(name: "CIQRCodeGenerator"))
    f.setValue(Data(payload.utf8), forKey: "inputMessage")
    let qr = try #require(f.outputImage).transformed(by: CGAffineTransform(scaleX: 8, y: 8))
    // White margin around the code (quiet zone).
    let canvas = CIImage(color: .white).cropped(to: qr.extent.insetBy(dx: -40, dy: -40))
    let img = try #require(CIContext().createCGImage(qr.composited(over: canvas), from: canvas.extent))
    #expect(try OCR.recognizeAll(img) == .barcode(payload))
}

@Test func personalInfoBoxesFoundInImage() throws {
    let img = try #require(syntheticTextImage("Contatto: mario.rossi@example.com\nNessun dato qui\nTelefono +39 333 123 4567"))
    let boxes = try OCR.personalInfoBoxesSync(img)
    #expect(boxes.count == 2)
    // Top-left origin: the e-mail (first line) is above the phone number (third line).
    if boxes.count == 2 {
        let sorted = boxes.sorted { $0.minY < $1.minY }
        #expect(sorted[0].maxY < sorted[1].minY)
        #expect(sorted.allSatisfy { $0.minX > 100 })          // the label before each value stays visible
    }
}
