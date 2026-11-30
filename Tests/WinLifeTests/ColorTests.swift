import Testing
import Foundation
@testable import WinLife

@Test func hexToRgbAndHsl() throws {
    let c = try #require(ColorValue(hex: "#FF5733"))
    #expect(c.string(.rgb) == "rgb(255, 87, 51)")
    #expect(c.string(.hsl) == "hsl(11, 100%, 60%)")
    #expect(c.string(.hex) == "#FF5733")
    #expect(c.string(.hex, uppercaseHex: false) == "#ff5733")
}

@Test func whiteAndBlack() {
    let w = ColorValue(r: 1, g: 1, b: 1), k = ColorValue(r: 0, g: 0, b: 0)
    #expect(w.string(.hex) == "#FFFFFF")
    #expect(w.string(.hsl) == "hsl(0, 0%, 100%)")
    #expect(k.string(.hsl) == "hsl(0, 0%, 0%)")
    #expect(abs(w.oklch.l - 1) < 0.001)
    #expect(k.oklch.l < 0.001)
    #expect(w.string(.cmyk) == "cmyk(0%, 0%, 0%, 0%)")
    #expect(k.string(.cmyk) == "cmyk(0%, 0%, 0%, 100%)")
}

@Test func pureRedOKLCH() {
    let o = ColorValue(r: 1, g: 0, b: 0).oklch
    #expect(abs(o.l - 0.628) < 0.002)
    #expect(abs(o.c - 0.258) < 0.002)
    #expect(abs(o.h - 29.2) < 0.3)
}

@Test func cmykOfPrimaries() {
    #expect(ColorValue(r: 1, g: 0, b: 0).string(.cmyk) == "cmyk(0%, 100%, 100%, 0%)")
    #expect(ColorValue(r: 0, g: 1, b: 0).string(.cmyk) == "cmyk(100%, 0%, 100%, 0%)")
    #expect(ColorValue(r: 0, g: 0, b: 1).string(.cmyk) == "cmyk(100%, 100%, 0%, 0%)")
}

@Test func roundsInsteadOfTruncating() {
    // 0.999 * 255 = 254.7 → 255 (truncation would give 254)
    #expect(ColorValue(r: 0.999, g: 0, b: 0).string(.hex) == "#FF0000")
    #expect(ColorValue(hex: "zzz") == nil)
}
