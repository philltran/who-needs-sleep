import Foundation

/// One value as a small JSON file, the store the journals share. Each write
/// replaces the file atomically, so a crash mid-write leaves the previous
/// value or the new one, never half.
public struct JSONFileStore<Value: Codable>: Sendable {
    public let url: URL
    /// Removes the file at a URL: `FileManager`'s, or in tests one that fails.
    private let removeItem: @Sendable (URL) throws -> Void

    public init(url: URL) {
        self.init(url: url) { try FileManager.default.removeItem(at: $0) }
    }

    init(url: URL, removeItem: @escaping @Sendable (URL) throws -> Void) {
        self.url = url
        self.removeItem = removeItem
    }

    /// `~/Library/Application Support/who-needs-sleep/<name>`.
    public static func standard(named name: String) -> JSONFileStore {
        JSONFileStore(url: AppSupport.directory.appendingPathComponent(name))
    }

    /// The stored value, or nil when there is no file.
    public func read() throws(JournalError) -> Value? {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            let error = error as NSError
            if error.domain == NSCocoaErrorDomain, error.code == NSFileReadNoSuchFileError { return nil }
            throw .unreadable
        }
        do {
            return try JSONDecoder().decode(Value.self, from: data)
        } catch {
            throw .unreadable
        }
    }

    /// Writes the value, creating the directory.
    public func write(_ value: Value) throws(JournalError) {
        do {
            let data = try JSONEncoder().encode(value)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            throw .unwritable
        }
    }

    /// Removes the file; one already gone counts as cleared.
    public func clear() throws(JournalError) {
        do {
            try removeItem(url)
        } catch {
            let error = error as NSError
            if error.domain == NSCocoaErrorDomain, error.code == NSFileNoSuchFileError { return }
            throw .unwritable
        }
    }
}
