/// When a warning is posted as a notification, so it reaches the user even
/// with the status item hidden behind the notch (ADR-0012). An episode runs
/// from the indicator entering a warning to its leaving the warnings. It
/// notifies on entering, and again when the kind changes between will sleep
/// and may not sleep along with the warnings themselves; a standing warning
/// whose kind flips only because the app armed or disarmed stays silent.
/// Starting up records nothing, so the episode begins at the launch pass's
/// result. Kept in memory only, so a warning still showing after a relaunch
/// notifies once again.
public struct WarningEpisode: Sendable, Equatable {
    /// What the episode last notified: the kind and the warnings, in any
    /// order. Nil between episodes.
    private var notified: Notified?

    private struct Notified: Sendable, Equatable {
        var kind: MenuBarIndicator.Look
        var warnings: Set<String>
    }

    public init() {}

    /// Takes each new indicator; the notification to post, if any.
    public mutating func update(to indicator: MenuBarIndicator) -> WarningNotification? {
        guard !indicator.starting else { return nil }
        guard let body = indicator.warningLine else {
            notified = nil
            return nil
        }
        let warnings = Set(indicator.warnings)
        if let notified, notified.kind == indicator.look || notified.warnings == warnings { return nil }
        notified = Notified(kind: indicator.look, warnings: warnings)
        return WarningNotification(title: indicator.look.lid, body: body)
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
}
