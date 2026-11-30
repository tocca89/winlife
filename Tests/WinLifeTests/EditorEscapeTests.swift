import AppKit
import Testing
@testable import WinLife

private func escEvent() -> NSEvent {
    NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                     characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53)!
}

private func blankImage() -> CGImage {
    let ctx = CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
    return ctx.makeImage()!
}

@Test func escWithNothingInProgressClosesTheEditor() {
    _ = NSApplication.shared
    let c = EditorWindowController.makeOffscreen(image: blankImage(), scale: 1)
    var closed = false
    c.canvas.onEscapeClose = { closed = true }
    c.canvas.keyDown(with: escEvent())
    #expect(closed)
}
