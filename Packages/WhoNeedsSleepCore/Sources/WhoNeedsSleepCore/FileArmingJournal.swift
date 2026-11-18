import Foundation

/// The journal as a small JSON file, replaced atomically on each write so a
/// crash mid-write leaves the previous entry or the new one, never half.
public final class FileArmingJournal: ArmingJournal {
    private let store: JSONFileStore<JournalEntry>

    public convenience init(url: URL) {
        self.init(store: JSONFileStore(url: url))
    }

    private init(store: JSONFileStore<JournalEntry>) {
        self.store = store
    }

    /// `~/Library/Application Support/who-needs-sleep/journal.json`.
    public static func standard() -> FileArmingJournal {
        FileArmingJournal(store: .standard(named: "journal.json"))
    }

    public func read() throws(JournalError) -> JournalEntry? {
        try store.read()
    }

    public func write(_ entry: JournalEntry) throws(JournalError) {
        try store.write(entry)
    }

    public func clear() throws(JournalError) {
        try store.clear()
    }
}
