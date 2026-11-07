import Foundation
import Security

public enum KeychainError: Error, Equatable {
    /// No password is stored for this hotspot.
    case notFound
    /// The stored item isn't a UTF-8 password.
    case unreadable
    case failed(status: Int32, description: String)
}

/// Where the configured hotspot's password is kept, keyed by its network name.
public protocol HotspotPasswordStoring {
    func save(_ password: String, ssid: String) throws(KeychainError)
    func password(ssid: String) throws(KeychainError) -> String
    func delete(ssid: String) throws(KeychainError)
}

/// The Keychain HotspotPasswordStoring backend: the app's own generic-password
/// item in the login keychain, one per hotspot name, under `service`.
///
/// The keychain lets the process that created an item read it silently. Any
/// other program, or a rebuilt one with a new code signature, gets a macOS
/// prompt asking to allow access.
public struct HotspotPasswordStore: HotspotPasswordStoring {
    public static let service = "who-needs-sleep.hotspot"

    public init() {}

    public func save(_ password: String, ssid: String) throws(KeychainError) {
        let data = Data(password.utf8)
        let status = SecItemUpdate(Self.query(ssid: ssid) as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = Self.query(ssid: ssid)
            item[kSecValueData] = data
            item[kSecAttrLabel] = "who-needs-sleep hotspot password (\(ssid))"
            try Self.check(SecItemAdd(item as CFDictionary, nil))
        } else {
            try Self.check(status)
        }
    }

    public func password(ssid: String) throws(KeychainError) -> String {
        var item = Self.query(ssid: ssid)
        item[kSecReturnData] = true
        item[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        try Self.check(SecItemCopyMatching(item as CFDictionary, &result))
        guard let data = result as? Data, let password = String(data: data, encoding: .utf8) else {
            throw .unreadable
        }
        return password
    }

    public func delete(ssid: String) throws(KeychainError) {
        try Self.check(SecItemDelete(Self.query(ssid: ssid) as CFDictionary))
    }

    private static func query(ssid: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: ssid]
    }

    private static func check(_ status: OSStatus) throws(KeychainError) {
        switch status {
        case errSecSuccess: return
        case errSecItemNotFound: throw .notFound
        default:
            let description = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
            throw .failed(status: status, description: description)
        }
    }
}
