import Foundation
import Testing
@testable import WinLife

@Test func xlsxColumnLetters() {
    #expect(XLSXWriter.column(0) == "A")
    #expect(XLSXWriter.column(25) == "Z")
    #expect(XLSXWriter.column(26) == "AA")
    #expect(XLSXWriter.column(701) == "ZZ")
    #expect(XLSXWriter.column(702) == "AAA")
}

@Test func xlsxNumbersKeepCodesAsText() {
    #expect(XLSXWriter.number("42", decimalComma: false) == "42")
    #expect(XLSXWriter.number("-3.5", decimalComma: false) == "-3.5")
    #expect(XLSXWriter.number("00123", decimalComma: false) == nil)   // product code: stays text
    #expect(XLSXWriter.number("+39 333", decimalComma: false) == nil)
    #expect(XLSXWriter.number("12,5", decimalComma: false) == nil)
    #expect(XLSXWriter.number("12,5", decimalComma: true) == "12.5")
}

@Test func xlsxSheetEscapesAndStylesHeader() {
    let xml = XLSXWriter.sheet([["Nome", "Prezzo"], ["A&B <x>", "9.90"]], decimalComma: false)
    #expect(xml.contains(#"<c r="A1" t="inlineStr" s="1">"#))
    #expect(xml.contains("A&amp;B &lt;x&gt;"))
    #expect(xml.contains(#"<c r="B2"><v>9.90</v></c>"#))
    #expect(xml.contains(#"state="frozen""#))
}

@Test func xlsxFileIsAValidZipPackage() throws {
    let out = FileManager.default.temporaryDirectory.appendingPathComponent("winlife-test-\(UUID().uuidString).xlsx")
    defer { try? FileManager.default.removeItem(at: out) }
    try XLSXWriter.write([["a", "b"], ["1", "2"]], to: out)
    let listing = try Shell.run("/usr/bin/unzip", ["-l", out.path])
    for part in ["[Content_Types].xml", "_rels/.rels", "xl/workbook.xml", "xl/worksheets/sheet1.xml", "xl/styles.xml"] {
        #expect(listing.contains(part))
    }
}
