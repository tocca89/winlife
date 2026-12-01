import CoreGraphics
import CoreText
import Foundation

/// Draws tables straight into a PDF with Core Text (thread-safe, so it runs off the main thread):
/// landscape A4, one line per cell truncated with "…", header row repeated on every page.
/// Column widths follow the content (capped); a sheet too wide for one page is split into column bands,
/// each band printed as its own run of pages. Fast and bounded even for tens of thousands of rows.
nonisolated enum TablePDF {
    static let pageSize = CGSize(width: 842, height: 595) // A4 landscape
    static let margin: CGFloat = 28
    static let fontSize: CGFloat = 7
    static let padX: CGFloat = 3
    static let rowHeight: CGFloat = 11
    static let maxColumnWidth: CGFloat = 220
    static let minColumnWidth: CGFloat = 24

    static func write(_ sheets: [SpreadsheetSheet], to out: URL) throws {
        var box = CGRect(origin: .zero, size: pageSize)
        guard let ctx = CGContext(out as CFURL, mediaBox: &box, nil) else { throw OpError(L("Creazione PDF non riuscita")) }
        let font = CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)
        let bold = CTFontCreateWithName("Helvetica-Bold" as CFString, fontSize, nil)
        let titleFont = CTFontCreateWithName("Helvetica-Bold" as CFString, 11, nil)
        var pages = 0

        for sheet in sheets where !sheet.rows.isEmpty {
            let cols = sheet.rows.map(\.count).max() ?? 0
            guard cols > 0 else { continue }
            let widths = columnWidths(sheet.rows, cols: cols, font: font, bold: bold)
            let usable = pageSize.width - 2 * margin
            for band in bands(widths, usable: usable) {
                let header = sheet.rows[0]
                var body = sheet.rows.dropFirst()[...]
                repeat {
                    ctx.beginPDFPage(nil)
                    pages += 1
                    var y = pageSize.height - margin
                    if sheets.count > 1 || band.lowerBound > 0 {
                        var title = sheets.count > 1 ? sheet.name : ""
                        if band.lowerBound > 0 || band.upperBound < cols {
                            title += (title.isEmpty ? "" : " — ") + L("colonne %@", "\(band.lowerBound + 1)–\(band.upperBound)")
                        }
                        draw(title, font: titleFont, at: CGPoint(x: margin, y: y - 11), width: usable, ctx: ctx)
                        y -= 18
                    }
                    drawRow(header, band: band, widths: widths, top: y, font: bold, header: true, ctx: ctx)
                    y -= rowHeight
                    let fit = max(1, Int((y - margin) / rowHeight))
                    for (i, row) in body.prefix(fit).enumerated() {
                        if i % 2 == 1 {
                            ctx.setFillColor(CGColor(gray: 0.95, alpha: 1))
                            ctx.fill(CGRect(x: margin, y: y - rowHeight, width: bandWidth(band, widths), height: rowHeight))
                        }
                        drawRow(row, band: band, widths: widths, top: y, font: font, header: false, ctx: ctx)
                        y -= rowHeight
                    }
                    body = body.dropFirst(fit)
                    ctx.endPDFPage()
                } while !body.isEmpty
            }
        }
        if pages == 0 { ctx.beginPDFPage(nil); ctx.endPDFPage() }
        ctx.closePDF()
    }

    /// Width per column from its longest cell (sampled: first 2000 rows), within [min, max].
    static func columnWidths(_ rows: [[String]], cols: Int, font: CTFont, bold: CTFont) -> [CGFloat] {
        var w = [CGFloat](repeating: minColumnWidth, count: cols)
        for (r, row) in rows.prefix(2000).enumerated() {
            for (c, cell) in row.enumerated() where !cell.isEmpty {
                // Measure at most 60 characters: longer text is truncated anyway.
                let sample = String(cell.prefix(60)).replacingOccurrences(of: "\n", with: " ")
                w[c] = max(w[c], min(maxColumnWidth, textWidth(sample, font: r == 0 ? bold : font) + 2 * padX))
            }
        }
        return w
    }

    /// Consecutive column ranges that each fit the page width.
    static func bands(_ widths: [CGFloat], usable: CGFloat) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var start = 0, sum: CGFloat = 0
        for (i, w) in widths.enumerated() {
            if sum + w > usable, i > start {
                out.append(start..<i)
                start = i; sum = 0
            }
            sum += w
        }
        if start < widths.count { out.append(start..<widths.count) }
        return out
    }

    private static func bandWidth(_ band: Range<Int>, _ widths: [CGFloat]) -> CGFloat {
        min(pageSize.width - 2 * margin, widths[band].reduce(0, +))
    }

    private static func drawRow(_ row: [String], band: Range<Int>, widths: [CGFloat], top: CGFloat, font: CTFont,
                                header: Bool, ctx: CGContext) {
        var x = margin
        let total = bandWidth(band, widths)
        if header {
            ctx.setFillColor(CGColor(gray: 0.88, alpha: 1))
            ctx.fill(CGRect(x: margin, y: top - rowHeight, width: total, height: rowHeight))
        }
        for c in band {
            let w = min(widths[c], margin + total - x)
            if c < row.count, !row[c].isEmpty {
                let text = row[c].replacingOccurrences(of: "\n", with: " ")
                draw(text, font: font, at: CGPoint(x: x + padX, y: top - rowHeight + 3), width: w - 2 * padX, ctx: ctx)
            }
            x += widths[c]
        }
        ctx.setStrokeColor(CGColor(gray: 0.8, alpha: 1))
        ctx.setLineWidth(0.4)
        ctx.move(to: CGPoint(x: margin, y: top - rowHeight))
        ctx.addLine(to: CGPoint(x: margin + total, y: top - rowHeight))
        ctx.strokePath()
    }

    private static func line(_ s: String, font: CTFont) -> CTLine {
        let attr = NSAttributedString(string: s, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
        ])
        return CTLineCreateWithAttributedString(attr)
    }

    static func textWidth(_ s: String, font: CTFont) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(line(s, font: font), nil, nil, nil))
    }

    private static func draw(_ s: String, font: CTFont, at p: CGPoint, width: CGFloat, ctx: CGContext) {
        guard width > 2 else { return }
        var l = line(String(s.prefix(400)), font: font)
        if CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil)) > width,
           let t = CTLineCreateTruncatedLine(l, Double(width), .end, line("…", font: font)) { l = t }
        ctx.textPosition = p
        CTLineDraw(l, ctx)
    }
}
