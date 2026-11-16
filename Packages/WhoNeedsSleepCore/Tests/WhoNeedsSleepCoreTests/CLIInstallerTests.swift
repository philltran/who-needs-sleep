import Foundation
import Testing
import WhoNeedsSleepCore

/// "Install Command-Line Tool…": linking `~/.local/bin/wns` to the bundled
/// binary, against an in-memory file system and once against a real
/// throwaway home.
@Suite("Installing wns")
struct CLIInstallerTests {
    let home = "/Users/someone"
    let binary = "/Applications/WhoNeedsSleep.app/Contents/Helpers/wns"
    let bin = "/Users/someone/.local/bin"
    let link = "/Users/someone/.local/bin/wns"
    let onPath = "/usr/bin:/bin:/Users/someone/.local/bin:/opt/homebrew/bin"

    func install(_ files: FakeFileSystem, path: String?) -> CLIInstallResult {
        CLIInstaller.install(binary: binary, home: home, pathVariable: path, fileSystem: files)
    }

    @Test("a missing ~/.local/bin is made 0755 and wns linked into it")
    func freshInstall() {
        let files = FakeFileSystem(executables: [binary])

        let result = install(files, path: onPath)

        #expect(result == CLIInstallResult(outcome: .installed, link: link, onPath: true))
        #expect(files.items[bin] == .directory(mode: 0o755))
        #expect(files.items[link] == .symlink(to: binary))
    }

    @Test("an existing ~/.local/bin is used as it is")
    func existingDirectory() {
        let files = FakeFileSystem(executables: [binary], items: [bin: .directory(mode: 0o700)])

        #expect(install(files, path: onPath).outcome == .installed)
        #expect(files.items[bin] == .directory(mode: 0o700))
        #expect(files.items[link] == .symlink(to: binary))
    }

    @Test("the precheck catches what fails before any PATH is read")
    func precheck() {
        #expect(CLIInstaller.precheck(binary: binary, fileSystem: FakeFileSystem(executables: [binary])) == nil)
        #expect(CLIInstaller.precheck(binary: binary, fileSystem: FakeFileSystem(executables: [])) == .binaryMissing)
        let translocated = "/private/var/folders/ab/T/AppTranslocation/1/d/WhoNeedsSleep.app/Contents/Helpers/wns"
        #expect(
            CLIInstaller.precheck(binary: translocated, fileSystem: FakeFileSystem(executables: [translocated]))
                == .translocated)
    }

    @Test("a link that's already right is left alone")
    func alreadyInstalled() {
        let files = FakeFileSystem(
            executables: [binary], items: [bin: .directory(mode: 0o755), link: .symlink(to: binary)])

        #expect(install(files, path: onPath).outcome == .alreadyInstalled)
        #expect(files.changes == [])
    }

    @Test("a link to somewhere else, such as an older copy of the app, is replaced")
    func replacesSymlink() {
        let files = FakeFileSystem(
            executables: [binary],
            items: [bin: .directory(mode: 0o755), link: .symlink(to: "/Users/someone/Downloads/WhoNeedsSleep.app/Contents/Helpers/wns")])

        #expect(install(files, path: onPath).outcome == .replaced)
        #expect(files.items[link] == .symlink(to: binary))
        // Renamed over the old link, so wns is never missing in between.
        #expect(!files.changes.contains("unlink \(link)"))
        #expect(files.changes.last?.hasPrefix("rename ") == true)
        #expect(files.changes.last?.hasSuffix(" -> \(link)") == true)
        #expect(files.items.keys.filter { $0.hasPrefix(bin + "/.wns-") } == [])
    }

    @Test("a replacement that can't be renamed into place leaves the old link and no temporary one")
    func replaceRenameFails() {
        let old = "/Users/someone/Downloads/WhoNeedsSleep.app/Contents/Helpers/wns"
        let files = FakeFileSystem(
            executables: [binary], items: [bin: .directory(mode: 0o755), link: .symlink(to: old)],
            failingRename: true)

        #expect(install(files, path: onPath).outcome == .failed(.couldNotLink))
        #expect(files.items[link] == .symlink(to: old))
        #expect(files.items.keys.filter { $0.hasPrefix(bin + "/.wns-") } == [])
    }

    @Test("an app macOS translocated installs nothing, and says to move it to Applications first")
    func translocated() {
        let files = FakeFileSystem(executables: [
            "/private/var/folders/ab/xyz/T/AppTranslocation/0F1E2D3C/d/WhoNeedsSleep.app/Contents/Helpers/wns"
        ])

        let result = CLIInstaller.install(
            binary: "/private/var/folders/ab/xyz/T/AppTranslocation/0F1E2D3C/d/WhoNeedsSleep.app/Contents/Helpers/wns",
            home: home, pathVariable: onPath, fileSystem: files)

        #expect(result.outcome == .failed(.translocated))
        #expect(files.changes == [])
        #expect(result.title == "Couldn't install wns")
        #expect(
            result.message
                == "macOS is running who-needs-sleep from a temporary copy (App Translocation), so a link to it would break. Move the app to the Applications folder, open it from there, and try again.")
    }

    @Test("a real file named wns is never replaced")
    func fileInTheWay() {
        let files = FakeFileSystem(executables: [binary], items: [bin: .directory(mode: 0o755), link: .file])

        let result = install(files, path: onPath)

        #expect(result.outcome == .failed(.fileInTheWay))
        #expect(files.items[link] == .file)
        #expect(result.message == "~/.local/bin/wns is already there and isn't a link, so it was left alone. Move it away and try again.")
    }

    @Test("~/.local/bin that links to a directory is used")
    func binIsALinkToADirectory() {
        let files = FakeFileSystem(
            executables: [binary], items: [bin: .symlink(to: "/Volumes/tools/bin"), "/Volumes/tools/bin": .directory(mode: 0o755)])

        #expect(install(files, path: onPath).outcome == .installed)
        #expect(files.items[link] == .symlink(to: binary))
    }

    @Test("~/.local/bin that links to nothing is an error")
    func binIsADanglingLink() {
        let files = FakeFileSystem(executables: [binary], items: [bin: .symlink(to: "/nowhere")])

        #expect(install(files, path: onPath).outcome == .failed(.notADirectory))
        #expect(files.changes == [])
    }

    @Test("~/.local/bin that's a file is an error")
    func binIsAFile() {
        let files = FakeFileSystem(executables: [binary], items: [bin: .file])

        #expect(install(files, path: onPath).outcome == .failed(.notADirectory))
        #expect(files.changes == [])
    }

    @Test("a bundle without the wns binary installs nothing")
    func binaryMissing() {
        let files = FakeFileSystem(executables: [])

        #expect(install(files, path: onPath).outcome == .failed(.binaryMissing))
        #expect(files.changes == [])
    }

    @Test("a directory or link that can't be made is an error")
    func cannotCreate() {
        let noDirectory = FakeFileSystem(executables: [binary], failing: true)
        #expect(install(noDirectory, path: onPath).outcome == .failed(.couldNotCreateDirectory))

        let noLink = FakeFileSystem(executables: [binary], items: [bin: .directory(mode: 0o755)], failing: true)
        #expect(install(noLink, path: onPath).outcome == .failed(.couldNotLink))
    }

    @Test(
        "PATH counts ~/.local/bin however it's written",
        arguments: [
            "/Users/someone/.local/bin", "/usr/bin:/Users/someone/.local/bin/", "/Users/someone/.local/./bin:/bin",
            "/bin::/Users/someone/.local/bin",
        ])
    func onPathVariants(path: String) {
        #expect(install(FakeFileSystem(executables: [binary]), path: path).onPath == true)
    }

    @Test("PATH without ~/.local/bin is reported, with what to add")
    func notOnPath() {
        let result = install(FakeFileSystem(executables: [binary]), path: "/usr/bin:/bin:/Users/someone/.local")

        #expect(result.onPath == false)
        #expect(result.title == "Installed wns")
        #expect(
            result.message == """
                ~/.local/bin/wns now links to the copy inside who-needs-sleep.

                ~/.local/bin isn't on your PATH. Add this line to your shell's startup file, such as ~/.zshrc, then open a new terminal window:
                export PATH="$HOME/.local/bin:$PATH"
                """)
    }

    @Test("a PATH that couldn't be read says so")
    func unknownPath() {
        let result = install(FakeFileSystem(executables: [binary]), path: nil)

        #expect(result.onPath == nil)
        #expect(
            result.message == """
                ~/.local/bin/wns now links to the copy inside who-needs-sleep.

                Couldn't check whether ~/.local/bin is on your PATH. If `wns` isn't found, add this line to your shell's startup file, such as ~/.zshrc:
                export PATH="$HOME/.local/bin:$PATH"
                """)
    }

    @Test("on PATH, it says how to try it")
    func onPathMessage() {
        let result = install(FakeFileSystem(executables: [binary]), path: onPath)

        #expect(result.title == "Installed wns")
        #expect(
            result.message == """
                ~/.local/bin/wns now links to the copy inside who-needs-sleep.

                Run `wns status` in a new terminal window to try it.
                """)
    }

    @Test("on a real file system: it makes the directory and link, then leaves them alone, and never replaces a file")
    func realFileSystem() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("wns-install-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(atPath: home) }
        let binary = home + "/WhoNeedsSleep.app/Contents/Helpers/wns"
        try FileManager.default.createDirectory(
            atPath: (binary as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        #expect(FileManager.default.createFile(atPath: binary, contents: Data(), attributes: [.posixPermissions: 0o755]))
        let files = LocalFileSystem()

        let first = CLIInstaller.install(binary: binary, home: home, pathVariable: "", fileSystem: files)
        #expect(first.outcome == .installed)
        let attributes = try FileManager.default.attributesOfItem(atPath: home + "/.local/bin")
        #expect(attributes[.posixPermissions] as? Int == 0o755)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: home + "/.local/bin/wns") == binary)

        let second = CLIInstaller.install(binary: binary, home: home, pathVariable: "", fileSystem: files)
        #expect(second.outcome == .alreadyInstalled)

        try FileManager.default.removeItem(atPath: home + "/.local/bin/wns")
        try FileManager.default.createSymbolicLink(atPath: home + "/.local/bin/wns", withDestinationPath: "/nowhere/wns")
        #expect(CLIInstaller.install(binary: binary, home: home, pathVariable: "", fileSystem: files).outcome == .replaced)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: home + "/.local/bin/wns") == binary)

        try FileManager.default.removeItem(atPath: home + "/.local/bin/wns")
        #expect(FileManager.default.createFile(atPath: home + "/.local/bin/wns", contents: Data("mine".utf8)))
        #expect(
            CLIInstaller.install(binary: binary, home: home, pathVariable: "", fileSystem: files).outcome
                == .failed(.fileInTheWay))
        #expect(FileManager.default.contents(atPath: home + "/.local/bin/wns") == Data("mine".utf8))
    }
}

/// Paths and what's at each, in memory. `failing` makes every change fail.
final class FakeFileSystem: InstallerFileSystem, @unchecked Sendable {
    enum Item: Equatable {
        case directory(mode: Int)
        case symlink(to: String)
        case file
    }

    private(set) var items: [String: Item]
    private(set) var changes: [String] = []
    private let executables: Set<String>
    private let failing: Bool
    private let failingRename: Bool

    init(executables: Set<String>, items: [String: Item] = [:], failing: Bool = false, failingRename: Bool = false) {
        self.executables = executables
        self.items = items
        self.failing = failing
        self.failingRename = failingRename
    }

    func item(at path: String) -> InstallerItem {
        switch items[path] {
        case nil: .missing
        case .directory: .directory
        case .symlink(let destination): .symlink(to: destination)
        case .file: .other
        }
    }

    func isExecutableFile(at path: String) -> Bool {
        executables.contains(path)
    }

    func directoryExists(at path: String) -> Bool {
        switch items[path] {
        case .directory: true
        case .symlink(let destination): directoryExists(at: destination)
        case .file, nil: false
        }
    }

    func createDirectory(at path: String) throws {
        changes.append("mkdir \(path)")
        if failing { throw CocoaError(.fileWriteNoPermission) }
        items[path] = .directory(mode: 0o755)
    }

    func createSymlink(at path: String, to destination: String) throws {
        changes.append("link \(path)")
        if failing { throw CocoaError(.fileWriteNoPermission) }
        guard items[path] == nil else { throw CocoaError(.fileWriteFileExists) }
        items[path] = .symlink(to: destination)
    }

    /// rename(2): replaces whatever is at `destination`.
    func rename(_ path: String, to destination: String) throws {
        changes.append("rename \(path) -> \(destination)")
        if failing || failingRename { throw CocoaError(.fileWriteNoPermission) }
        items[destination] = items.removeValue(forKey: path)
    }

    func removeSymlink(at path: String) throws {
        changes.append("unlink \(path)")
        if failing { throw CocoaError(.fileWriteNoPermission) }
        items[path] = nil
    }
}
