import Foundation

/// Reads .xlsx / .xlsm workbooks (Office Open XML): the zip is unpacked with /usr/bin/ditto into a temporary
/// folder, then workbook, relationships, shared strings, styles (for dates) and each worksheet are parsed with
/// XMLDocument. Cells come back as display text.
nonisolated enum XLSXReader {
    static func read(_ url: URL) throws -> [SpreadsheetSheet] {
        let dir = try Engine.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        do { try Shell.run("/usr/bin/ditto", ["-x", "-k", url.path, dir.path]) } catch {
            throw OpError(L("File Excel non valido o danneggiato"))
        }
        return try read(unpacked: dir)
    }

    /// Parses an already unpacked workbook folder (also used by tests).
    static func read(unpacked dir: URL) throws -> [SpreadsheetSheet] {
        func doc(_ path: String) -> XMLDocument? {
            let u = dir.appendingPathComponent(path)
            guard let data = try? Data(contentsOf: u) else { return nil }
            return try? XMLDocument(data: data, options: [])
        }
        guard let workbook = doc("xl/workbook.xml") else { throw OpError(L("File Excel non valido o danneggiato")) }
        let rels = doc("xl/_rels/workbook.xml.rels")
        var targets: [String: String] = [:]
        for r in (try? rels?.nodes(forXPath: "//*[local-name()='Relationship']")) ?? [] {
            guard let e = r as? XMLElement, let id = e.attribute(forName: "Id")?.stringValue,
                  let t = e.attribute(forName: "Target")?.stringValue else { continue }
            targets[id] = t
        }
        let shared = sharedStrings(doc("xl/sharedStrings.xml"))
        let styles = DateStyles(doc("xl/styles.xml"))
        let date1904 = ((try? workbook.nodes(forXPath: "//*[local-name()='workbookPr']"))?.first as? XMLElement)?
            .attribute(forName: "date1904")?.stringValue.map { $0 == "1" || $0 == "true" } ?? false

        var sheets: [SpreadsheetSheet] = []
        for s in (try? workbook.nodes(forXPath: "//*[local-name()='sheet']")) ?? [] {
            guard let e = s as? XMLElement else { continue }
            let name = e.attribute(forName: "name")?.stringValue ?? "Sheet\(sheets.count + 1)"
            let rid = e.attributes?.first { $0.localName == "id" }?.stringValue ?? ""
            guard var target = targets[rid] else { continue }
            if target.hasPrefix("/") { target.removeFirst() } else { target = "xl/" + target }
            guard let sheetDoc = doc(target) else { continue } // chart sheets etc. have no worksheet XML
            sheets.append(SpreadsheetSheet(name: name, rows: rows(sheetDoc, shared: shared, styles: styles, date1904: date1904)))
        }
        guard !sheets.isEmpty else { throw OpError(L("Il file Excel non contiene fogli")) }
        return sheets
    }

    // MARK: Parts

    private static func sharedStrings(_ d: XMLDocument?) -> [String] {
        guard let d else { return [] }
        return ((try? d.nodes(forXPath: "//*[local-name()='si']")) ?? []).map { si in
            // Plain <t> or rich-text runs <r><t>; phonetic hints <rPh> are skipped.
            ((try? si.nodes(forXPath: "./*[local-name()='t'] | ./*[local-name()='r']/*[local-name()='t']")) ?? [])
                .map { $0.stringValue ?? "" }.joined()
        }
    }

    private static func rows(_ d: XMLDocument, shared: [String], styles: DateStyles, date1904: Bool) -> [[String]] {
        var grid: [Int: [Int: String]] = [:]
        var maxRow = -1, maxCol = -1
        var nextRow = 0
        for r in (try? d.nodes(forXPath: "//*[local-name()='sheetData']/*[local-name()='row']")) ?? [] {
            guard let row = r as? XMLElement else { continue }
            let rIndex = (row.attribute(forName: "r")?.stringValue).flatMap(Int.init).map { $0 - 1 } ?? nextRow
            nextRow = rIndex + 1
            var nextCol = 0
            for case let c as XMLElement in row.children ?? [] where c.localName == "c" {
                let ref = c.attribute(forName: "r")?.stringValue
                let col = ref.flatMap(columnIndex) ?? nextCol
                nextCol = col + 1
                let value = cellText(c, shared: shared, styles: styles, date1904: date1904)
                guard !value.isEmpty, rIndex >= 0, rIndex < 1_048_576, col < 16_384 else { continue }
                grid[rIndex, default: [:]][col] = value
                maxRow = max(maxRow, rIndex)
                maxCol = max(maxCol, col)
            }
        }
        guard maxRow >= 0 else { return [] }
        return (0...maxRow).map { r in (0...maxCol).map { grid[r]?[$0] ?? "" } }
    }

    private static func cellText(_ c: XMLElement, shared: [String], styles: DateStyles, date1904: Bool) -> String {
        let type = c.attribute(forName: "t")?.stringValue ?? "n"
        func child(_ name: String) -> XMLElement? { c.children?.first { ($0 as? XMLElement)?.localName == name } as? XMLElement }
        let v = child("v")?.stringValue ?? ""
        switch type {
        case "s": return Int(v).flatMap { $0 >= 0 && $0 < shared.count ? shared[$0] : nil } ?? ""
        case "inlineStr":
            return ((try? c.nodes(forXPath: ".//*[local-name()='t']")) ?? []).map { $0.stringValue ?? "" }.joined()
        case "str", "e": return v
        case "b": return v == "1" ? "TRUE" : "FALSE"
        default:
            guard let n = Double(v) else { return v }
            let style = (c.attribute(forName: "s")?.stringValue).flatMap(Int.init) ?? 0
            if let kind = styles.dateKind(style) { return SpreadsheetText.date(n, kind: kind, date1904: date1904) }
            return SpreadsheetText.number(n)
        }
    }

    /// "B12" → 1, "AA3" → 26.
    static func columnIndex(_ ref: String) -> Int? {
        var n = 0, any = false
        for ch in ref.unicodeScalars {
            guard ch.value >= 65 && ch.value <= 90 else { break }
            n = n * 26 + Int(ch.value - 64); any = true
        }
        return any ? n - 1 : nil
    }

    /// Which cell styles (xf index) are dates/times.
    struct DateStyles {
        private var kinds: [Int: SpreadsheetText.DateKind] = [:]

        init(_ d: XMLDocument?) {
            guard let d else { return }
            var custom: [Int: String] = [:]
            for f in (try? d.nodes(forXPath: "//*[local-name()='numFmt']")) ?? [] {
                guard let e = f as? XMLElement, let id = (e.attribute(forName: "numFmtId")?.stringValue).flatMap(Int.init),
                      let code = e.attribute(forName: "formatCode")?.stringValue else { continue }
                custom[id] = code
            }
            let xfs = (try? d.nodes(forXPath: "//*[local-name()='cellXfs']/*[local-name()='xf']")) ?? []
            for (i, x) in xfs.enumerated() {
                guard let e = x as? XMLElement, let id = (e.attribute(forName: "numFmtId")?.stringValue).flatMap(Int.init) else { continue }
                if let k = SpreadsheetText.dateKind(formatID: id, code: custom[id]) { kinds[i] = k }
            }
        }

        func dateKind(_ style: Int) -> SpreadsheetText.DateKind? { kinds[style] }
    }
}

/// Shared number/date formatting for both readers.
nonisolated enum SpreadsheetText {
    enum DateKind: Sendable { case date, dateTime, time }

    /// Excel "General" style, shared with the .xls reader so both formats print numbers the same way.
    static func number(_ n: Double) -> String { n.isFinite ? XLSReader.numberText(n) : "" }

    /// Built-in date formats (14–22, 45–47) or a custom code with date/time tokens outside quotes and brackets.
    static func dateKind(formatID: Int, code: String?) -> DateKind? {
        switch formatID {
        case 14...17: return .date
        case 18...21, 45...47: return .time
        case 22: return .dateTime
        default: break
        }
        guard let code else { return nil }
        var stripped = "", inQuote = false, inBracket = false, escaped = false
        for ch in code {
            if escaped { escaped = false; continue }
            switch ch {
            case "\\": escaped = true
            case "\"": inQuote.toggle()
            case "[": if !inQuote { inBracket = true }
            case "]": if !inQuote { inBracket = false }
            default: if !inQuote && !inBracket { stripped.append(ch) }
            }
        }
        let s = stripped.lowercased()
        let hasDate = s.contains("y") || s.contains("d") || (s.contains("m") && !s.contains("h") && !s.contains("s"))
        let hasTime = s.contains("h") || s.contains("s")
        if hasDate && hasTime { return .dateTime }
        if hasDate { return .date }
        if hasTime { return .time }
        return nil
    }

    /// Excel serial → text. 1900 system: day 1 = 1900-01-01 with the fake 1900-02-29 (serial 60).
    static func date(_ serial: Double, kind: DateKind, date1904: Bool) -> String {
        var days = serial
        if !date1904 && days < 61 { days += 1 } // before the phantom 29 Feb 1900
        let base = date1904 ? DateComponents(year: 1904, month: 1, day: 1) : DateComponents(year: 1899, month: 12, day: 30)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        guard let origin = cal.date(from: base) else { return number(serial) }
        let d = origin.addingTimeInterval((days * 86_400).rounded())
        let f = DateFormatter()
        f.calendar = cal
        f.timeZone = cal.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        switch kind {
        case .date: f.dateFormat = "yyyy-MM-dd"
        case .dateTime: f.dateFormat = "yyyy-MM-dd HH:mm"
        case .time: f.dateFormat = "HH:mm:ss"
        }
        return f.string(from: d)
    }
}
