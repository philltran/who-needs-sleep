import Testing
import WhoNeedsSleepCore

/// Parsing the `KERN_PROCARGS2` buffer: argc, the exec path, NUL padding, argv,
/// then the environment.
@Suite("KERN_PROCARGS2 parsing")
struct ProcessArgumentsTests {
    /// Builds a buffer in the kernel's layout.
    func buffer(argc: Int32, execPath: String, padding: Int = 3, argv: [String], environment: [String] = []) -> [UInt8] {
        var bytes = withUnsafeBytes(of: argc.littleEndian) { Array($0) }
        bytes += Array(execPath.utf8) + [UInt8](repeating: 0, count: 1 + padding)
        for string in argv + environment {
            bytes += Array(string.utf8) + [0]
        }
        return bytes
    }

    @Test("reads the exec path and the arguments after argv[0], leaving out the environment")
    func normalArguments() {
        let bytes = buffer(
            argc: 4, execPath: "/bin/zsh", argv: ["/bin/zsh", "-c", "sleep 240", ""],
            environment: ["CODEX_COMPANION_SESSION=abc", "HOME=/Users/dev"])

        #expect(
            ProcessArguments(procargs2: bytes)
                == ProcessArguments(executablePath: "/bin/zsh", arguments: ["-c", "sleep 240", ""]))
    }

    @Test("no padding after the exec path still parses")
    func noPadding() {
        let bytes = buffer(argc: 2, execPath: "/usr/bin/caffeinate", padding: 0, argv: ["caffeinate", "-i"])

        #expect(ProcessArguments(procargs2: bytes)?.arguments == ["-i"])
    }

    @Test("argc of zero gives the exec path and no arguments")
    func zeroArgc() {
        let bytes = buffer(argc: 0, execPath: "/sbin/launchd", argv: [])

        #expect(ProcessArguments(procargs2: bytes) == ProcessArguments(executablePath: "/sbin/launchd", arguments: []))
    }

    @Test("an empty or too-short buffer reads as nothing")
    func emptyOrShort() {
        #expect(ProcessArguments(procargs2: []) == nil)
        #expect(ProcessArguments(procargs2: [1, 0, 0]) == nil)
        #expect(ProcessArguments(procargs2: [0, 0, 0, 0]) == nil)
    }

    @Test("a negative argc reads as nothing")
    func negativeArgc() {
        #expect(ProcessArguments(procargs2: buffer(argc: -1, execPath: "/bin/sh", argv: [])) == nil)
    }

    @Test("an unterminated exec path reads as nothing")
    func unterminatedExecPath() {
        let bytes = withUnsafeBytes(of: Int32(1).littleEndian) { Array($0) } + Array("/bin/sh".utf8)

        #expect(ProcessArguments(procargs2: bytes) == nil)
    }

    @Test("argv cut short of argc reads as nothing")
    func truncatedArgv() {
        let complete = buffer(argc: 3, execPath: "/bin/zsh", argv: ["zsh", "-c"])
        #expect(ProcessArguments(procargs2: complete) == nil)

        let cutMidString = Array(buffer(argc: 2, execPath: "/bin/zsh", argv: ["zsh", "-c"]).dropLast())
        #expect(ProcessArguments(procargs2: cutMidString) == nil)
    }
}
