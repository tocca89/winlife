import AppKit

/// Excel workbooks (.xlsx/.xlsm via XLSXReader, legacy .xls via XLSReader) → CSV, TSV, JSON, HTML, Markdown, PDF,
/// and .xls → .xlsx. Text formats write one file per sheet when the workbook has more than one non-empty sheet;
/// JSON, HTML and PDF keep all sheets in one file.
nonisolated enum SpreadsheetOps {
    static func read(_ url: URL) throws -> [SpreadsheetSheet] {
        let sheets: [SpreadsheetSheet]
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        // A zip signature means Office Open XML, whatever the extension says (renamed .xlsx files are common).
        if url.pathExtension.lowercased() == "xls", !data.starts(with: [0x50, 0x4B]) {
            sheets = try XLSReader.read(data)
        } else {
            sheets = try XLSXReader.read(url)
        }
        let nonEmpty = sheets.filter { !$0.rows.isEmpty }
        guard !nonEmpty.isEmpty else { throw OpError(L("Il file Excel non contiene dati")) }
        return nonEmpty
    }

    /// Characters not allowed (or awkward) in file names.
    static func safeName(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        let cleaned = s.unicodeScalars.map { bad.contains($0) ? "-" : String($0) }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Sheet" : String(cleaned.prefix(80))
    }

    /// One object per row (first row = header); several sheets → {"Sheet name": [...]}.
    static func toJSON(_ sheets: [SpreadsheetSheet]) -> String {
        if sheets.count == 1 { return TextOps.toJSON(sheets[0].rows) }
        let body = sheets.map { s in
            let arr = TextOps.toJSON(s.rows).trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\n", with: "\n  ")
            return "  " + TextOps.jsonString(s.name) + ": " + arr
        }
        return "{\n" + body.joined(separator: ",\n") + "\n}\n"
    }

    static func toHTML(_ sheets: [SpreadsheetSheet]) -> String {
        var h = "<!doctype html><meta charset=\"utf-8\"><style>body{font-family:-apple-system,sans-serif}"
            + "table{border-collapse:collapse;margin-bottom:24px}td,th{border:1px solid #ccc;padding:4px 8px;font-size:11px}"
            + "th{background:#f2f2f2}h2{font-size:15px}</style>\n"
        for s in sheets {
            if sheets.count > 1 { h += "<h2>\(Markdown.escape(s.name))</h2>\n" }
            h += "<table>\n"
            for (i, r) in s.rows.enumerated() {
                let tag = i == 0 ? "th" : "td"
                h += "<tr>" + r.map { "<\(tag)>\(Markdown.escape($0))</\(tag)>" }.joined() + "</tr>\n"
            }
            h += "</table>\n"
        }
        return h
    }

    static func toMarkdown(_ sheets: [SpreadsheetSheet]) -> String {
        if sheets.count == 1 { return TextOps.toMarkdown(sheets[0].rows) }
        return sheets.map { "## \($0.name)\n\n" + TextOps.toMarkdown($0.rows) }.joined(separator: "\n")
    }

    /// Writes one file per sheet (suffix = sheet name) or a single file.
    private static func perSheet(_ u: URL, ext: String, _ f: ([[String]]) -> String) throws -> [URL] {
        let sheets = try read(u)
        return try sheets.map { s in
            let out = Engine.output(for: u, ext: ext, suffix: sheets.count > 1 ? safeName(s.name) : nil)
            try f(s.rows).write(to: out, atomically: true, encoding: .utf8)
            return out
        }
    }

    static func convertItems() -> [WheelItem] {
        [
            WheelItem(title: "CSV", ext: "csv") { urls in
                try urls.flatMap { try perSheet($0, ext: "csv") { TextOps.serialize($0, sep: ",") } }
            },
            WheelItem(title: "JSON", ext: "json") { urls in
                try urls.map { u in
                    let out = Engine.output(for: u, ext: "json")
                    try toJSON(read(u)).write(to: out, atomically: true, encoding: .utf8)
                    return out
                }
            },
            WheelItem(title: "PDF", ext: "pdf") { urls in
                try urls.map { u in
                    let out = Engine.output(for: u, ext: "pdf")
                    try TablePDF.write(read(u), to: out)
                    return out
                }
            },
            WheelItem(title: "Excel", ext: "xlsx") { urls in
                // Only .xls → .xlsx (the same-format filter hides it for .xlsx). One .xlsx per sheet if several.
                try urls.flatMap { u -> [URL] in
                    let sheets = try read(u)
                    return try sheets.map { s in
                        let out = Engine.output(for: u, ext: "xlsx", suffix: sheets.count > 1 ? safeName(s.name) : nil)
                        try XLSXWriter.write(s.rows, to: out, decimalComma: false)
                        return out
                    }
                }
            },
            WheelItem(title: "TSV", ext: "tsv") { urls in
                try urls.flatMap { try perSheet($0, ext: "tsv") { TextOps.serialize($0, sep: "\t") } }
            },
            WheelItem(title: "HTML", ext: "html") { urls in
                try urls.map { u in
                    let out = Engine.output(for: u, ext: "html")
                    try toHTML(read(u)).write(to: out, atomically: true, encoding: .utf8)
                    return out
                }
            },
            WheelItem(title: "Markdown", ext: "md") { urls in
                try urls.map { u in
                    let out = Engine.output(for: u, ext: "md")
                    try toMarkdown(read(u)).write(to: out, atomically: true, encoding: .utf8)
                    return out
                }
            },
        ]
    }
}
