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
