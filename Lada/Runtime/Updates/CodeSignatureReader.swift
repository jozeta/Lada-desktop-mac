import Foundation
import Security

/// Reads code signatures with the Security framework (`SecStaticCode`), no `codesign` process.
public struct CodeSignatureReader: CodeSignatureReading {
    /// Strict validation of every architecture and all nested code (frameworks, helpers).
    static let validityFlags = SecCSFlags(
        rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode
    )

    public init() {}

    public func teamID(of url: URL) throws -> String? {
        let code = try staticCode(for: url)
        return try Self.teamID(of: code)
    }

    public func isValid(_ url: URL) -> Bool {
        guard let code = try? staticCode(for: url) else { return false }
        return SecStaticCodeCheckValidity(code, Self.validityFlags, nil) == errSecSuccess
    }

    public func isNotarized(_ url: URL) -> Bool {
        guard let code = try? staticCode(for: url) else { return false }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString("notarized" as CFString, [], &requirement) == errSecSuccess,
              let requirement else {
            return false
        }
        return SecStaticCodeCheckValidity(code, Self.validityFlags, requirement) == errSecSuccess
    }

    /// The Team ID of the running Låda, read from its own signature; nil for debug and ad-hoc builds.
    public static func runningTeamID() -> String? {
        var running: SecCode?
        guard SecCodeCopySelf([], &running) == errSecSuccess, let running else { return nil }
        var code: SecStaticCode?
        guard SecCodeCopyStaticCode(running, [], &code) == errSecSuccess, let code else { return nil }
        return try? teamID(of: code)
    }

    private func staticCode(for url: URL) throws -> SecStaticCode {
        var code: SecStaticCode?
        let status = SecStaticCodeCreateWithPath(url as CFURL, [], &code)
        guard status == errSecSuccess, let code else { throw UpdateError.invalidSignature }
        return code
    }

    private static func teamID(of code: SecStaticCode) throws -> String? {
        var info: CFDictionary?
        let status = SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        guard status == errSecSuccess, let dictionary = info as? [String: Any] else {
            throw UpdateError.invalidSignature
        }
        let team = dictionary[kSecCodeInfoTeamIdentifier as String] as? String
        return team?.isEmpty == false ? team : nil
    }
}
