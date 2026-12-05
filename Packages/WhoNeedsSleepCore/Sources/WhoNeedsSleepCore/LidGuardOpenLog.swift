/// Which of the lid guard's opens the app logs (#70). The reconnecting guard
/// retries a failed open at every reading, so the log records only changes:
/// the first failed open and one with a new cause, as errors, and an open
/// that succeeds, as a notice. A success can't repeat without a lost
/// connection in between, so each one is logged.
public struct LidGuardOpenLog: Sendable, Equatable {
    /// What to log for an open.
    public enum Entry: Sendable, Equatable {
        /// An open failed, for the first time or with a new cause. An error.
        case failed(LidGuardError)
        /// An open succeeded after `afterFailures` failed ones (0 when none).
        /// A notice.
        case opened(afterFailures: Int)

        public var message: String {
            switch self {
            case .failed(let error):
                "can't open the lid guard: \(error)"
            case .opened(let failures) where failures > 0:
                "opened a lid-guard connection to macOS power management after \(failures) failed "
                    + (failures == 1 ? "open" : "opens")
            case .opened:
                "opened a lid-guard connection to macOS power management"
            }
        }
    }

    /// The failed opens since the last success.
    private var failures = 0
    /// The cause last logged in this run of failures.
    private var cause: LidGuardError?

    public init() {}

    /// An open failed with `error`. Nil when it repeats the cause last logged.
    public mutating func failed(_ error: LidGuardError) -> Entry? {
        failures += 1
        guard error != cause else { return nil }
        cause = error
        return .failed(error)
    }

    /// An open succeeded.
    public mutating func opened() -> Entry {
        defer {
            failures = 0
            cause = nil
        }
        return .opened(afterFailures: failures)
    }
}
