import Testing

@testable import WhoNeedsSleepCore

/// Resolving the path a process was started by (#84), with the links faked:
/// what it becomes, and which places are never looked at. The live snapshot
/// tests cover the same with real processes and links.
@Suite("Started path")
struct StartedPathTests {
    /// Resolves `path` where only `links` are links, and records every lookup.
    private func resolve(_ path: String, links: [String: String] = [:]) -> (path: String?, lookups: [String]) {
        var lookups: [String] = []
        let resolved = LiveSystemSnapshot.startedPath(path) { path in
            lookups.append(path)
            return links[path].map { .leads(to: $0) } ?? .notALink
        }
        return (resolved, lookups)
    }

    @Test("a path that leads to another volume is unreadable, and nothing there is looked at", arguments: [
        ("/Volumes/Share/bin/codex", [:]),
        ("/Network/Servers/share/codex", [:]),
        // The startup disk ignores case, and shows /Volumes in two places.
        ("/volumes/Share/codex", [:]),
        ("/System/Volumes/Data/Volumes/Share/codex", [:]),
        ("/usr/local/bin/codex", ["/usr/local/bin/codex": "/Volumes/Share/codex"]),
        ("/opt/tools/codex", ["/opt/tools": "../Volumes/Share/tools"]),
        ("/opt/tools/codex", ["/opt/tools": "/opt/current", "/opt/current": "/Network/Share/tools"]),
    ] as [(String, [String: String])])
    func otherVolumeIsUnreadable(path: String, links: [String: String]) {
        let result = resolve(path, links: links)

        #expect(result.path == nil)
        #expect(result.lookups.filter { $0.lowercased().contains("share") || $0.contains("/Servers") } == [])
    }

    @Test("a path on the startup disk that only resembles another volume's is kept", arguments: [
        "/VolumesX/bin/codex", "/Networking/bin/codex", "/Users/dev/Volumes/codex",
        "/System/Volumes/Data/Users/dev/.local/bin/codex",
    ])
    func startupDiskIsKept(path: String) {
        #expect(resolve(path).path == path)
    }

    @Test("a path through what is now a file, not a folder, is kept as written")
    func throughAFile() {
        // The real reading: /etc is a link, and /etc/hosts a file.
        #expect(LiveSystemSnapshot.startedPath("/etc/hosts/codex") == "/private/etc/hosts/codex")
    }
}
