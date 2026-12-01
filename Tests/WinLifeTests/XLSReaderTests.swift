import Foundation
import Testing
@testable import WinLife

// MARK: - Fixture writer (tests only): BIFF8 records + Compound File Binary container

private enum Fix {
    static func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)] }
    static func le32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8(v >> (8 * $0) & 0xFF) } }
    static func f64(_ v: Double) -> [UInt8] { let b = v.bitPattern; return (0..<8).map { UInt8(b >> (8 * $0) & 0xFF) } }

    static func rec(_ type: Int, _ payload: [UInt8]) -> [UInt8] { le16(type) + le16(payload.count) + payload }
    static func bof(_ dt: Int, version: Int = 0x0600) -> [UInt8] {
        rec(0x0809, le16(version) + le16(dt) + le16(0x0DBB) + le16(0x07CC) + [UInt8](repeating: 0, count: 8))
    }
    static let eof = rec(0x000A, [])

    /// Compressed (Latin-1) if possible, else UTF-16LE; returns (flag, bytes).
    static func chars(_ s: String) -> (UInt8, [UInt8]) {
        let u = Array(s.utf16)
        if u.allSatisfy({ $0 < 256 }) { return (0, u.map { UInt8($0) }) }
        return (1, u.flatMap { le16(Int($0)) })
    }
    static func xlString(_ s: String) -> [UInt8] { let (f, b) = chars(s); return le16(s.utf16.count) + [f] + b }
    static func shortString(_ s: String) -> [UInt8] { let (f, b) = chars(s); return [UInt8(s.utf16.count), f] + b }

    static func cell(_ r: Int, _ c: Int, _ xf: Int = 0) -> [UInt8] { le16(r) + le16(c) + le16(xf) }
    static func number(_ r: Int, _ c: Int, _ v: Double, xf: Int = 0) -> [UInt8] { rec(0x0203, cell(r, c, xf) + f64(v)) }
    static func labelSST(_ r: Int, _ c: Int, _ i: Int) -> [UInt8] { rec(0x00FD, cell(r, c) + le32(UInt32(i))) }
    static func rkInt(_ v: Int) -> UInt32 { UInt32(bitPattern: Int32(v << 2)) | 0x02 }

    /// Workbook globals + sheets. `sheets` are (name, BOUNDSHEET type, substream bytes).
    static func workbook(globals: [UInt8], sheets: [(String, Int, [UInt8])], pad: Int = 0) -> [UInt8] {
        var bound: [[UInt8]] = sheets.map { rec(0x0085, le32(0) + [0, UInt8($0.1)] + shortString($0.0)) }
        let globalsSize = bof(5).count + globals.count + bound.reduce(0) { $0 + $1.count } + eof.count
        var offset = globalsSize
        for (i, s) in sheets.enumerated() {
            bound[i].replaceSubrange(4..<8, with: le32(UInt32(offset)))
            offset += s.2.count
        }
        var out = bof(5) + globals + bound.flatMap { $0 } + eof + sheets.flatMap { $0.2 }
        if out.count < pad { out += [UInt8](repeating: 0, count: pad - out.count) }
        return out
    }

    enum Corruption { case none, cyclicStream, cyclicDirectory }

    /// Wraps one stream in a CFB file (mini stream when < 4096 bytes), with DIFAT sectors when needed.
    static func cfb(_ stream: [UInt8], name: String = "Workbook", sectorSize S: Int = 512,
                    corruption: Corruption = .none) -> [UInt8] {
        let E = S / 4
        let endChain: UInt32 = 0xFFFF_FFFE, freeSect: UInt32 = 0xFFFF_FFFF
        let mini = stream.count < 4096
        let streamSecs = mini ? 0 : (stream.count + S - 1) / S
        let miniCount = mini ? (stream.count + 63) / 64 : 0
        let miniFATSecs = mini ? (miniCount * 4 + S - 1) / S : 0
        let miniStreamSecs = mini ? (miniCount * 64 + S - 1) / S : 0
        let dirSecs = 1
        let base = dirSecs + streamSecs + miniFATSecs + miniStreamSecs
        var F = 1, D = 0
        while true {
            let nf = (base + F + D + E - 1) / E
            let nd = nf > 109 ? (nf - 109 + E - 2) / (E - 1) : 0
            if nf == F && nd == D { break }
            F = nf; D = nd
        }
        let dirStart = F + D
        let miniFATStart = dirStart + dirSecs
        let miniStreamStart = miniFATStart + miniFATSecs
        let streamStart = miniStreamStart + miniStreamSecs
        let total = streamStart + streamSecs

        var fat = [UInt32](repeating: freeSect, count: F * E)
        for i in 0..<F { fat[i] = 0xFFFF_FFFD }
        for i in F..<(F + D) { fat[i] = 0xFFFF_FFFC }
        func chain(_ start: Int, _ n: Int) {
            for k in 0..<n { fat[start + k] = k == n - 1 ? endChain : UInt32(start + k + 1) }
        }
        chain(dirStart, dirSecs); chain(miniFATStart, miniFATSecs)
        chain(miniStreamStart, miniStreamSecs); chain(streamStart, streamSecs)
        switch corruption {
        case .none: break
        case .cyclicStream: fat[streamStart + 2] = UInt32(streamStart)      // sector 3 links back to sector 1
        case .cyclicDirectory: fat[dirStart] = UInt32(dirStart)
        }

        var header = magic + [UInt8](repeating: 0, count: 16) + le16(0x3E) + le16(S == 512 ? 3 : 4) + le16(0xFFFE)
        header += le16(S == 512 ? 9 : 12) + le16(6) + [UInt8](repeating: 0, count: 6)
        header += le32(S == 512 ? 0 : UInt32(dirSecs)) + le32(UInt32(F)) + le32(UInt32(dirStart)) + le32(0) + le32(4096)
        header += le32(mini ? UInt32(miniFATStart) : endChain) + le32(UInt32(miniFATSecs))
        header += le32(D > 0 ? UInt32(F) : endChain) + le32(UInt32(D))
        for i in 0..<109 { header += le32(i < F ? UInt32(i) : freeSect) }
        header += [UInt8](repeating: 0, count: S - header.count)

        var sectors = [[UInt8]](repeating: [], count: total)
        for i in 0..<F { sectors[i] = fat[(i * E)..<((i + 1) * E)].flatMap { le32($0) } }
        var rest = Array(F > 109 ? Array(109..<F) : [])
        for d in 0..<D {
            var s: [UInt8] = []
            for _ in 0..<(E - 1) { s += le32(rest.isEmpty ? freeSect : UInt32(rest.removeFirst())) }
            s += le32(d == D - 1 ? endChain : UInt32(F + d + 1))
            sectors[F + d] = s
        }
        func entry(_ name: String, type: UInt8, child: UInt32, start: UInt32, size: Int) -> [UInt8] {
            let u = Array(name.utf16)
            var e: [UInt8] = u.flatMap { le16(Int($0)) } + [0, 0]
            e += [UInt8](repeating: 0, count: 64 - e.count)
            e += le16((u.count + 1) * 2) + [type, 1] + le32(freeSect) + le32(freeSect) + le32(child)
            e += [UInt8](repeating: 0, count: 16 + 4 + 16) + le32(start) + le32(UInt32(size)) + le32(0)
            return e
        }
        var dir = entry("Root Entry", type: 5, child: 1, start: mini ? UInt32(miniStreamStart) : endChain,
                        size: miniCount * 64)
        dir += entry(name, type: 2, child: freeSect, start: mini ? 0 : UInt32(streamStart), size: stream.count)
        dir += [UInt8](repeating: 0, count: S - dir.count)
        sectors[dirStart] = dir
        if mini {
            var mf: [UInt8] = []
            for k in 0..<miniCount { mf += le32(k == miniCount - 1 ? endChain : UInt32(k + 1)) }
            let padded = stream + [UInt8](repeating: 0, count: miniStreamSecs * S - stream.count)
            for k in 0..<miniFATSecs {
                sectors[miniFATStart + k] = Array((mf + [UInt8](repeating: 0xFF, count: miniFATSecs * S))[(k * S)..<((k + 1) * S)])
            }
            for k in 0..<miniStreamSecs { sectors[miniStreamStart + k] = Array(padded[(k * S)..<((k + 1) * S)]) }
        } else {
            let padded = stream + [UInt8](repeating: 0, count: streamSecs * S - stream.count)
            for k in 0..<streamSecs { sectors[streamStart + k] = Array(padded[(k * S)..<((k + 1) * S)]) }
        }
        return header + sectors.flatMap { $0 }
    }
    static let magic: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]

    static let longString = "Una stringa lunga divisa fra SST e CONTINUE: àèìòù €"

    /// SST with: plain, accented, a string split across a CONTINUE (compressed → UTF-16 at the boundary),
    /// a rich-text string, a phonetic (extended) string, and a UTF-16 string.
    static func sst() -> [UInt8] {
        var part1 = le32(7) + le32(6)
        part1 += xlString("Nome") + xlString("Città")
        // Split string: header + first 20 chars compressed, CONTINUE: flag 1 + rest in UTF-16.
        let u = Array(longString.utf16)
        part1 += le16(u.count) + [0] + u[0..<20].map { UInt8($0) }
        var cont: [UInt8] = [1] + u[20...].flatMap { le16(Int($0)) }
        // Rich text: 2 runs.
        let rich = Array("Grassetto".utf8)
        cont += le16(rich.count) + [0x08] + le16(2) + rich + [UInt8](repeating: 0xAB, count: 8)
        // Extended (phonetic) data: 5 bytes.
        let ext = Array("Fonetica".utf8)
        cont += le16(ext.count) + [0x04] + le32(5) + ext + [1, 2, 3, 4, 5]
        cont += xlString("Ünïcødé ✓")
        return rec(0x00FC, part1) + rec(0x003C, cont)
    }

    static func globals(date1904: Bool = false, extra: [UInt8] = []) -> [UInt8] {
        var g = extra
        if date1904 { g += rec(0x0022, le16(1)) }
        g += rec(0x041E, le16(164) + xlString("dd/mm/yyyy;@"))
        g += rec(0x041E, le16(165) + xlString("#,##0.00 \"m\""))         // not a date despite the m
        for ifmt in [0, 14, 164, 22, 20, 2, 165] {                        // XF 0…6
            g += rec(0x00E0, le16(0) + le16(ifmt) + [UInt8](repeating: 0, count: 16))
        }
        return g + sst()
    }

    static func sheet1() -> [UInt8] {
        var s = bof(0x10)
        s += labelSST(0, 0, 0) + labelSST(0, 1, 1) + labelSST(0, 2, 2)
        s += number(1, 0, 42) + number(1, 1, 3.14159) + number(1, 2, -17.5)
        s += rec(0x027E, cell(2, 0) + le32(rkInt(1234)))
        s += rec(0x027E, cell(2, 1) + le32(rkInt(1234) | 0x01))            // 12.34 (×100 flag)
        // MULRK cols 2…4: 7, -3, 0.5 (float RK)
        let half = UInt32((0.5).bitPattern >> 32)
        s += rec(0x00BD, le16(2) + le16(2) + le16(0) + le32(rkInt(7)) + le16(0) + le32(rkInt(-3))
                 + le16(0) + le32(half) + le16(4))
        // Formula with cached string result + STRING record (after a SHRFMLA-like unrelated record).
        s += rec(0x0006, cell(3, 0) + [0, 0, 0, 0, 0, 0, 0xFF, 0xFF] + le16(0) + le32(0) + le16(0))
        s += rec(0x04BC, [0, 0, 0, 0])
        s += rec(0x0207, xlString("Risultato"))
        s += rec(0x0205, cell(3, 1) + [1, 0])                               // TRUE
        s += rec(0x0205, cell(3, 2) + [0x2A, 1])                            // #N/A
        s += rec(0x0006, cell(3, 3) + f64(99) + le16(0) + le32(0) + le16(0))
        s += rec(0x0006, cell(3, 4) + [1, 0, 0, 0, 0, 0, 0xFF, 0xFF] + le16(0) + le32(0) + le16(0))  // FALSE
        s += number(4, 0, 45292, xf: 1) + number(4, 1, 45292, xf: 2) + number(4, 2, 45292.5, xf: 3)
        s += number(4, 3, 0.75, xf: 4) + number(4, 4, 2.5, xf: 5) + number(4, 5, 1234.5, xf: 6)
        s += rec(0x0201, cell(5, 0))                                        // BLANK: row 5 stays empty
        // Embedded chart substream: its records must not become cells.
        s += bof(0x20) + number(40, 40, 1) + eof
        s += rec(0x0204, cell(6, 1) + xlString("Fine"))
        s += rec(0x00BE, le16(6) + le16(5) + le16(0) + le16(0) + le16(0) + le16(7))  // MULBLANK cols 5…7
        s += rec(0x0201, cell(9, 0))                                        // trailing blank row: trimmed
        return s + eof
    }

    static func sheet2() -> [UInt8] {
        var s = bof(0x10) + labelSST(0, 0, 3) + labelSST(1, 1, 4) + labelSST(2, 0, 5)
        s += rec(0x00D6, cell(2, 1) + xlString("Rich") + le16(0))
        return s + eof
    }

    static func chartSheet() -> [UInt8] { bof(0x20) + number(0, 0, 5) + eof }

    static func mainWorkbook(pad: Int = 0) -> [UInt8] {
        workbook(globals: globals(), sheets: [("Dati", 0, sheet1()), ("Grafico", 2, chartSheet()),
                                              ("Secondo", 0, sheet2())], pad: pad)
    }
}

private func read(_ bytes: [UInt8]) throws -> [SpreadsheetSheet] { try XLSReader.read(Data(bytes)) }

private func message(_ bytes: [UInt8]) -> String? {
    do { _ = try read(bytes); return nil } catch { return error.localizedDescription }
}

// MARK: - Formatting

@Test func xlsNumbersLikeExcelGeneral() {
    #expect(XLSReader.numberText(42) == "42")
    #expect(XLSReader.numberText(-17.5) == "-17.5")
    #expect(XLSReader.numberText(0.1 + 0.2) == "0.3")
    #expect(XLSReader.numberText(3.14159) == "3.14159")
    #expect(XLSReader.numberText(0.00001) == "0.00001")
    #expect(XLSReader.numberText(123456789012) == "123456789012")
    #expect(XLSReader.numberText(1.5e20) == "1.5E+20")
    #expect(XLSReader.numberText(2.5e-12) == "2.5E-12")
    #expect(XLSReader.numberText(-0.0) == "0")
    #expect(XLSReader.numberText(1234.5678901234567) == "1234.56789012346")
}

@Test func xlsDatesRespectLeapBugAnd1904() {
    #expect(XLSReader.dateText(59, kind: .date, date1904: false) == "1900-02-28")
    #expect(XLSReader.dateText(60, kind: .date, date1904: false) == "1900-02-29")
    #expect(XLSReader.dateText(61, kind: .date, date1904: false) == "1900-03-01")
    #expect(XLSReader.dateText(1, kind: .date, date1904: false) == "1900-01-01")
    #expect(XLSReader.dateText(45292, kind: .date, date1904: false) == "2024-01-01")
    #expect(XLSReader.dateText(0, kind: .date, date1904: true) == "1904-01-01")
    #expect(XLSReader.dateText(45292.75, kind: .dateTime, date1904: false) == "2024-01-01 18:00")
    #expect(XLSReader.dateText(0.5 + 1.0 / 86400, kind: .time, date1904: false) == "12:00:01")
    #expect(XLSReader.dateText(-1, kind: .date, date1904: false) == nil)
}

@Test func xlsDateFormatDetection() {
    #expect(XLSReader.dateKind(formatID: 14, formatString: nil) == .date)
    #expect(XLSReader.dateKind(formatID: 22, formatString: nil) == .dateTime)
    #expect(XLSReader.dateKind(formatID: 46, formatString: nil) == .time)
    #expect(XLSReader.dateKind(formatID: 2, formatString: nil) == nil)
    #expect(XLSReader.dateKind(format: "dd/mm/yyyy hh:mm") == .dateTime)
    #expect(XLSReader.dateKind(format: "[h]:mm:ss") == .time)
    #expect(XLSReader.dateKind(format: "mmm") == .date)
    #expect(XLSReader.dateKind(format: "#,##0 \"days\"") == nil)
    #expect(XLSReader.dateKind(format: "[Red][$-410]0.00") == nil)
    #expect(XLSReader.dateKind(format: "General") == nil)
    #expect(XLSReader.dateKind(format: "0\\h") == nil)
}

// MARK: - Workbooks

@Test func xlsReadsTwoSheetWorkbook() throws {
    for padded in [false, true] {
        // Unpadded: Workbook in the mini stream; padded to 6 KB: regular sectors.
        let sheets = try read(Fix.cfb(Fix.mainWorkbook(pad: padded ? 6000 : 0)))
        #expect(sheets.map(\.name) == ["Dati", "Secondo"])
        let r = sheets[0].rows
        #expect(r.count == 7)
        #expect(r.allSatisfy { $0.count == 6 })
        #expect(r[0] == ["Nome", "Città", Fix.longString, "", "", ""])
        #expect(r[1] == ["42", "3.14159", "-17.5", "", "", ""])
        #expect(r[2] == ["1234", "12.34", "7", "-3", "0.5", ""])
        #expect(r[3] == ["Risultato", "TRUE", "#N/A", "99", "FALSE", ""])
        #expect(r[4] == ["2024-01-01", "2024-01-01", "2024-01-01 12:00", "18:00:00", "2.5", "1234.5"])
        #expect(r[5] == ["", "", "", "", "", ""])
        #expect(r[6] == ["", "Fine", "", "", "", ""])
        #expect(sheets[1].rows == [["Grassetto", ""], ["", "Fonetica"], ["Ünïcødé ✓", "Rich"]])
    }
}

@Test func xlsHandles4096SectorsAndDIFAT() throws {
    let big = try read(Fix.cfb(Fix.mainWorkbook(pad: 6000), sectorSize: 4096))
    #expect(big[0].rows[1] == ["42", "3.14159", "-17.5", "", "", ""])
    // > 109 FAT sectors (≈ 7 MB of 512-byte sectors) forces the DIFAT chain.
    let huge = try read(Fix.cfb(Fix.mainWorkbook(pad: 7_300_000)))
    #expect(huge.map(\.name) == ["Dati", "Secondo"])
    #expect(huge[0].rows[3][0] == "Risultato")
}

@Test func xlsDate1904() throws {
    let g = Fix.globals(date1904: true)
    let sheet = Fix.bof(0x10) + Fix.number(0, 0, 0, xf: 1) + Fix.eof
    let sheets = try read(Fix.cfb(Fix.workbook(globals: g, sheets: [("S", 0, sheet)])))
    #expect(sheets[0].rows == [["1904-01-01"]])
}

@Test func xlsEmptyAndSkippedSheets() throws {
    let empty = Fix.bof(0x10) + Fix.eof
    let sheets = try read(Fix.cfb(Fix.workbook(globals: Fix.globals(),
                                               sheets: [("Vuoto", 0, empty), ("Macro", 1, empty)])))
    #expect(sheets == [SpreadsheetSheet(name: "Vuoto", rows: [])])
}

// MARK: - Unsupported and malformed input

@Test func xlsRejectsEncryptedAndOldFormats() {
    let pass = Fix.workbook(globals: Fix.rec(0x002F, [0, 0]) + Fix.globals(), sheets: [("S", 0, Fix.sheet2())])
    #expect(message(Fix.cfb(pass)) == L("File .xls protetto da password"))
    let biff5 = Fix.bof(5, version: 0x0500) + Fix.eof
    #expect(message(Fix.cfb(biff5)) == XLSReader.tooOld.localizedDescription)
    #expect(message(Fix.cfb(Fix.mainWorkbook(), name: "Book")) == XLSReader.tooOld.localizedDescription)
    #expect(message(Fix.cfb(Fix.mainWorkbook(), name: "EncryptedPackage")) == L("File .xls protetto da password"))
    #expect(message([0x50, 0x4B, 3, 4] + [UInt8](repeating: 0, count: 600))?.contains(".xlsx") == true)
}

@Test func xlsMalformedInputThrows() {
    let corrupt = L("File .xls non valido o danneggiato")
    let good = Fix.cfb(Fix.mainWorkbook(pad: 6000))
    #expect(message([]) == corrupt)
    #expect(message(Array("not a spreadsheet at all".utf8)) == corrupt)
    #expect(message(Fix.magic + [UInt8](repeating: 0xFF, count: 2000)) == corrupt)
    #expect(message(Array(good.prefix(good.count / 2))) == corrupt)
    #expect(message(Array(good.prefix(700))) == corrupt)
    #expect(message(Fix.cfb(Fix.mainWorkbook(pad: 6000), corruption: .cyclicStream)) == corrupt)
    #expect(message(Fix.cfb(Fix.mainWorkbook(), corruption: .cyclicDirectory)) == corrupt)
    // A record whose length runs past the end of the stream.
    #expect(message(Fix.cfb(Fix.bof(5) + Fix.le16(0x00FC) + Fix.le16(500) + [1, 2, 3])) == corrupt)
    var g = SystemRandomNumberGenerator()
    var noise = [UInt8](repeating: 0, count: 5000)
    for i in noise.indices { noise[i] = UInt8.random(in: 0...255, using: &g) }
    #expect(message(noise) == corrupt)
}

/// Deterministic fuzzing: byte flips and truncations of valid files must throw or succeed, never trap or hang.
@Test func xlsSurvivesMutations() {
    struct LCG: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state }
    }
    var rng = LCG(state: 42)
    for base in [Fix.cfb(Fix.mainWorkbook()), Fix.cfb(Fix.mainWorkbook(pad: 6000))] {
        for _ in 0..<400 {
            var m = base
            for _ in 0..<Int.random(in: 1...8, using: &rng) {
                m[Int.random(in: 0..<m.count, using: &rng)] = UInt8.random(in: 0...255, using: &rng)
            }
            _ = try? read(m)
        }
        for cut in stride(from: 0, to: base.count, by: 37) { _ = try? read(Array(base.prefix(cut))) }
    }
}
