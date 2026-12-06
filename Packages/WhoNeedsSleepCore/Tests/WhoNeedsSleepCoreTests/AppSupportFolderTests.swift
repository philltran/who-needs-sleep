import Foundation
import Testing
import WhoNeedsSleepCore

/// Where the app keeps its files: the paths only, nothing is created.
@Suite("Application Support folder")
struct AppSupportFolderTests {
    let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("who-needs-sleep", isDirectory: true)

    @Test("the socket is wns.sock in the app's Application Support folder")
    func socketPath() {
        #expect(CLISocket.standardPath() == folder.appendingPathComponent("wns.sock").path)
    }

    @Test("the socket sits in the same folder as the JSON stores (journal and safety latch)")
    func socketNextToJournal() {
        let socket = URL(fileURLWithPath: CLISocket.standardPath())
        let journal = JSONFileStore<JournalEntry>.standard(named: "journal.json").url

        #expect(socket.deletingLastPathComponent().path == journal.deletingLastPathComponent().path)
    }

    @Test("the single-instance lock is app.lock in the same folder, one per user whichever copy of the app runs")
    func lockPath() {
        #expect(FileSingleInstanceLock.standard().path == folder.appendingPathComponent("app.lock").path)
    }
}
