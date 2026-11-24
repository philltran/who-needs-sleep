import Foundation

/// What `wns` asks the running app, one request per connection to its socket.
/// On the wire it's one line of JSON: `{"command":"status"}`,
/// `{"command":"arm","seconds":7200}` (`null` until the user turns it off),
/// `{"command":"disarm"}` or `{"command":"log"}`.
public enum CLIRequest: Sendable, Equatable, Codable {
    case status
    /// Starts a manual override for `seconds`, or until the user turns it off
    /// when nil.
    case arm(seconds: TimeInterval?)
    case disarm
    /// The session history, newest first.
    case log

    private enum CodingKeys: String, CodingKey {
        case command, seconds
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(String.self, forKey: .command) {
        case "status": self = .status
        case "arm":
            // The key must be there: a missing one, or a misspelled one, isn't
            // read as `null`, which would start an override until it's turned off.
            guard container.contains(.seconds) else {
                throw DecodingError.keyNotFound(
                    CodingKeys.seconds,
                    DecodingError.Context(
                        codingPath: container.codingPath, debugDescription: "arm needs a seconds key, or null"))
            }
            self = .arm(seconds: try container.decode(TimeInterval?.self, forKey: .seconds))
        case "disarm": self = .disarm
        case "log": self = .log
        case let command:
            throw DecodingError.dataCorruptedError(
                forKey: .command, in: container, debugDescription: "unknown command \(command)")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .status:
            try container.encode("status", forKey: .command)
        case .arm(let seconds):
            try container.encode("arm", forKey: .command)
            try container.encode(seconds, forKey: .seconds)
        case .disarm:
            try container.encode("disarm", forKey: .command)
        case .log:
            try container.encode("log", forKey: .command)
        }
    }
}

/// The app's answer: its status after the request, the session history for
/// `log`, or why it refused. On the wire it's one line of JSON,
/// `{"status":{…}}`, `{"log":{…}}` or `{"error":"…"}`.
public enum CLIResponse: Sendable, Equatable, Codable {
    case status(AppStatus)
    case log(SessionHistory)
    case refused(String)

    private enum CodingKeys: String, CodingKey {
        case status, log, error
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let message = try container.decodeIfPresent(String.self, forKey: .error) {
            self = .refused(message)
        } else if container.contains(.log) {
            self = .log(try container.decode(SessionHistory.self, forKey: .log))
        } else {
            self = .status(try container.decode(AppStatus.self, forKey: .status))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .status(let status): try container.encode(status, forKey: .status)
        case .log(let history): try container.encode(history, forKey: .log)
        case .refused(let message): try container.encode(message, forKey: .error)
        }
    }
}

/// Where `wns` sends its requests: the running app's socket, or a fake in
/// tests.
public protocol CLIEndpoint: Sendable {
    func send(_ request: CLIRequest) throws(CLIEndpointError) -> CLIResponse
}

/// Why a request got no answer.
public enum CLIEndpointError: Error, Sendable, Equatable {
    /// Nothing is listening: no socket, or one an earlier run left behind.
    case notRunning(socketPath: String)
    /// The app took the connection but didn't answer in time.
    case noAnswer
    /// The app's answer couldn't be read, or the connection broke.
    case brokenAnswer
}
