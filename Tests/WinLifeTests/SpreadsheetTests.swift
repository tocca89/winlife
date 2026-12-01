import Foundation
import Testing
@testable import WinLife

@Suite struct XLSXReaderTests {
    private func tmp() throws -> URL { try Engine.tempDir() }

    @Test func roundTripsOwnWriter() throws {
        let dir = try tmp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("t.xlsx")
        let rows = [["Name", "Price", "Note"], ["Apple", "1.5", "red, sweet"], ["Pear", "12", ""]]
        try XLSXWriter.write(rows, to: out, decimalComma: false)
        let sheets = try XLSXReader.read(out)
        #expect(sheets.count == 1)
        #expect(sheets[0].rows == rows)
    }

    @Test func parsesSharedStringsDatesSparseCellsAndSheets() throws {
        let dir = try tmp()
        defer { try? FileManager.default.removeItem(at: dir) }
        func put(_ path: String, _ s: String) throws {
            let u = dir.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try s.write(to: u, atomically: true, encoding: .utf8)
        }
        let ns = "xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\""
        let r = "xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\""
        try put("xl/workbook.xml", "<workbook \(ns) \(r)><sheets><sheet name=\"Dati\" sheetId=\"1\" r:id=\"rId1\"/><sheet name=\"Altro\" sheetId=\"2\" r:id=\"rId2\"/></sheets></workbook>")
        try put("xl/_rels/workbook.xml.rels", "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Target=\"worksheets/sheet1.xml\" Type=\"x\"/><Relationship Id=\"rId2\" Target=\"/xl/worksheets/sheet2.xml\" Type=\"x\"/></Relationships>")
        try put("xl/sharedStrings.xml", "<sst \(ns)><si><t>Città</t></si><si><r><t>Ro</t></r><r><t>ma</t></r></si></sst>")
        try put("xl/styles.xml", "<styleSheet \(ns)><numFmts><numFmt numFmtId=\"164\" formatCode=\"dd/mm/yyyy\"/></numFmts><cellXfs><xf numFmtId=\"0\"/><xf numFmtId=\"164\"/><xf numFmtId=\"4\"/></cellXfs></styleSheet>")
        try put("xl/worksheets/sheet1.xml", """
        <worksheet \(ns)><sheetData>
        <row r="1"><c r="A1" t="s"><v>0</v></c><c r="C1" t="inlineStr"><is><t>Quando</t></is></c></row>
        <row r="3"><c r="A3" t="s"><v>1</v></c><c r="B3"><v>0.1</v></c><c r="C3" s="1"><v>45658</v></c><c r="D3" t="b"><v>1</v></c><c r="E3" s="2"><v>1234.5</v></c></row>
        </sheetData></worksheet>
        """)
        try put("xl/worksheets/sheet2.xml", "<worksheet \(ns)><sheetData><row><c><f>1+1</f><v>2</v></c><c t=\"str\"><v>ok</v></c></row></sheetData></worksheet>")

        let sheets = try XLSXReader.read(unpacked: dir)
        #expect(sheets.map(\.name) == ["Dati", "Altro"])
        #expect(sheets[0].rows == [
            ["Città", "", "Quando", "", ""],
            ["", "", "", "", ""],
            ["Roma", "0.1", "2025-01-01", "TRUE", "1234.5"],
        ])
        #expect(sheets[1].rows == [["2", "ok"]])
    }

    @Test func columnLetters() {
        #expect(XLSXReader.columnIndex("A1") == 0)
        #expect(XLSXReader.columnIndex("Z9") == 25)
        #expect(XLSXReader.columnIndex("AA3") == 26)
        #expect(XLSXReader.columnIndex("XFD1") == 16383)
        #expect(XLSXReader.columnIndex("12") == nil)
    }

    @Test func numberAndDateFormatting() {
        #expect(SpreadsheetText.number(3) == "3")
        #expect(SpreadsheetText.number(0.1 + 0.2) == "0.3")
        #expect(SpreadsheetText.number(-2.50) == "-2.5")
        #expect(SpreadsheetText.dateKind(formatID: 14, code: nil) == .date)
        #expect(SpreadsheetText.dateKind(formatID: 164, code: "[$-410]d mmmm yyyy") == .date)
        #expect(SpreadsheetText.dateKind(formatID: 165, code: "#,##0.00\" m\"") == nil)
        #expect(SpreadsheetText.dateKind(formatID: 166, code: "[h]:mm:ss") == .time)
        #expect(SpreadsheetText.date(1, kind: .date, date1904: false) == "1900-01-01")
        #expect(SpreadsheetText.date(61, kind: .date, date1904: false) == "1900-03-01")
        #expect(SpreadsheetText.date(45658.5, kind: .dateTime, date1904: false) == "2025-01-01 12:00")
        #expect(SpreadsheetText.date(0, kind: .date, date1904: true) == "1904-01-01")
    }
}

@Suite struct SpreadsheetOpsTests {
    private let two = [
        SpreadsheetSheet(name: "A", rows: [["k", "v"], ["x", "1"]]),
        SpreadsheetSheet(name: "B/2", rows: [["h"], ["<b>"]]),
    ]

    @Test func jsonKeysSheetsByName() throws {
        let json = SpreadsheetOps.toJSON(two)
        let obj = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: [[String: String]]]
        #expect(obj?["A"] == [["k": "x", "v": "1"]])
        #expect(obj?["B/2"] == [["h": "<b>"]])
        let single = try JSONSerialization.jsonObject(with: Data(SpreadsheetOps.toJSON([two[0]]).utf8)) as? [[String: String]]
        #expect(single == [["k": "x", "v": "1"]])
    }

    @Test func htmlEscapesAndHeadsSheets() {
        let html = SpreadsheetOps.toHTML(two)
        #expect(html.contains("<h2>A</h2>"))
        #expect(html.contains("&lt;b&gt;"))
        #expect(!SpreadsheetOps.toHTML([two[0]]).contains("<h2>"))
    }

    @Test func safeFileNames() {
        #expect(SpreadsheetOps.safeName("B/2") == "B-2")
        #expect(SpreadsheetOps.safeName("  ") == "Sheet")
    }

    @Test func spreadsheetCategoryOffersConversions() {
        let u = URL(fileURLWithPath: "/tmp/a.xlsx")
        #expect(FileKinds.category(u) == .spreadsheet)
        #expect(FileKinds.category(URL(fileURLWithPath: "/tmp/a.XLS")) == .spreadsheet)
        let titles = Catalog.items(.convert, for: [u]).map(\.title)
        #expect(titles.contains("CSV") && titles.contains("JSON") && titles.contains("PDF"))
        #expect(!titles.contains("Excel")) // same format hidden
        #expect(Catalog.items(.convert, for: [URL(fileURLWithPath: "/tmp/a.xls")]).map(\.title).contains("Excel"))
    }
}
