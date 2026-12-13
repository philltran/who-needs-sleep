import Foundation
import Testing
import WhoNeedsSleepCore

/// Reading a watchdog identity from a code signature on disk. Real
/// registrations are never touched; only files are read.
@Suite("Watchdog identity")
struct WatchdogIdentityTests {
    @Test("a signed executable has an identity, and the same one each time it's read")
    func signedExecutable() throws {
        let ls = URL(filePath: "/bin/ls")

        let identity = try #require(WatchdogIdentity.read(executableAt: ls))

        #expect(WatchdogIdentity.read(executableAt: ls) == identity)
    }

    @Test("an executable with no Team ID is its code hash: 40 lowercase hex characters, its own")
    func codeHash() throws {
        let ls = try #require(WatchdogIdentity.read(executableAt: URL(filePath: "/bin/ls")))
        let cat = try #require(WatchdogIdentity.read(executableAt: URL(filePath: "/bin/cat")))

        guard case .cdhash(let hex) = ls else {
            Issue.record("expected a code hash, got \(ls)")
            return
        }
        #expect(hex.count == 40)
        #expect(hex.allSatisfy { "0123456789abcdef".contains($0) })
        #expect(ls != cat)
    }

    /// Xcode is signed with a Team ID, and `swift test` needs Xcode, so it's
    /// normally there. Skipped when the developer directory isn't an Xcode.
    @Test(
        "an executable with a Team ID is its team and signing identifier",
        .enabled(if: Self.xcodeExecutable != nil, "needs Xcode, which is signed with a Team ID"))
    func team() throws {
        let xcode = try #require(Self.xcodeExecutable)

        let identity = WatchdogIdentity.read(executableAt: xcode)

        guard case .team(let id, let signingIdentifier) = identity else {
            Issue.record("expected a Team ID, got \(String(describing: identity))")
            return
        }
        #expect(!id.isEmpty)
        #expect(signingIdentifier == "com.apple.dt.Xcode")
    }

    /// The active Xcode's own executable, found from `DEVELOPER_DIR` or
    /// `xcode-select -p`; nil when that isn't an Xcode.
    static let xcodeExecutable: URL? = {
        var developerDir = ProcessInfo.processInfo.environment["DEVELOPER_DIR"]
        if developerDir == nil {
            let xcodeSelect = Process()
            let output = Pipe()
            xcodeSelect.executableURL = URL(filePath: "/usr/bin/xcode-select")
            xcodeSelect.arguments = ["-p"]
            xcodeSelect.standardOutput = output
            xcodeSelect.standardError = FileHandle.nullDevice
            guard (try? xcodeSelect.run()) != nil else { return nil }
            xcodeSelect.waitUntilExit()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            developerDir = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let developerDir, developerDir.hasSuffix("/Contents/Developer") else { return nil }
        let executable = URL(filePath: developerDir).deletingLastPathComponent().appending(path: "MacOS/Xcode")
        return FileManager.default.isExecutableFile(atPath: executable.path(percentEncoded: false)) ? executable : nil
    }()

    /// The process's executable as the kernel has it, so the test doesn't
    /// depend on what the test host's `Bundle.main` reports.
    @Test("the running process's own identity is its executable's")
    func own() throws {
        let executable = try #require(SystemProcesses().executable(of: getpid()))

        let identity = try #require(WatchdogIdentity.readOwn())

        #expect(identity == WatchdogIdentity.read(executableAt: executable))
    }

    @Test("a missing executable has no identity")
    func missing() {
        let missing = URL(filePath: "/nonexistent/WhoNeedsSleepWatchdog-\(UUID().uuidString)")

        #expect(WatchdogIdentity.read(executableAt: missing) == nil)
    }

    @Test("an unsigned file has no identity")
    func unsigned() throws {
        let file = URL.temporaryDirectory.appending(path: "who-needs-sleep-tests-\(UUID().uuidString)")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        #expect(WatchdogIdentity.read(executableAt: file) == nil)
    }
}
