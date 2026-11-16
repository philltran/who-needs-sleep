import Foundation

/// What's at a path, without following a symlink there.
public enum InstallerItem: Sendable, Equatable {
    case missing
    case directory
    case symlink(to: String)
    /// A file, or anything else that isn't a directory or a symlink.
    case other
}

/// The file system as the installer sees it.
public protocol InstallerFileSystem {
    func item(at path: String) -> InstallerItem
    /// Whether `path` is a directory, following symlinks.
    func directoryExists(at path: String) -> Bool
    func isExecutableFile(at path: String) -> Bool
    /// Makes `path` and any missing parents, each 0755.
    func createDirectory(at path: String) throws
    /// Fails if anything is already at `path`.
    func createSymlink(at path: String, to destination: String) throws
    /// rename(2): atomically replaces whatever is at `destination`.
    func rename(_ path: String, to destination: String) throws
    func removeSymlink(at path: String) throws
}

/// What "Install Command-Line Tool…" did, with the text to show for it.
public struct CLIInstallResult: Sendable, Equatable {
    public enum Outcome: Sendable, Equatable {
        case installed
        /// A symlink to somewhere else, such as an older copy of the app,
        /// was replaced.
        case replaced
        case alreadyInstalled
        case failed(Failure)
    }

    public enum Failure: Sendable, Equatable {
        /// macOS runs the app from a temporary copy (App Translocation),
        /// which a link would outlive.
        case translocated
        case binaryMissing
        /// `~/.local/bin` is there but isn't a directory.
        case notADirectory
        /// `~/.local/bin/wns` is a real file (or directory), never replaced.
        case fileInTheWay
        case couldNotCreateDirectory
        case couldNotLink
    }

    public var outcome: Outcome
    public var link: String
    /// Whether `~/.local/bin` is on the user's PATH; nil when that couldn't
    /// be read, or for a failure.
    public var onPath: Bool?

    public init(outcome: Outcome, link: String, onPath: Bool?) {
        self.outcome = outcome
        self.link = link
        self.onPath = onPath
    }

    public var title: String {
        switch outcome {
        case .installed, .replaced: "Installed wns"
        case .alreadyInstalled: "wns is already installed"
        case .failed: "Couldn't install wns"
        }
    }

    public var message: String {
        let linked: String
        switch outcome {
        case .installed, .replaced:
            linked = "~/.local/bin/wns now links to the copy inside who-needs-sleep."
        case .alreadyInstalled:
            linked = "~/.local/bin/wns already links to the copy inside who-needs-sleep."
        case .failed(.translocated):
            return "macOS is running who-needs-sleep from a temporary copy (App Translocation), so a link to it would break. Move the app to the Applications folder, open it from there, and try again."
        case .failed(.binaryMissing):
            return "This copy of who-needs-sleep has no wns inside it (Contents/Helpers/wns)."
        case .failed(.notADirectory):
            return "~/.local/bin is there but isn't a folder, so wns can't be linked into it."
        case .failed(.fileInTheWay):
            return "~/.local/bin/wns is already there and isn't a link, so it was left alone. Move it away and try again."
        case .failed(.couldNotCreateDirectory):
            return "~/.local/bin couldn't be created."
        case .failed(.couldNotLink):
            return "~/.local/bin/wns couldn't be linked to the copy inside who-needs-sleep."
        }
        let export = "export PATH=\"$HOME/.local/bin:$PATH\""
        let path =
            switch onPath {
            case true?:
                "Run `wns status` in a new terminal window to try it."
            case false?:
                "~/.local/bin isn't on your PATH. Add this line to your shell's startup file, such as ~/.zshrc, then open a new terminal window:\n\(export)"
            case nil:
                "Couldn't check whether ~/.local/bin is on your PATH. If `wns` isn't found, add this line to your shell's startup file, such as ~/.zshrc:\n\(export)"
            }
        return linked + "\n\n" + path
    }
}

/// Links `~/.local/bin/wns` to the binary inside the app bundle, without
/// sudo. It makes `~/.local/bin` (0755) when it's missing, replaces only a
/// symlink, never a real file, and checks the user's PATH for it. It
/// refuses a translocated app, whose path goes away.
public enum CLIInstaller {
    /// What would fail before anything is touched, checked before the PATH
    /// is read, which can take seconds.
    public static func precheck(binary: String, fileSystem files: some InstallerFileSystem) -> CLIInstallResult.Failure? {
        if binary.contains("/AppTranslocation/") { return .translocated }
        if !files.isExecutableFile(at: binary) { return .binaryMissing }
        return nil
    }

    /// `pathVariable` is the user's PATH, or nil when it couldn't be read.
    public static func install(
        binary: String, home: String, pathVariable: String?, fileSystem files: some InstallerFileSystem
    ) -> CLIInstallResult {
        let bin = (home as NSString).appendingPathComponent(".local/bin")
        let link = (bin as NSString).appendingPathComponent("wns")
        func failed(_ failure: CLIInstallResult.Failure) -> CLIInstallResult {
            CLIInstallResult(outcome: .failed(failure), link: link, onPath: nil)
        }

        if let failure = precheck(binary: binary, fileSystem: files) { return failed(failure) }
        switch files.item(at: bin) {
        case .missing:
            do {
                try files.createDirectory(at: bin)
            } catch {
                return failed(.couldNotCreateDirectory)
            }
        case .directory:
            break
        case .symlink:
            guard files.directoryExists(at: bin) else { return failed(.notADirectory) }
        case .other:
            return failed(.notADirectory)
        }

        let outcome: CLIInstallResult.Outcome
        switch files.item(at: link) {
        case .symlink(let destination) where destination == binary:
            outcome = .alreadyInstalled
        case .symlink:
            // Made beside it, then renamed over it, so `wns` is never missing.
            let replacement = (bin as NSString).appendingPathComponent(".wns-\(UUID().uuidString)")
            do {
                try files.createSymlink(at: replacement, to: binary)
            } catch {
                return failed(.couldNotLink)
            }
            do {
                try files.rename(replacement, to: link)
            } catch {
                try? files.removeSymlink(at: replacement)
                return failed(.couldNotLink)
            }
            outcome = .replaced
        case .missing:
            do {
                try files.createSymlink(at: link, to: binary)
            } catch {
                return failed(.couldNotLink)
            }
            outcome = .installed
        case .directory, .other:
            return failed(.fileInTheWay)
        }
        return CLIInstallResult(outcome: outcome, link: link, onPath: pathVariable.map { isOnPath(bin, $0) })
    }

    private static func isOnPath(_ directory: String, _ pathVariable: String) -> Bool {
        let wanted = (directory as NSString).standardizingPath
        return pathVariable.split(separator: ":").contains { (String($0) as NSString).standardizingPath == wanted }
    }
}

/// The installer's file system on disk.
public struct LocalFileSystem: InstallerFileSystem {
    public init() {}

    public func item(at path: String) -> InstallerItem {
        var info = stat()
        guard lstat(path, &info) == 0 else { return .missing }
        switch info.st_mode & S_IFMT {
        case S_IFDIR:
            return .directory
        case S_IFLNK:
            let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: path)
            return .symlink(to: destination ?? "")
        default:
            return .other
        }
    }

    public func directoryExists(at path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    public func isExecutableFile(at path: String) -> Bool {
        FileManager.default.isExecutableFile(atPath: path)
    }

    public func createDirectory(at path: String) throws {
        try FileManager.default.createDirectory(
            atPath: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
    }

    public func createSymlink(at path: String, to destination: String) throws {
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: destination)
    }

    public func rename(_ path: String, to destination: String) throws {
        guard Darwin.rename(path, destination) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    public func removeSymlink(at path: String) throws {
        // unlink(2) removes the link itself, and fails on a directory.
        guard unlink(path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}
