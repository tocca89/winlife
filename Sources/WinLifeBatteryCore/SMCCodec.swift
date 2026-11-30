import Foundation

/// Four-character SMC codes ("CHTE", "ui8 ", "flt ").
public enum FourCC {
    /// nil unless `s` is exactly four printable ASCII characters.
    public static func code(_ s: String) -> UInt32? {
        let u = Array(s.utf8)
        guard u.count == 4, u.allSatisfy({ $0 >= 0x20 && $0 <= 0x7e }) else { return nil }
        return u.reduce(0) { $0 << 8 | UInt32($1) }
    }

    public static func string(_ v: UInt32) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((v >> UInt32($0)) & 0xff) }
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// A key's raw bytes plus its declared type, with decoding for the common types.
public struct SMCValue: Equatable, Sendable {
    public let key: String
    public let type: String
    public let bytes: [UInt8]

    public init(key: String, type: String, bytes: [UInt8]) {
        self.key = key
        self.type = type
        self.bytes = bytes
    }

    /// Apple Silicon SMC stores integers and floats little-endian; Intel SMC used big-endian.
    #if arch(arm64)
    public static let hostLittleEndian = true
    #else
    public static let hostLittleEndian = false
    #endif

    public var hex: String { bytes.map { String(format: "%02x", $0) }.joined() }

    /// Numeric value for ui8/16/32/64, si8/16/32, flt, sp78, fpe2 and flag; nil for hex_/ch8* or a size mismatch.
    public func number(littleEndian: Bool = SMCValue.hostLittleEndian) -> Double? {
        func unsigned(_ n: Int) -> UInt64? {
            guard bytes.count == n else { return nil }
            let ordered = littleEndian ? bytes.reversed() : bytes
            return ordered.reduce(0) { $0 << 8 | UInt64($1) }
        }
        switch type {
        case "ui8 ": return unsigned(1).map { Double($0) }
        case "ui16": return unsigned(2).map { Double($0) }
        case "ui32": return unsigned(4).map { Double($0) }
        case "ui64": return unsigned(8).map { Double($0) }
        case "si8 ": return unsigned(1).map { Double(Int8(bitPattern: UInt8($0))) }
        case "si16": return unsigned(2).map { Double(Int16(bitPattern: UInt16($0))) }
        case "si32": return unsigned(4).map { Double(Int32(bitPattern: UInt32($0))) }
        case "flt ": return unsigned(4).map { Double(Float(bitPattern: UInt32($0))) }
        case "flag": return bytes.count == 1 ? (bytes[0] != 0 ? 1 : 0) : nil
        // Fixed-point types only exist on Intel and are always big-endian.
        case "sp78": return bytes.count == 2 ? Double(Int16(bitPattern: UInt16(bytes[0]) << 8 | UInt16(bytes[1]))) / 256 : nil
        case "fpe2": return bytes.count == 2 ? Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) / 4 : nil
        default: return nil
        }
    }

    /// True if every byte is zero (how "enabled / not inhibited" reads on hex_/ui32 control keys).
    public var isZero: Bool { bytes.allSatisfy { $0 == 0 } }
}

/// MagSafe LED values for the `ACLC` key (from actuallymentor/battery: 03 green, 04 orange, 00 system default;
/// 01 is written there when discharging and turns the LED off).
public enum MagSafeLED: UInt8, Sendable, CaseIterable {
    case system = 0
    case off = 1
    case green = 3
    case orange = 4
}

/// The SMC keys that control charging, and the bytes to write.
///
/// Key names and values are taken from actuallymentor/battery (battery.sh v1.3.4,
/// https://github.com/actuallymentor/battery, MIT License); no code was copied, only the key/value table:
/// - charging inhibit: `CHTE` (newer firmware, ui32: 01000000 = inhibit, 00000000 = allow);
///   legacy `CH0B` + `CH0C` (02 = inhibit, 00 = allow).
/// - adapter disable (force discharge on AC): `CHIE` (08 = adapter off, 00 = on); else `CH0J`, else `CH0I` (01 / 00).
/// - MagSafe LED: `ACLC`.
public enum ChargeControl {
    public struct Write: Equatable, Sendable {
        public let key: String
        public let bytes: [UInt8]
        public init(_ key: String, _ bytes: [UInt8]) { self.key = key; self.bytes = bytes }
    }

    /// Every key the module looks at (existence probe / diagnostics).
    public static let probeKeys = ["CHTE", "CH0B", "CH0C", "CHIE", "CH0J", "CH0I", "ACLC", "CHLT"]

    /// Writes that allow or inhibit charging; nil if this Mac has no known inhibit key.
    public static func chargingWrites(enabled: Bool, available: Set<String>) -> [Write]? {
        if available.contains("CHTE") { return [Write("CHTE", enabled ? [0, 0, 0, 0] : [1, 0, 0, 0])] }
        if available.contains("CH0B") {
            let v: UInt8 = enabled ? 0x00 : 0x02
            var w = [Write("CH0B", [v])]
            if available.contains("CH0C") { w.append(Write("CH0C", [v])) }
            return w
        }
        return nil
    }

    /// Writes that connect or disconnect the power adapter; nil if unsupported.
    public static func adapterWrites(enabled: Bool, available: Set<String>) -> [Write]? {
        if available.contains("CHIE") { return [Write("CHIE", [enabled ? 0x00 : 0x08])] }
        if available.contains("CH0J") { return [Write("CH0J", [enabled ? 0x00 : 0x01])] }
        if available.contains("CH0I") { return [Write("CH0I", [enabled ? 0x00 : 0x01])] }
        return nil
    }

    public static func ledWrite(_ mode: MagSafeLED, available: Set<String>) -> Write? {
        available.contains("ACLC") ? Write("ACLC", [mode.rawValue]) : nil
    }

    /// Reads back the inhibit state: true = charging allowed, nil = unknown/unsupported.
    public static func chargingEnabled(from value: SMCValue?) -> Bool? {
        guard let value, !value.bytes.isEmpty else { return nil }
        return value.isZero
    }
}
