/// Finds the process a `caffeinate` command line waits on.
enum CaffeinateArguments {
    /// The process whose exit ends the request (`-w`), or nil when the
    /// arguments name none. Nil too when they give a command to run, since
    /// `caffeinate` then ignores `-w`, and when they can't be read or aren't
    /// ones `caffeinate` accepts. Options can come in any order, be joined
    /// (`-iw 123`) and carry their value (`-w123`), but only a plain decimal
    /// pid counts, though `caffeinate` itself takes looser forms such as hex.
    static func waitedPID(in arguments: [String]) -> Int32? {
        var waited: Int32?
        var rest = arguments[...]
        while let argument = rest.popFirst() {
            if argument == "--" { return rest.isEmpty ? waited : nil }
            guard argument.hasPrefix("-"), argument != "-" else { return nil }
            var options = argument.dropFirst()
            while let option = options.popFirst() {
                switch option {
                case "d", "i", "m", "s", "u":
                    break
                case "t", "w":
                    guard let value = options.isEmpty ? rest.popFirst() : String(options) else { return nil }
                    options = ""
                    if option == "w" {
                        guard let pid = Int32(value) else { return nil }
                        waited = pid
                    }
                default:
                    return nil
                }
            }
        }
        return waited
    }
}
