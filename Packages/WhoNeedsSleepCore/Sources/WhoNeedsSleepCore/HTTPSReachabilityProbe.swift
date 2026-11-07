import Foundation

public struct ReachabilityResult: Sendable {
    /// True when an HTTPS request completed with a 2xx response. TLS has to
    /// validate, so a captive portal's sign-in page doesn't count.
    public let isReachable: Bool
    public let elapsed: Duration
    /// The HTTP status, or why the request failed.
    public let detail: String
}

/// Checks for working internet, which tells "connected but no internet" apart
/// from a working network.
public protocol ReachabilityProbing: Sendable {
    func check(timeout: TimeInterval) async -> ReachabilityResult
}

/// The HTTPS ReachabilityProbing backend: one uncached GET to `url` that must
/// finish within the timeout.
public struct HTTPSReachabilityProbe: ReachabilityProbing {
    public static let defaultURL = URL(string: "https://www.apple.com/library/test/success.html")!

    public let url: URL

    public init(url: URL = Self.defaultURL) {
        self.url = url
    }

    public func check(timeout: TimeInterval) async -> ReachabilityResult {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        let clock = ContinuousClock()
        let start = clock.now
        do {
            let (_, response) = try await session.data(from: url)
            let elapsed = clock.now - start
            guard let status = (response as? HTTPURLResponse)?.statusCode else {
                return ReachabilityResult(isReachable: false, elapsed: elapsed, detail: "not an HTTP response")
            }
            return ReachabilityResult(isReachable: (200..<300).contains(status), elapsed: elapsed, detail: "HTTP \(status)")
        } catch {
            return ReachabilityResult(isReachable: false, elapsed: clock.now - start, detail: error.localizedDescription)
        }
    }
}
