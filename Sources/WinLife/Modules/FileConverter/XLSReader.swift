import Foundation

/// Dependency-free reader for legacy Excel 97–2003 workbooks: BIFF8 records inside an OLE2 / Compound File Binary
/// container. Returns every worksheet as display text (numbers in Excel's General style, dates as ISO text).
///
/// Robustness: every read goes through bounds-checked helpers that throw instead of trapping, every sector chain
/// is walked with a visited set (cycles throw), every loop advances a cursor over a finite buffer, and the input is
/// capped at 200 MB. Malformed input therefore throws `OpError`, it never crashes or hangs.
nonisolated enum XLSReader {
    static let maxFileSize = 200 * 1024 * 1024

    /// Reads every worksheet (chart sheets, macro sheets and VB modules are skipped).
    static func read(_ data: Data) throws -> [SpreadsheetSheet] {
        guard data.count <= maxFileSize else { throw OpError(L("File .xls troppo grande (oltre 200 MB)")) }
        let workbook = try CompoundFile.workbookStream([UInt8](data))
        return try BIFF8.parse(workbook)
    }

    static var corrupt: OpError { OpError(L("File .xls non valido o danneggiato")) }
    static var encrypted: OpError { OpError(L("File .xls protetto da password")) }
    static var tooOld: OpError {
        OpError(L("Formato Excel precedente al 97 non supportato: salva il file come .xls 97–2003 o .xlsx"))
    }

    // MARK: - Value formatting (internal for tests)

    enum DateKind: Sendable, Equatable { case date, time, dateTime }

    /// A number as Excel's General format shows it: integers without decimals, otherwise up to 15 significant
    /// digits, scientific notation only for very large or very small magnitudes.
    static func numberText(_ v: Double) -> String {
        guard v.isFinite else { return "#NUM!" }
        if v == 0 { return "0" }
        if v == v.rounded(), abs(v) < 1e15 { return String(Int64(v)) }
        let s = String(format: "%.14e", v)            // "-d.dddddddddddddde±XX", not localized
        var body = Substring(s)
        let negative = body.first == "-"
        if negative { body = body.dropFirst() }
        guard let e = body.firstIndex(of: "e"), let exp = Int(body[body.index(after: e)...]) else { return s }
        var digits = body[..<e].filter { $0 != "." }
        while digits.count > 1, digits.last == "0" { digits.removeLast() }
        var out: String
        if exp >= 15 || exp < -9 {
            out = String(digits.prefix(1))
            if digits.count > 1 { out += "." + digits.dropFirst() }
            out += "E" + (exp < 0 ? "-" : "+") + pad(abs(exp), 2)
        } else if exp >= 0 {
            if digits.count <= exp + 1 {
                out = digits + String(repeating: "0", count: exp + 1 - digits.count)
            } else {
                out = digits.prefix(exp + 1) + "." + digits.dropFirst(exp + 1)
            }
        } else {
            out = "0." + String(repeating: "0", count: -exp - 1) + digits
        }
        return negative ? "-" + out : out
    }

    /// An Excel serial date as "yyyy-MM-dd", "yyyy-MM-dd HH:mm" or "HH:mm:ss"; nil outside Excel's date range.
    /// The 1900 system reproduces Lotus' fake 1900-02-29 (serial 60).
    static func dateText(_ serial: Double, kind: DateKind, date1904: Bool) -> String? {
        guard serial.isFinite, serial >= 0, serial < 2_958_466 else { return nil }
        let secs = Int((serial * 86400).rounded())
        let days = secs / 86400, sod = secs % 86400
        let time = pad(sod / 3600, 2) + ":" + pad(sod / 60 % 60, 2)
        if kind == .time { return time + ":" + pad(sod % 60, 2) }
        let ymd: (Int, Int, Int)
        if date1904 { ymd = civil(days - 24107) }
        else if days == 0 { ymd = (1900, 1, 0) }
        else if days == 60 { ymd = (1900, 2, 29) }
        else if days < 60 { ymd = civil(days - 25568) }
        else { ymd = civil(days - 25569) }
        let date = pad(ymd.0, 4) + "-" + pad(ymd.1, 2) + "-" + pad(ymd.2, 2)
        return kind == .date ? date : date + " " + time
    }

    /// Whether a number format id / format string displays a date, a time or both.
    static func dateKind(formatID: Int, formatString: String?) -> DateKind? {
        if let formatString { return dateKind(format: formatString) }
        switch formatID {
        case 14...17: return .date
        case 18...21, 45...47: return .time
        case 22: return .dateTime
        default: return nil
        }
    }

    static func dateKind(format: String) -> DateKind? {
        var date = false, time = false, month = false
        var inQuote = false, inBracket = false, skipNext = false
        for ch in format.lowercased() {
            if skipNext { skipNext = false; continue }
            if inQuote { if ch == "\"" { inQuote = false }; continue }
            if inBracket { if ch == "]" { inBracket = false }; continue }
            switch ch {
            case "\"": inQuote = true
            case "[": inBracket = true
            case "\\", "_", "*": skipNext = true
            case "y", "d": date = true
            case "h", "s": time = true
            case "m": month = true
            default: break
            }
        }
        if date && time { return .dateTime }
        if date { return .date }
        if time { return .time }
        return month ? .date : nil
    }

    static func errorText(_ code: Int) -> String {
        switch code {
        case 0x00: "#NULL!"
        case 0x07: "#DIV/0!"
        case 0x0F: "#VALUE!"
        case 0x17: "#REF!"
        case 0x1D: "#NAME?"
        case 0x24: "#NUM!"
        case 0x2A: "#N/A"
        case 0x2B: "#GETTING_DATA"
        default: "#N/A"
        }
    }

    /// Days since 1970-01-01 → proleptic Gregorian (year, month, day). Howard Hinnant's algorithm.
    private static func civil(_ days: Int) -> (Int, Int, Int) {
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        return (yoe + era * 400 + (m <= 2 ? 1 : 0), m, d)
    }

    private static func pad(_ n: Int, _ width: Int) -> String {
        let s = String(n)
        return s.count >= width ? s : String(repeating: "0", count: width - s.count) + s
    }
}

// MARK: - Bounds-checked little-endian access

nonisolated private struct Bytes {
    let b: [UInt8]
    init(_ b: [UInt8]) { self.b = b }
    var count: Int { b.count }

    func u8(_ o: Int) throws -> Int {
        guard o >= 0, o < b.count else { throw XLSReader.corrupt }
        return Int(b[o])
    }
    func u16(_ o: Int) throws -> Int {
        guard o >= 0, o <= b.count - 2 else { throw XLSReader.corrupt }
        return Int(b[o]) | Int(b[o + 1]) << 8
    }
    func u32(_ o: Int) throws -> UInt32 {
        guard o >= 0, o <= b.count - 4 else { throw XLSReader.corrupt }
        return UInt32(b[o]) | UInt32(b[o + 1]) << 8 | UInt32(b[o + 2]) << 16 | UInt32(b[o + 3]) << 24
    }
    func u64(_ o: Int) throws -> UInt64 {
        UInt64(try u32(o)) | UInt64(try u32(o + 4)) << 32
    }
    func f64(_ o: Int) throws -> Double { Double(bitPattern: try u64(o)) }
}

// MARK: - Compound File Binary container

nonisolated private enum CompoundFile {
    static let magic: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]
    static let endOfChain: UInt32 = 0xFFFF_FFFE
    static let miniCutoff = 4096
    static let miniSize = 64

    struct Entry { let name: String; let type: Int; let start: UInt32; let size: Int }

    static func workbookStream(_ file: [UInt8]) throws -> [UInt8] {
        let f = Bytes(file)
        guard file.count >= 512, file.starts(with: magic) else {
            if file.starts(with: [0x50, 0x4B, 0x03, 0x04]) {
                throw OpError(L("Il file è in formato .xlsx anche se ha l'estensione .xls"))
            }
            throw XLSReader.corrupt
        }
        let shift = try f.u16(30)
        guard shift == 9 || shift == 12, try f.u16(32) == 6 else { throw XLSReader.corrupt }
        let sectorSize = 1 << shift
        let isV3 = shift == 9
        guard file.count > sectorSize else { throw XLSReader.corrupt }
        // Sectors present in the file (the last one may be short: some writers don't pad it).
        let sectorCount = (file.count - sectorSize + sectorSize - 1) / sectorSize
        let perSector = sectorSize / 4

        let numFAT = Int(try f.u32(44))
        let firstDir = try f.u32(48)
        let firstMiniFAT = try f.u32(60)
        let firstDIFAT = try f.u32(68)
        guard numFAT >= 1, numFAT <= sectorCount else { throw XLSReader.corrupt }

        // FAT sector list: 109 entries in the header, the rest in the DIFAT chain.
        var fatSectors: [UInt32] = []
        fatSectors.reserveCapacity(numFAT)
        for i in 0..<min(numFAT, 109) { fatSectors.append(try f.u32(76 + 4 * i)) }
        var difat = firstDIFAT
        var seenDIFAT = Set<UInt32>()
        while fatSectors.count < numFAT {
            guard Int(difat) < sectorCount, seenDIFAT.insert(difat).inserted else { throw XLSReader.corrupt }
            let base = (Int(difat) + 1) * sectorSize
            for i in 0..<(perSector - 1) where fatSectors.count < numFAT {
                fatSectors.append(try f.u32(base + 4 * i))
            }
            difat = try f.u32(base + sectorSize - 4)
        }

        var fat: [UInt32] = []
        fat.reserveCapacity(numFAT * perSector)
        for s in fatSectors {
            guard Int(s) < sectorCount else { throw XLSReader.corrupt }
            let base = (Int(s) + 1) * sectorSize
            for i in 0..<perSector { fat.append(try f.u32(base + 4 * i)) }
        }

        func readSectors(_ start: UInt32, size: Int?) throws -> [UInt8] {
            let need = size.map { ($0 + sectorSize - 1) / sectorSize } ?? .max
            let chain = try walk(start, fat, maxCount: need)
            var out: [UInt8] = []
            out.reserveCapacity(min(chain.count * sectorSize, XLSReader.maxFileSize))
            for s in chain {
                guard s < sectorCount else { throw XLSReader.corrupt }
                let base = (s + 1) * sectorSize
                out.append(contentsOf: file[base..<min(base + sectorSize, file.count)])
            }
            if let size {
                guard out.count >= size else { throw XLSReader.corrupt }
                out.removeSubrange(size...)
            }
            return out
        }

        // Directory: 128-byte entries along the directory chain.
        let dirBytes = Bytes(try readSectors(firstDir, size: nil))
        var entries: [Entry] = []
        for e in 0..<(dirBytes.count / 128) {
            let o = e * 128
            let nameLen = try dirBytes.u16(o + 64)
            let type = try dirBytes.u8(o + 66)
            guard type != 0 else { entries.append(Entry(name: "", type: 0, start: 0, size: 0)); continue }
            guard nameLen <= 64, nameLen % 2 == 0 else { throw XLSReader.corrupt }
            var units: [UInt16] = []
            for i in 0..<max(0, nameLen / 2 - 1) { units.append(UInt16(try dirBytes.u16(o + 2 * i))) }
            let rawSize = isV3 ? UInt64(try dirBytes.u32(o + 120)) : try dirBytes.u64(o + 120)
            guard rawSize <= UInt64(XLSReader.maxFileSize) else { throw XLSReader.corrupt }
            entries.append(Entry(name: String(decoding: units, as: UTF16.self), type: type,
                                 start: try dirBytes.u32(o + 116), size: Int(rawSize)))
        }
        guard let root = entries.first, root.type == 5 else { throw XLSReader.corrupt }

        func stream(_ name: String) -> Entry? {
            entries.first { $0.type == 2 && $0.name.lowercased() == name }
        }
        guard let wb = stream("workbook") else {
            if stream("book") != nil { throw XLSReader.tooOld }
            if stream("encryptedpackage") != nil || stream("encryptioninfo") != nil { throw XLSReader.encrypted }
            throw XLSReader.corrupt
        }
        guard wb.size > 0 else { throw XLSReader.corrupt }
        if wb.size >= miniCutoff { return try readSectors(wb.start, size: wb.size) }

        // Small stream: lives in the mini stream (root entry's chain), indexed by the MiniFAT.
        let miniStream = try readSectors(root.start, size: root.size)
        let miniFATBytes = Bytes(try readSectors(firstMiniFAT, size: nil))
        var miniFAT: [UInt32] = []
        for i in 0..<(miniFATBytes.count / 4) { miniFAT.append(try miniFATBytes.u32(4 * i)) }
        let need = (wb.size + miniSize - 1) / miniSize
        let chain = try walk(wb.start, miniFAT, maxCount: need)
        guard chain.count == need else { throw XLSReader.corrupt }
        var out: [UInt8] = []
        out.reserveCapacity(need * miniSize)
        for s in chain {
            let base = s * miniSize
            guard base < miniStream.count else { throw XLSReader.corrupt }
            out.append(contentsOf: miniStream[base..<min(base + miniSize, miniStream.count)])
        }
        guard out.count >= wb.size else { throw XLSReader.corrupt }
        return Array(out.prefix(wb.size))
    }

    /// Follows a sector chain; throws on out-of-range links (incl. special values) and on cycles.
    static func walk(_ start: UInt32, _ table: [UInt32], maxCount: Int) throws -> [Int] {
        var out: [Int] = []
        var seen = [Bool](repeating: false, count: table.count)
        var cur = start
        while cur != endOfChain, out.count < maxCount {
            let i = Int(cur)
            guard i < table.count, !seen[i] else { throw XLSReader.corrupt }
            seen[i] = true
            out.append(i)
            cur = table[i]
        }
        return out
    }
}

// MARK: - BIFF8 record stream

nonisolated private struct RecordReader {
    let s: [UInt8]
    var pos: Int

    /// The next record, nil at the end of the stream; throws if a record runs past the end.
    mutating func next() throws -> (type: Int, data: [UInt8])? {
        guard pos < s.count else { return nil }
        guard pos >= 0, pos + 4 <= s.count else { throw XLSReader.corrupt }
        let type = Int(s[pos]) | Int(s[pos + 1]) << 8
        let len = Int(s[pos + 2]) | Int(s[pos + 3]) << 8
        guard pos + 4 + len <= s.count else { throw XLSReader.corrupt }
        let data = Array(s[(pos + 4)..<(pos + 4 + len)])
        pos += 4 + len
        return (type, data)
    }

    /// Payloads of the CONTINUE records that immediately follow.
    mutating func continues() throws -> [[UInt8]] {
        var out: [[UInt8]] = []
        while pos + 4 <= s.count, s[pos] == 0x3C, s[pos + 1] == 0x00, let r = try next() { out.append(r.data) }
        return out
    }
}

/// Reads across a record and its CONTINUE records. Character data re-reads the high-byte flag at each boundary.
nonisolated private struct SegmentReader {
    let segs: [[UInt8]]
    var i = 0, p = 0
    init(_ segs: [[UInt8]]) { self.segs = segs }

    private mutating func normalize() {
        while i < segs.count, p >= segs[i].count { i += 1; p = 0 }
    }
    var atEnd: Bool { mutating get { normalize(); return i >= segs.count } }

    mutating func byte() throws -> Int {
        normalize()
        guard i < segs.count else { throw XLSReader.corrupt }
        defer { p += 1 }
        return Int(segs[i][p])
    }
    mutating func u16() throws -> Int { try byte() | (try byte()) << 8 }
    mutating func u32() throws -> Int { try u16() | (try u16()) << 16 }

    mutating func skip(_ n: Int) throws {
        var n = n
        while n > 0 {
            normalize()
            guard i < segs.count else { throw XLSReader.corrupt }
            let k = min(n, segs[i].count - p)
            p += k
            n -= k
        }
    }

    mutating func chars(_ cch: Int, highByte: Bool) throws -> String {
        var units: [UInt16] = []
        units.reserveCapacity(cch)
        var high = highByte
        while units.count < cch {
            guard i < segs.count else { throw XLSReader.corrupt }
            let seg = segs[i]
            if p + (high ? 2 : 1) > seg.count {
                // Record boundary inside the characters: the CONTINUE starts with a fresh flag byte.
                i += 1; p = 0
                guard i < segs.count, !segs[i].isEmpty else { throw XLSReader.corrupt }
                high = segs[i][0] & 1 != 0
                p = 1
                continue
            }
            if high {
                units.append(UInt16(seg[p]) | UInt16(seg[p + 1]) << 8)
                p += 2
            } else {
                units.append(UInt16(seg[p]))
                p += 1
            }
        }
        return String(decoding: units, as: UTF16.self)
    }

    /// XLUnicodeString (16-bit count) or ShortXLUnicodeString (8-bit count): count, flags, characters.
    mutating func unicodeString(shortCount: Bool = false) throws -> String {
        let cch = shortCount ? try byte() : try u16()
        let flags = try byte()
        return try chars(cch, highByte: flags & 1 != 0)
    }

    /// XLUnicodeRichExtendedString (SST entries): skips rich-text runs and phonetic data.
    mutating func richExtendedString() throws -> String {
        let cch = try u16()
        let flags = try byte()
        let runs = flags & 0x08 != 0 ? try u16() : 0
        let ext = flags & 0x04 != 0 ? try u32() : 0
        let s = try chars(cch, highByte: flags & 1 != 0)
        try skip(runs * 4)
        try skip(ext)
        return s
    }
}

nonisolated private enum BIFF8 {
    enum T {
        static let bof = 0x0809, eof = 0x000A, boundSheet = 0x0085, sst = 0x00FC, date1904 = 0x0022
        static let format = 0x041E, xf = 0x00E0, filePass = 0x002F
        static let labelSST = 0x00FD, label = 0x0204, rstring = 0x00D6, number = 0x0203, rk = 0x027E
        static let mulRK = 0x00BD, boolErr = 0x0205, formula = 0x0006, string = 0x0207
    }

    struct Sheet { let name: String; let offset: Int; let type: Int }

    struct Globals {
        var sheets: [Sheet] = []
        var sst: [String] = []
        var date1904 = false
        var formats: [Int: String] = [:]
        var xfFormats: [Int] = []
        var xfKinds: [XLSReader.DateKind?] = []
    }

    static func parse(_ stream: [UInt8]) throws -> [SpreadsheetSheet] {
        let g = try globals(stream)
        return try g.sheets.compactMap { sheet in
            guard sheet.type == 0 else { return nil }                   // 1 macro, 2 chart, 6 VB module
            return try worksheet(stream, sheet, g)
        }
    }

    static func checkBOF(_ r: (type: Int, data: [UInt8])?) throws -> Int {
        guard let r else { throw XLSReader.corrupt }
        guard r.type == T.bof else {
            if [0x0009, 0x0209, 0x0409].contains(r.type) { throw XLSReader.tooOld }    // BIFF2–4
            throw XLSReader.corrupt
        }
        let d = Bytes(r.data)
        let version = try d.u16(0)
        if version != 0x0600, version != 0 { throw XLSReader.tooOld }                  // BIFF5 = 0x0500
        return try d.u16(2)
    }

    static func globals(_ stream: [UInt8]) throws -> Globals {
        var reader = RecordReader(s: stream, pos: 0)
        _ = try checkBOF(try reader.next())
        var g = Globals()
        while let r = try reader.next() {
            let d = Bytes(r.data)
            switch r.type {
            case T.eof: break
            case T.filePass: throw XLSReader.encrypted
            case T.date1904: g.date1904 = try d.u16(0) == 1
            case T.boundSheet:
                var seg = SegmentReader([Array(r.data.dropFirst(6))])
                let name = try seg.unicodeString(shortCount: true)
                g.sheets.append(Sheet(name: name, offset: Int(try d.u32(0)), type: try d.u8(5)))
            case T.format:
                var seg = SegmentReader([Array(r.data.dropFirst(2))] + (try reader.continues()))
                g.formats[try d.u16(0)] = try seg.unicodeString()
            case T.xf:
                g.xfFormats.append(try d.u16(2))
            case T.sst:
                let total = Int(try d.u32(4))
                var seg = SegmentReader([Array(r.data.dropFirst(8))] + (try reader.continues()))
                g.sst.reserveCapacity(min(total, stream.count / 3))
                for _ in 0..<total {
                    if seg.atEnd { break }
                    g.sst.append(try seg.richExtendedString())
                }
            default: break
            }
            if r.type == T.eof { break }
        }
        g.xfKinds = g.xfFormats.map { XLSReader.dateKind(formatID: $0, formatString: g.formats[$0]) }
        return g
    }

    static func worksheet(_ stream: [UInt8], _ sheet: Sheet, _ g: Globals) throws -> SpreadsheetSheet? {
        guard sheet.offset >= 0, sheet.offset < stream.count else { throw XLSReader.corrupt }
        var reader = RecordReader(s: stream, pos: sheet.offset)
        guard try checkBOF(try reader.next()) == 0x0010 else { return nil }   // not a worksheet substream

        var cells: [Int: String] = [:]
        var maxRow = -1, maxCol = -1
        func set(_ row: Int, _ col: Int, _ text: String) {
            guard col < 256, !text.isEmpty else { return }           // BIFF8: 65536 × 256
            cells[row << 8 | col] = text
            maxRow = max(maxRow, row)
            maxCol = max(maxCol, col)
        }
        func number(_ v: Double, xf: Int) -> String {
            if xf >= 0, xf < g.xfKinds.count, let kind = g.xfKinds[xf],
               let text = XLSReader.dateText(v, kind: kind, date1904: g.date1904) { return text }
            return XLSReader.numberText(v)
        }
        func rk(_ raw: UInt32) -> Double {
            let v: Double = raw & 0x02 != 0
                ? Double(Int32(bitPattern: raw) >> 2)
                : Double(bitPattern: UInt64(raw & 0xFFFF_FFFC) << 32)
            return raw & 0x01 != 0 ? v / 100 : v
        }

        var depth = 1                       // embedded chart substreams (BOF…EOF) are nested and skipped
        var pendingString: (row: Int, col: Int)?
        while let r = try reader.next() {
            if r.type == T.bof { depth += 1; continue }
            if r.type == T.eof { depth -= 1; if depth == 0 { break }; continue }
            guard depth == 1 else { continue }
            let d = Bytes(r.data)
            switch r.type {
            case T.labelSST:
                let i = Int(try d.u32(6))
                set(try d.u16(0), try d.u16(2), i < g.sst.count ? g.sst[i] : "")
            case T.label, T.rstring:
                var seg = SegmentReader([Array(r.data.dropFirst(6))] + (try reader.continues()))
                set(try d.u16(0), try d.u16(2), try seg.unicodeString())
            case T.number:
                set(try d.u16(0), try d.u16(2), number(try d.f64(6), xf: try d.u16(4)))
            case T.rk:
                set(try d.u16(0), try d.u16(2), number(rk(try d.u32(6)), xf: try d.u16(4)))
            case T.mulRK:
                let row = try d.u16(0), first = try d.u16(2)
                for k in 0..<max(0, (d.count - 6) / 6) {
                    let o = 4 + 6 * k
                    set(row, first + k, number(rk(try d.u32(o + 2)), xf: try d.u16(o)))
                }
            case T.boolErr:
                let v = try d.u8(6)
                let text = try d.u8(7) == 0 ? (v != 0 ? "TRUE" : "FALSE") : XLSReader.errorText(v)
                set(try d.u16(0), try d.u16(2), text)
            case T.formula:
                let row = try d.u16(0), col = try d.u16(2)
                pendingString = nil
                if try d.u16(12) == 0xFFFF {
                    switch try d.u8(6) {
                    case 0: pendingString = (row, col)                  // value in the following STRING record
                    case 1: set(row, col, try d.u8(8) != 0 ? "TRUE" : "FALSE")
                    case 2: set(row, col, XLSReader.errorText(try d.u8(8)))
                    default: break                                      // 3: empty string
                    }
                } else {
                    set(row, col, number(try d.f64(6), xf: try d.u16(4)))
                }
            case T.string:
                var seg = SegmentReader([r.data] + (try reader.continues()))
                let text = try seg.unicodeString()
                if let cell = pendingString { set(cell.row, cell.col, text) }
                pendingString = nil
            default: break
            }
        }

        guard maxRow >= 0 else { return SpreadsheetSheet(name: sheet.name, rows: []) }
        let rows = (0...maxRow).map { r in (0...maxCol).map { c in cells[r << 8 | c] ?? "" } }
        return SpreadsheetSheet(name: sheet.name, rows: rows)
    }
}
