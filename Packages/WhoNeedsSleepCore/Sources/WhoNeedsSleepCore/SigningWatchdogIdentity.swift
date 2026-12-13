import Foundation
import Security

extension WatchdogIdentity {
    /// Reads the identity from an executable's code signature on disk, as
    /// macOS pins it when registering: the Team ID and signing identifier
    /// when there's a Team ID, otherwise the code hash. The signature isn't
    /// validated, only read. Nil when the file can't be read or isn't signed.
    public static func read(executableAt url: URL) -> WatchdogIdentity? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        return read(code)
    }

    /// Reads the running process's own identity, the same way, from the
    /// code it was started from. Nil when it can't be read.
    public static func readOwn() -> WatchdogIdentity? {
        var running: SecCode?
        var code: SecStaticCode?
        guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
            SecCodeCopyStaticCode(running, [], &code) == errSecSuccess, let code
        else { return nil }
        return read(code)
    }

    private static func read(_ code: SecStaticCode) -> WatchdogIdentity? {
        var information: CFDictionary?
        guard
            SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information)
                == errSecSuccess,
            let information = information as? [String: Any],
            let cdhash = information[kSecCodeInfoUnique as String] as? Data
        else { return nil }
        if let team = information[kSecCodeInfoTeamIdentifier as String] as? String,
            let identifier = information[kSecCodeInfoIdentifier as String] as? String
        {
            return .team(id: team, signingIdentifier: identifier)
        }
        return .cdhash(cdhash.map { String(format: "%02x", $0) }.joined())
    }
}
