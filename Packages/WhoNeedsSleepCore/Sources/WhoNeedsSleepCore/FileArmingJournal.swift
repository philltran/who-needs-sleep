import Foundation

/// The journal as a small JSON file, replaced atomically on each write so a
/// crash mid-write leaves the previous entry or the new one, never half.
public final class FileArmingJournal: ArmingJournal {
    private let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// `~/Library/Application Support/who-needs-sleep/journal.json`.
    public static func standard() -> FileArmingJournal {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return FileArmingJournal(
            url: support.appendingPathComponent("who-needs-sleep", isDirectory: true)
                .appendingPathComponent("journal.json"))
    }

    public func read() throws(JournalError) -> JournalEntry? {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            let error = error as NSError
            if error.domain == NSCocoaErrorDomain, error.code == NSFileReadNoSuchFileError { return nil }
            throw .unreadable
        }
        do {
            return try JSONDecoder().decode(JournalEntry.self, from: data)
        } catch {
            throw .unreadable
        }
    }

    public func write(_ entry: JournalEntry) throws(JournalError) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(entry).write(to: url, options: .atomic)
        } catch {
            throw .unwritable
        }
    }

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
