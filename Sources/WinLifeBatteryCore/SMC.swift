import Foundation
import IOKit

// PRIVATE API ISOLATION: this is the only file that talks to the AppleSMC kernel user client.
// The SMC has no public API. The protocol below (selector 2 = "handle YPC event" + an 80-byte
// SMCParamStruct whose `data8` field picks the operation) is the one used by Apple's own `smc` tool
// and by every open-source SMC reader (smcFanControl, Stats, actuallymentor/battery's bundled smc).
// Reading keys works for any user; writing needs root, which only WinLifeHelper has.

/// Byte layout of the C `SMCParamStruct` (80 bytes). Built as raw bytes with explicit offsets instead of
/// a Swift struct, so the layout does not depend on Swift's struct-packing rules.
public enum SMCParam {
    public static let size = 80
    public static let keyOffset = 0
    public static let dataSizeOffset = 28   // keyInfo.dataSize (UInt32)
    public static let dataTypeOffset = 32   // keyInfo.dataType (FourCC)
    public static let resultOffset = 40
    public static let data8Offset = 42      // operation selector
    public static let data32Offset = 44     // key index for `keyFromIndex`
    public static let bytesOffset = 48      // 32 data bytes
    public static let maxBytes = 32

    /// `IOConnectCallStructMethod` selector of the AppleSMC user client.
    static let kernelSelector: UInt32 = 2

    public enum Op: UInt8 {
        case readBytes = 5
        case writeBytes = 6
        case keyFromIndex = 8
        case keyInfo = 9
    }

    /// Builds a request buffer. Multi-byte header fields are host-endian (they are C integers).
    public static func request(op: Op, key: UInt32, dataSize: UInt32 = 0, dataType: UInt32 = 0,
                               index: UInt32 = 0, bytes: [UInt8] = []) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: size)
        put(&b, keyOffset, key)
        put(&b, dataSizeOffset, dataSize)
        put(&b, dataTypeOffset, dataType)
        put(&b, data32Offset, index)
        b[data8Offset] = op.rawValue
        for (i, v) in bytes.prefix(maxBytes).enumerated() { b[bytesOffset + i] = v }
        return b
    }

    public static func put(_ b: inout [UInt8], _ offset: Int, _ v: UInt32) {
        withUnsafeBytes(of: v) { for i in 0..<4 { b[offset + i] = $0[i] } }
    }

    public static func u32(_ b: [UInt8], _ offset: Int) -> UInt32 {
        b.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
    }
}

/// A key's declared size and type.
public struct SMCKeyInfo: Equatable, Sendable {
    public let size: Int
    public let type: String
}

public enum SMCError: Error, CustomStringConvertible, Equatable {
    case notOpen
    case invalidKey(String)
    case missingKey(String)
    case sizeMismatch(key: String, expected: Int, actual: Int)
    case callFailed(key: String, code: Int32)
    case smcResult(key: String, code: UInt8)

    public var description: String {
        switch self {
        case .notOpen: "AppleSMC not available"
        case .invalidKey(let k): "invalid key \(k)"
        case .missingKey(let k): "key \(k) does not exist on this Mac"
        case .sizeMismatch(let k, let e, let a): "key \(k): expected \(e) bytes, firmware declares \(a)"
        case .callFailed(let k, let c): "key \(k): IOKit error \(c)"
        case .smcResult(let k, let c): "key \(k): SMC result \(c)"
        }
    }
}

/// One open connection to AppleSMC. Not thread-safe: use it from one thread/queue at a time.
public final class SMCConnection {
    private var conn: io_connect_t = 0

    public init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &conn) == KERN_SUCCESS else { return nil }
    }

    deinit { if conn != 0 { IOServiceClose(conn) } }

    private func call(_ input: [UInt8]) -> (kern_return_t, [UInt8]) {
        var inp = input
        var out = [UInt8](repeating: 0, count: SMCParam.size)
        var outSize = SMCParam.size
        let r = IOConnectCallStructMethod(conn, SMCParam.kernelSelector, &inp, SMCParam.size, &out, &outSize)
        return (r, out)
    }

    /// Size and type, or nil if the key doesn't exist (or the firmware refuses to describe it).
    public func keyInfo(_ key: String) -> SMCKeyInfo? {
        guard let k = FourCC.code(key) else { return nil }
        let (r, out) = call(SMCParam.request(op: .keyInfo, key: k))
        guard r == KERN_SUCCESS, out[SMCParam.resultOffset] == 0 else { return nil }
        let size = Int(SMCParam.u32(out, SMCParam.dataSizeOffset))
        guard size > 0, size <= SMCParam.maxBytes else { return nil }
        return SMCKeyInfo(size: size, type: FourCC.string(SMCParam.u32(out, SMCParam.dataTypeOffset)))
    }

    public func exists(_ key: String) -> Bool { keyInfo(key) != nil }

    public func read(_ key: String) throws(SMCError) -> SMCValue {
        guard let k = FourCC.code(key) else { throw .invalidKey(key) }
        guard let info = keyInfo(key) else { throw .missingKey(key) }
        let (r, out) = call(SMCParam.request(op: .readBytes, key: k, dataSize: UInt32(info.size)))
        guard r == KERN_SUCCESS else { throw .callFailed(key: key, code: r) }
        guard out[SMCParam.resultOffset] == 0 else { throw .smcResult(key: key, code: out[SMCParam.resultOffset]) }
        let bytes = Array(out[SMCParam.bytesOffset..<(SMCParam.bytesOffset + info.size)])
        return SMCValue(key: key, type: info.type, bytes: bytes)
    }

    public func value(_ key: String) -> SMCValue? { try? read(key) }

    /// Writes raw bytes. Refuses when the firmware's declared size differs from `bytes.count`
    /// (a wrong-size write is the classic way to corrupt an SMC key). Needs root.
    public func write(_ key: String, bytes: [UInt8]) throws(SMCError) {
        guard let k = FourCC.code(key) else { throw .invalidKey(key) }
        guard let info = keyInfo(key) else { throw .missingKey(key) }
        guard info.size == bytes.count else { throw .sizeMismatch(key: key, expected: bytes.count, actual: info.size) }
        let req = SMCParam.request(op: .writeBytes, key: k, dataSize: UInt32(info.size),
                                   dataType: FourCC.code(info.type) ?? 0, bytes: bytes)
        let (r, out) = call(req)
        guard r == KERN_SUCCESS else { throw .callFailed(key: key, code: r) }
        guard out[SMCParam.resultOffset] == 0 else { throw .smcResult(key: key, code: out[SMCParam.resultOffset]) }
    }

    /// Which of `keys` exist on this Mac.
    public func available(_ keys: [String]) -> Set<String> { Set(keys.filter(exists)) }
}
