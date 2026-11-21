/// When a warning is posted as a notification, so it reaches the user even
/// with the status item hidden behind the notch (ADR-0012). An episode runs
/// from the indicator entering a warning to its leaving the warnings. It
/// notifies on entering. After that it notifies only when the kind differs
/// from the previous look's and the warnings differ from those at its last
/// notification, so a standing warning whose kind flips only because the app
/// armed or disarmed stays silent. Starting up records nothing, so the
/// episode begins at the launch pass's result. Kept in memory only, so a
/// warning still showing after a relaunch notifies once again.
public struct WarningEpisode: Sendable, Equatable {
    /// The episode's latest warning: its look is the previous look, and its
    /// words are what a due notification says. Nil between episodes.
    private var showing: MenuBarIndicator?
    /// The warnings at the episode's last notification.
    private var notified: [MenuBarIndicator.Warning] = []
    /// A notification has been decided but not yet taken to be posted.
    /// Dropped when the episode ends.
    private var due = false

    public init() {}

    /// Takes each new indicator; the notification it makes due, if any.
    public mutating func update(to indicator: MenuBarIndicator) -> WarningNotification? {
        guard !indicator.starting else { return nil }
        guard let notification = WarningNotification(indicator) else {
            showing = nil
            due = false
            return nil
        }
        let previous = showing?.look
        showing = indicator
        if previous != nil, previous == indicator.look || sameWarnings(indicator.warnings) { return nil }
        notified = indicator.warnings
        due = true
        return notification
    }

    /// Once permission to post is known: the notification due, in the
    /// current warning's words, once. Nil when none is due, as when its
    /// episode ended while permission was asked.
    public mutating func takeDue() -> WarningNotification? {
        guard due, let showing else { return nil }
        due = false
        // What's posted is what was notified.
        notified = showing.warnings
        return WarningNotification(showing)
    }

    /// The same warnings as at the last notification, in any order. An
    /// indicator lists each warning once.
    private func sameWarnings(_ warnings: [MenuBarIndicator.Warning]) -> Bool {
        warnings.count == notified.count && warnings.allSatisfy(notified.contains)
    }
}

/// A warning notification, in the indicator's sentence: the kind, as what
/// closing the lid will do, is the title, and the first warning the body.
public struct WarningNotification: Sendable, Equatable {
    public var title: String
    public var body: String

    public init(title: String, body: String) {
        self.title = title
        self.body = body
    }

    /// Nil with no warning.
    init?(_ indicator: MenuBarIndicator) {
        guard let body = indicator.warningLine else { return nil }
        self.init(title: indicator.look.lid, body: body)
    }
}
