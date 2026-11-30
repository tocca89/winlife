import Foundation

/// Minimal Office Open XML spreadsheet writer (no dependencies): one sheet, inline strings, numbers as numbers,
/// bold first row, columns sized to their content. An .xlsx is a zip of a few XML parts, packed with /usr/bin/zip.
nonisolated enum XLSXWriter {
    /// `decimalComma`: also read "12,5" as a number (European CSVs separated by ";").
    static func write(_ rows: [[String]], to out: URL, decimalComma: Bool = false) throws {
        let dir = try Engine.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let files: [String: String] = [
            "[Content_Types].xml": contentTypes,
            "_rels/.rels": rootRels,
            "xl/workbook.xml": workbook,
            "xl/_rels/workbook.xml.rels": workbookRels,
            "xl/styles.xml": styles,
            "xl/worksheets/sheet1.xml": sheet(rows, decimalComma: decimalComma),
        ]
        for (path, xml) in files {
            let u = dir.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try xml.write(to: u, atomically: true, encoding: .utf8)
        }
        let tmpZip = dir.appendingPathComponent("out.xlsx")
        // [Content_Types].xml first, as Excel expects; -X drops macOS extra attributes.
        try Shell.run("/usr/bin/zip", ["-X", "-q", "-r", tmpZip.path, "[Content_Types].xml", "_rels", "xl"], cwd: dir)
        try? FileManager.default.removeItem(at: out)
        try FileManager.default.moveItem(at: tmpZip, to: out)
    }

    // MARK: Cells

    /// Column letters: 0 → A, 25 → Z, 26 → AA.
    static func column(_ i: Int) -> String {
        var n = i + 1, s = ""
        while n > 0 {
            let r = (n - 1) % 26
            s = String(UnicodeScalar(65 + r)!) + s
            n = (n - 1) / 26
        }
        return s
    }

    /// The numeric value to store, or nil to keep the text (codes like "00123" or "+39…" stay text).
    static func number(_ s: String, decimalComma: Bool) -> String? {
        var t = s.trimmingCharacters(in: .whitespaces)
        if decimalComma, t.range(of: #"^-?\d+,\d+$"#, options: .regularExpression) != nil {
            t = t.replacingOccurrences(of: ",", with: ".")
        }
        guard t.range(of: #"^-?(0|[1-9]\d{0,14})(\.\d+)?$"#, options: .regularExpression) != nil else { return nil }
        return t
    }

    static func escape(_ s: String) -> String {
        var out = ""
        for ch in s.unicodeScalars {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "\t", "\n", "\r": out.unicodeScalars.append(ch)
            default:
                // XML 1.0 forbids other control characters.
                if ch.value >= 0x20 { out.unicodeScalars.append(ch) }
            }
        }
        return out
    }

    static func sheet(_ rows: [[String]], decimalComma: Bool) -> String {
        let colCount = rows.map(\.count).max() ?? 0
        var widths = Array(repeating: 8, count: colCount)
        for r in rows { for (i, v) in r.enumerated() { widths[i] = min(60, max(widths[i], v.count + 2)) } }

        var x = #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>"# + "\n"
        x += #"<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">"#
        if rows.count > 1 {
            x += #"<sheetViews><sheetView workbookViewId="0"><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews>"#
        }
        if colCount > 0 {
            x += "<cols>"
            for (i, w) in widths.enumerated() { x += #"<col min="\#(i + 1)" max="\#(i + 1)" width="\#(w)" customWidth="1"/>"# }
            x += "</cols>"
        }
        x += "<sheetData>"
        for (ri, row) in rows.enumerated() {
            x += #"<row r="\#(ri + 1)">"#
            let style = ri == 0 && rows.count > 1 ? #" s="1""# : ""
            for (ci, v) in row.enumerated() where !v.isEmpty {
                let ref = "\(column(ci))\(ri + 1)"
                if let n = number(v, decimalComma: decimalComma) {
                    x += #"<c r="\#(ref)"\#(style)><v>\#(n)</v></c>"#
                } else {
                    x += #"<c r="\#(ref)" t="inlineStr"\#(style)><is><t xml:space="preserve">\#(escape(v))</t></is></c>"#
                }
            }
            x += "</row>"
        }
        return x + "</sheetData></worksheet>"
    }

    // MARK: Fixed parts

    static let contentTypes = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/></Types>
    """
    static let rootRels = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>
    """
    static let workbook = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="Foglio1" sheetId="1" r:id="rId1"/></sheets></workbook>
    """
    static let workbookRels = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/></Relationships>
    """
    static let styles = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><fonts count="2"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><name val="Calibri"/></font></fonts><fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills><borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="2"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/></cellXfs></styleSheet>
    """
}
