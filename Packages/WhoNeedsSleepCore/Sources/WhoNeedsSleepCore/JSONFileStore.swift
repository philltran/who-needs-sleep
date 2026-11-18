import Foundation

/// One value as a small JSON file, the store the journals share. Each write
/// replaces the file atomically, so a crash mid-write leaves the previous
/// value or the new one, never half.
public struct JSONFileStore<Value: Codable>: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// `~/Library/Application Support/who-needs-sleep/<name>`.
    public static func standard(named name: String) -> JSONFileStore {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return JSONFileStore(
            url: support.appendingPathComponent("who-needs-sleep", isDirectory: true)
                .appendingPathComponent(name))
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
            try FileManager.default.removeItem(at: url)
        } catch {
            let error = error as NSError
            if error.domain == NSCocoaErrorDomain, error.code == NSFileNoSuchFileError { return }
            throw .unwritable
        }
    }
}
