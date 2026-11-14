/// A process's exec path and arguments, parsed from its `KERN_PROCARGS2`
/// buffer.
public struct ProcessArguments: Sendable, Equatable {
    /// The path the process was started with, as passed to `exec`.
    public var executablePath: String
    /// The arguments after `argv[0]`.
    public var arguments: [String]

    public init(executablePath: String, arguments: [String]) {
        self.executablePath = executablePath
        self.arguments = arguments
    }

    /// Parses the kernel's layout: `argc` as a native 32-bit integer, the exec
    /// path, NUL padding, then `argc` NUL-terminated strings (argv), then the
    /// environment, which is never read. Nil when the buffer is short or cut
    /// off before `argc` strings.
    public init?(procargs2 buffer: [UInt8]) {
        let argcSize = MemoryLayout<Int32>.size
        guard buffer.count > argcSize else { return nil }
        let argc = Int(buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        guard argc >= 0 else { return nil }

        var index = argcSize
        guard let execPath = Self.string(in: buffer, from: &index) else { return nil }
        while index < buffer.count, buffer[index] == 0 { index += 1 }

        var argv: [String] = []
        while argv.count < argc {
            guard let argument = Self.string(in: buffer, from: &index) else { return nil }
            argv.append(argument)
        }
        self.init(executablePath: execPath, arguments: Array(argv.dropFirst()))
    }

    /// The NUL-terminated string at `index`, moving `index` past its NUL. Nil
    /// if no NUL ends it before the buffer does.
    private static func string(in buffer: [UInt8], from index: inout Int) -> String? {
        guard index < buffer.count, let end = buffer[index...].firstIndex(of: 0) else { return nil }
        let string = String(decoding: buffer[index..<end], as: UTF8.self)
        index = end + 1
        return string
    }
}
