import Foundation
import Security

/// Names shared by the app, the helper and build.sh (keep them in sync with build.sh).
public enum HelperConstants {
    public static let appBundleID = "app.winlife.WinLife"
    /// Code-signing identifier of the helper binary (build.sh signs it with `--identifier`).
    public static let helperIdentifier = "app.winlife.WinLife.helper"
    public static let machServiceName = "app.winlife.WinLife.helper"
    /// File name in WinLife.app/Contents/Library/LaunchDaemons (SMAppService.daemon(plistName:)).
    public static let plistName = "app.winlife.WinLife.helper.plist"
    /// Bump when the protocol changes; the app re-registers a helper that reports another version.
    public static let version = "1"
    /// With the adapter disabled, the helper reconnects it if the app sends nothing for this long.
    public static let adapterWatchdog: TimeInterval = 10 * 60
}

/// The helper's whole API. Every reply carries nil on success or an error message.
/// Replies arrive on an XPC queue.
@objc public protocol WinLifeHelperProtocol {
    func version(reply: @escaping @Sendable (String) -> Void)
    /// Keys of `ChargeControl.probeKeys` that exist on this Mac.
    func capabilities(reply: @escaping @Sendable ([String]) -> Void)
    func setChargingEnabled(_ enabled: Bool, reply: @escaping @Sendable (String?) -> Void)
    /// false = disconnect the adapter (the Mac runs on battery while plugged in).
    func setAdapterEnabled(_ enabled: Bool, reply: @escaping @Sendable (String?) -> Void)
    /// Raw `MagSafeLED` value; anything else is rejected.
    func setMagSafeLED(_ mode: UInt8, reply: @escaping @Sendable (String?) -> Void)
    /// Diagnostics: "<type> <hex>" of any key, or an error.
    func readKey(_ key: String, reply: @escaping @Sendable (String?, String?) -> Void)
    /// Keeps the adapter watchdog from firing (sent by the app on every control tick while discharging).
    func heartbeat(reply: @escaping @Sendable () -> Void)
}

/// Input validation for helper calls (pure, unit-tested). The helper trusts nothing from the connection.
public enum HelperValidation {
    public static func ledMode(_ raw: UInt8) -> MagSafeLED? { MagSafeLED(rawValue: raw) }

    /// Four printable ASCII characters.
    public static func diagnosticKey(_ key: String) -> String? { FourCC.code(key) == nil ? nil : key }

    /// Apple Team IDs are 10 uppercase letters/digits.
    public static func isValidTeamID(_ s: String) -> Bool {
        s.count == 10 && s.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5a) }
    }

    /// Code-signing requirement string: Apple-issued certificate (Developer ID / Apple Development),
    /// exact identifier and same Team ID. nil if the inputs could inject requirement syntax.
    public static func requirement(identifier: String, teamID: String) -> String? {
        guard isValidTeamID(teamID),
              !identifier.isEmpty,
              identifier.utf8.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5a) || ($0 >= 0x61 && $0 <= 0x7a) || $0 == 0x2e || $0 == 0x2d })
        else { return nil }
        return "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(teamID)\""
    }
}

public enum CodeSigning {
    /// Team ID of the running process' signature; nil when unsigned or ad-hoc signed.
    public static func currentTeamID() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any],
              let team = dict[kSecCodeInfoTeamIdentifier as String] as? String,
              HelperValidation.isValidTeamID(team)
        else { return nil }
        return team
    }
}
