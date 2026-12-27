import Foundation
import Observation
import os
import WhoNeedsSleepCore

/// Polls the system and drives the core's arming path, agent-armed or manual
/// override. All decisions live in `WhoNeedsSleepCore`; this only schedules
/// them, passes on the user's choices and publishes the result.
@MainActor
@Observable
final class AppModel {
    /// "Arms within a few seconds" of an agent getting busy.
    private static let pollInterval: Duration = .seconds(2)
    private nonisolated static let logger = Logger(subsystem: "dev.who-needs-sleep.app", category: "arming")

    private(set) var state: Decision = .disarmed(.noBusyAgent)
    private(set) var armedSince: Date?
    /// The manual override, while it still arms, even behind a busy agent.
    private(set) var override: ManualOverride?
    private(set) var disarmFailed = false
    private(set) var guardFailure: GuardFailure?
    private(set) var watchedAgentsUnreadable = false
    private(set) var displayStayedOn = false
    /// A label only: desk mode changes no arming decision.
    private(set) var deskMode = false
    /// A launch pass is still to come, so the lid's behaviour isn't confirmed
    /// yet.
    private(set) var starting = true
    /// After the lid guard's first open, arming waits for the watchdog's
    /// round (#70); shown as starting up, like the launch pass (#72).
    private(set) var awaitingWatchdog = false
    /// A "Turn On Watchdog" or "Turn On Watchdog Again" click is running.
    private(set) var turningWatchdogOn = false
    /// A "Turn Off Watchdog" click is running.
    private(set) var turningWatchdogOff = false
    /// The last reading found the watchdog registered, enabled or awaiting
    /// approval, so the menu offers Turn Off Watchdog.
    private(set) var watchdogRegistered = false
    /// The registration at the last reading, for the first-run window's
    /// Done (enabled only once the watchdog is registered and enabled).
    private(set) var watchdogRegistration: WatchdogRegistration = .notRegistered
    /// The watchdog's health as the last round read it, for the Settings
    /// window's Permissions section.
    private(set) var watchdogHealth = WatchdogHealth.unhealthy(.notResponding)
    /// What Keep Awake Manually offers besides "Until I Turn It Off", read
    /// again at every poll and whenever Settings saves (#19).
    private(set) var overrideMenu = OverrideDurations.Menu.hours(OverrideDurations.defaults)
    /// The other processes keeping the Mac awake, at the last snapshot.
    private(set) var alsoKeepingAwake: [KeepAwakeHolder] = []
    /// The busy watched processes the user's disarm holds off (#80).
    private(set) var heldOffAgents: [BusyAgent] = []
    /// How many sessions the session log has taken since launch; the
    /// History window reads the log again when it changes.
    private(set) var sessionsRecorded = 0

    /// The "Last lid-closed session" menu line, once a lid-open summary has
    /// been shown.
    var lastSessionLine: String? {
        summaries.menuLine
    }

    /// The launch pass is still to come, or arming waits for the watchdog
    /// after the lid guard's first open: the menu and `wns status` both say
    /// it's starting up (#72).
    var showsStartingUp: Bool {
        starting || awaitingWatchdog
    }

    var indicator: MenuBarIndicator {
        MenuBarIndicator(
            state: state, disarmFailed: disarmFailed, guardFailure: guardFailure, displayStayedOn: displayStayedOn,
            watchedAgentsUnreadable: watchedAgentsUnreadable, starting: showsStartingUp)
    }

    @ObservationIgnored private var arming: AgentArming?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var reapplyTimer: Task<Void, Never>?
    @ObservationIgnored private let events = ReapplyEventSources()
    @ObservationIgnored private let displayOff = DisplayOffController(display: PmsetDisplayPower())
    /// Tells a real lid close from the clamshell message a DarkWake re-sends
    /// (#81). Seeded with the lid state read at launch.
    @ObservationIgnored private var lidEvents = LidEventFilter(launchReading: nil)
    @ObservationIgnored private var displayCheckTimer: Task<Void, Never>?
    /// Runs Policy again when the thermal state changes.
    @ObservationIgnored private var thermalObserver: (any NSObjectProtocol)?
    @ObservationIgnored private let watchdogLink = WatchdogLink()
    @ObservationIgnored private var heartbeatTimer: Task<Void, Never>?
    @ObservationIgnored private var watchdog = WatchdogMonitor(journalFound: true, awaitingLidGuard: true)
    /// The arming path's lid guard, whose first open lets heartbeats start.
    @ObservationIgnored private var lidGuard: ReconnectingLidGuard?
    @ObservationIgnored private let launchAgent = WatchdogLaunchAgent()
    /// Off the main actor and off the shared pool, since macOS can stall
    /// these reads (#86).
    @ObservationIgnored private let registrationReader = WatchdogRegistrationReader {
        let launchAgent = WatchdogLaunchAgent()
        return WatchdogReading(registration: launchAgent.registration(), bundled: launchAgent.bundledIdentity())
    }
    /// How many callers are waiting for a round's health now. While any is, a
    /// reading that finishes is theirs to judge.
    @ObservationIgnored private var roundsWaiting = 0
    @ObservationIgnored private let watchdogRegistrar = WatchdogRegistrar(
        service: WatchdogLaunchAgent(), defaults: UserDefaults.standard)
    /// The launch pass has run.
    @ObservationIgnored private var launched = false
    /// Opts out of App Nap while armed, so heartbeats and re-applies run on
    /// time and a napping app isn't killed as hung.
    @ObservationIgnored private var armedActivity: (any NSObjectProtocol)?
    /// Where `wns` asks for the status and arms or disarms.
    @ObservationIgnored private var cliSocket: CLISocketServer?
    /// `stop()` has run, so no `wns` request may arm again.
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private let notifications: UserNotificationSummaries
    @ObservationIgnored private let summaries: LidOpenSummaries
    @ObservationIgnored private var warningEpisode = WarningEpisode()
    /// Read by the History window and `wns log` even when the app can't arm.
    @ObservationIgnored private let sessionLog = FileSessionLog.standard()
    /// What the app did, on disk for a bug report days later (ADR-0015). It
    /// never waits for the disk, and nothing here reads it.
    @ObservationIgnored private let eventLog = EventLog.app()
    /// Which published changes the event log records.
    @ObservationIgnored private var eventChanges = EventLogChanges(lidClosedAtLaunch: nil, latchAtLaunch: nil)
    /// How long quitting waits, once disarmed, for the last entries.
    private static let quitFlushLimit: TimeInterval = 1
    /// Only one copy of the app runs (ADR-0014). Held until the process
    /// exits: the model lives as long as the app delegate, and the lock
    /// isn't released when its object goes.
    @ObservationIgnored private let instanceLock = FileSingleInstanceLock.standard()

    init() {
        let notifications = UserNotificationSummaries()
        self.notifications = notifications
        summaries = LidOpenSummaries(notifications: notifications)
    }

    func start() {
        guard arming == nil else { return }
        // First, before anything touches the socket, the flag, the journal
        // or the watchdog: a second copy must touch none of them.
        exitIfAnotherCopyRuns()
        let version = BundleVersion.main
        eventLog.record(.launched(version: version.version, build: version.build, pid: getpid()))
        eventLog.startTrimming()
        startCLISocket()
        notifications.becomeDelegate()

        // Reopens its connection whenever it's lost or never opened, so a
        // dead one never blocks a clear for good and needs no relaunch (#70).
        // While none is open, Policy disarms on the guard's lost connection,
        // and every reading retries the open through the disarm. Each open
        // runs under the guard's lock, but the closure must be Sendable.
        let openLog = OSAllocatedUnfairLock(initialState: LidGuardOpenLog())
        let lidGuard = ReconnectingLidGuard {
            do throws(LidGuardError) {
                let opened = try ClamshellFlagLidGuard()
                let entry = openLog.withLock { $0.opened() }
                Self.logger.notice("\(entry.message, privacy: .public)")
                return opened
            } catch {
                if let entry = openLog.withLock({ $0.failed(error) }) {
                    Self.logger.error("\(entry.message, privacy: .public)")
                }
                return nil
            }
        }


        let journal = FileArmingJournal.standard()
        self.lidGuard = lidGuard
        watchdog = WatchdogMonitor(journalFound: journal.recordsArming(), awaitingLidGuard: !lidGuard.hasOpened)
        let controller = ArmingController(
            lidGuard: lidGuard, keepAwake: IOPMKeepAwakeRequest(name: "who-needs-sleep: armed"), journal: journal)
        // Not healthy until the watchdog has been heard from (fail closed).
        // Until the launch pass, the user's choices and health changes are
        // only recorded, so the menu stays on starting up.
        // Reads the watched agents itself, failing closed in core.
        let arming = AgentArming(
            watching: UserDefaults.standard, controller: controller, watchdog: watchdogHealth, bootTime: SysctlBootTime(),
            sensors: LiveSafetySensors(display: PmsetDisplayPower(), defaults: UserDefaults.standard),
            latchJournal: FileSafetyLatchJournal.standard(), sessionLog: sessionLog,
            openSessionJournal: FileOpenSessionJournal.standard(), awaitingLaunch: true,
            awaitingLidGuard: !lidGuard.hasOpened)
        self.arming = arming
        // Publishes the watched-agent flag and reads the override durations.
        readSettings()
        // After AgentArming, which records a session the app stopped during.
        summaries.seed(from: sessionLog)
        if let latch = arming.latch {
            let held =
                switch latch {
                case .rule(let rule): rule.description
                case .unreadable: "can't read the safety latch"
                }
            Self.logger.notice("safety latch holds from an earlier run: \(held, privacy: .public)")
        }

        // Read once, before the lid source registers. Unreadable, the first
        // closed event counts as a lid close.
        let lidClosed = ClamshellFlagLidGuard.readLidClosed()
        lidEvents = LidEventFilter(launchReading: lidClosed)
        eventChanges = EventLogChanges(lidClosedAtLaunch: lidClosed, latchAtLaunch: arming.latch)
        // The lid can have moved while the app was down.
        eventLog.record(.lidAtLaunch(closed: lidClosed))
        let unwatched = events.start(
            onEvent: { [weak self] event in self?.handle(event) },
            onWillSleep: { [weak self] in self?.systemWillSleep() })
        for source in unwatched {
            Self.logger.error("couldn't watch for \(source, privacy: .public)")
            arming.eventSourceFailed(source, at: Date())
        }
        // A power-source change already runs Policy again, through the
        // re-apply event.
        thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.thermalStateChanged() }
        }
        publish()

        loop = Task { [weak self] in
            while !Task.isCancelled {
                let snapshot = await Self.readSnapshot()
                guard let self, !Task.isCancelled else { return }
                // Settings take effect without relaunching (#19).
                self.readSettings()
                if self.launched {
                    arming.update(with: snapshot, at: Date())
                } else {
                    // Waits for the watchdog's reply first, so an app it
                    // relaunched doesn't disarm before hearing back.
                    // It also waits for the first reading, however long
                    // that takes, and sends no heartbeat until then.
                    guard let health = await self.watchdogRound(), !Task.isCancelled else { return }
                    self.watchdogHealth = health
                    Self.logger.notice("watchdog at launch: \(String(describing: health), privacy: .public)")
                    // Launch-time cleanup: resume armed, or clear whatever an
                    // earlier run left behind.
                    arming.launch(with: snapshot, watchdog: health, at: Date())
                    self.watchdog.launched()
                    self.launched = true
                    self.starting = false
                    self.startHeartbeat()
                }
                self.publish()
                try? await Task.sleep(for: Self.pollInterval)
            }
        }
    }

    /// Disarms and stops polling and re-applying. Safe to call more than once.
    func stop() {
        let firstStop = !stopped
        stopped = true
        cliSocket?.stop()
        loop?.cancel()
        loop = nil
        heartbeatTimer?.cancel()
        heartbeatTimer = nil
        reapplyTimer?.cancel()
        reapplyTimer = nil
        displayCheckTimer?.cancel()
        displayCheckTimer = nil
        events.stop()
        if let thermalObserver {
            NotificationCenter.default.removeObserver(thermalObserver)
            self.thermalObserver = nil
        }
        guard let arming else { return }
        arming.controller.disarmForQuit()
        publish()
        // Best effort: the watchdog tells a quit from a crash by the cleared
        // journal, not by this.
        reportToWatchdog()
        // Last, so a stuck disk can't hold up the disarm or the report.
        guard firstStop else { return }
        eventLog.record(.quit)
        eventLog.flush(within: Self.quitFlushLimit)
    }

    /// The user's "Turn On Watchdog". The registrar acts only while the
    /// state it was clicked in still offers it.
    func turnOnWatchdog() {
        let clickedIn = state
        Task { await watchdogRegistrar.turnOn(offeredBy: clickedIn, link: self) }
    }

    /// The user's "Turn On Watchdog Again", likewise.
    func turnOnWatchdogAgain() {
        let clickedIn = state
        Task { await watchdogRegistrar.turnOnAgain(offeredBy: clickedIn, link: self) }
    }

    /// The menu's "Turn Off Watchdog" is disabled while the app needs its
    /// watchdog, from the published state. `needsWatchdog`, which the flow
    /// checks, reads the same conditions live; keep the two in step.
    var turnOffWatchdogDisabled: Bool {
        state.isArmed || disarmFailed || showsStartingUp
    }

    /// The user's "Turn Off Watchdog". The registrar refuses while the app
    /// is armed, in the state it was clicked in or by the time it runs.
    func turnOffWatchdog() {
        let clickedIn = state
        Task { await watchdogRegistrar.turnOff(offeredBy: clickedIn, link: self) }
    }

    /// The user's "Keep Awake Manually" for `duration`, or until they turn it
    /// off when nil.
    func keepAwakeManually(for duration: TimeInterval?) {
        guard let arming else { return }
        let length = duration.map { "for \(Int($0)) s" } ?? "until turned off"
        Self.logger.notice("manual override chosen \(length, privacy: .public)")
        arming.startOverride(for: duration, at: Date())
        publish()
    }

    /// The user's "Disarm".
    func disarm() {
        guard let arming else { return }
        arming.disarmManually(at: Date())
        publish()
    }

    /// The user's "Allow Agents Again": releases every process the disarm
    /// holds off.
    func allowAgentsAgain() {
        guard let arming else { return }
        arming.allowAgentsAgain(at: Date())
        publish()
    }

    func openLoginItemsSettings() {
        launchAgent.openLoginItemsSettings()
    }

    /// The Settings window saved: the watched agents and override durations
    /// are read again now, and Policy runs again at once, so a safety
    /// setting saved while armed applies without waiting for the next poll.
    func settingsChanged() {
        readSettings()
        guard let arming else { return }
        arming.recheckPolicy(at: Date())
        publish()
    }

    /// Reads the settings the arming path doesn't read for itself: the
    /// watched agents, handed to the detector, and the override durations,
    /// for the menu. The safety settings are read fresh by every decision.
    private func readSettings() {
        if let arming {
            arming.watch(from: UserDefaults.standard)
            if arming.watchedAgentsUnreadable != watchedAgentsUnreadable {
                if arming.watchedAgentsUnreadable {
                    Self.logger.error("the watched-agent setting can't be read; watching nothing")
                } else {
                    Self.logger.notice("the watched-agent setting can be read again")
                }
                watchedAgentsUnreadable = arming.watchedAgentsUnreadable
            }
        }
        let menu = OverrideDurations.menu(in: UserDefaults.standard)
        if menu != overrideMenu {
            if menu == .unreadable { Self.logger.error("the override durations can't be read; offering no timed override") }
            overrideMenu = menu
        }
    }

    /// Ends a second copy of the app at once (ADR-0014). It exits directly,
    /// never through the quit path: that disarms for quit, which would clear
    /// the flag and the journal the running copy shares.
    private func exitIfAnotherCopyRuns() {
        let gate = LaunchGate(lock: instanceLock)
        if let message = gate.logMessage {
            Self.logger.error("\(message, privacy: .public)")
        }
        guard gate == .refuse else { return }
        // The throwing write, as the other raises on a closed stderr.
        try? FileHandle.standardError.write(contentsOf: Data((LaunchGate.alreadyRunning + "\n").utf8))
        exit(LaunchGate.refusedExitStatus)
    }

    /// Serves `wns` even when the app can't arm, so `wns status` can say why.
    private func startCLISocket() {
        let server = CLISocketServer { [weak self] request in
            guard let self, !self.stopped else { return .refused("who-needs-sleep is quitting") }
            // Read-only requests aren't worth a notice.
            if request != .status, request != .log {
                Self.logger.notice("wns: \(String(describing: request), privacy: .public)")
            }
            return CLIRequestHandler.respond(to: request, app: self)
        }
        do {
            try server.start()
            cliSocket = server
        } catch {
            Self.logger.error("can't serve wns: \(String(describing: error), privacy: .public)")
        }
    }

    /// A heartbeat every 10 s, armed or not, each round re-reading the
    /// watchdog's health.
    private func startHeartbeat() {
        heartbeatTimer?.cancel()
        heartbeatTimer = Task { [weak self] in
            while !Task.isCancelled {
                guard let wait = self?.untilNextRound else { return }
                try? await Task.sleep(for: .seconds(wait))
                guard let self, !Task.isCancelled else { return }
                await self.checkWatchdog()
            }
        }
    }

    private var untilNextRound: Uptime {
        let now = UptimeClock.now()
        return max(0, watchdog.nextRoundDue(at: now) - now)
    }

    private func checkWatchdog() async {
        applyWatchdogHealth(await watchdogRound())
    }

    /// Nothing is applied once the app is quitting: it has disarmed, and
    /// health changing after that could arm it again.
    private func applyWatchdogHealth(_ health: WatchdogHealth?) {
        guard let health, let arming, !Task.isCancelled, !stopped, health != watchdogHealth else { return }
        Self.logger.notice("watchdog: \(String(describing: health), privacy: .public)")
        watchdogHealth = health
        arming.watchdogHealthChanged(health, at: Date())
        publish()
    }

    /// One round: starts reading the registration and the bundled watchdog's
    /// identity, unless a read is still in flight, and sends the heartbeat
    /// beside it, never waiting for it (#86). Nil when cancelled or quitting.
    private func watchdogRound() async -> WatchdogHealth? {
        noteLidGuardOpened()
        watchdog.beginRound()
        startReading()
        return await roundHealth()
    }

    /// Sends the heartbeat the monitor says is due, and waits (briefly,
    /// bounded by the monitor, except for the first reading since launch) for
    /// health.
    private func roundHealth() async -> WatchdogHealth? {
        roundsWaiting += 1
        defer { roundsWaiting -= 1 }
        while !Task.isCancelled, !stopped {
            if let armed = watchdog.heartbeatDue(armed: isArmed, disarmFailed: armDisarmFailed, at: UptimeClock.now()) {
                sendHeartbeat(armed: armed)
            }
            recordWatchdogEvents()
            if let health = watchdog.health(at: UptimeClock.now()) { return health }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    /// Starts a reading unless one is in flight. Nothing waits for it to
    /// return: a stalled one leaves only its own queue stuck.
    private func startReading() {
        guard watchdog.startReading(at: UptimeClock.now()) else { return }
        registrationReader.start { [weak self] reading, finishedAt in
            self?.readingFinished(reading, at: finishedAt)
        }
    }

    /// A reading is used as soon as it arrives, however late. One that a
    /// turn-on or turn-off flow overtook isn't, so another starts at once.
    /// Between rounds it's judged on the last reply, or by a round of its own
    /// when that's too old because the timer is late.
    private func readingFinished(_ reading: WatchdogReading, at finishedAt: Uptime) {
        guard !stopped else { return }
        let counts = watchdog.readingFinished(
            reading, recorded: watchdogRegistrar.recordedIdentity, finishedAt: finishedAt, at: UptimeClock.now())
        if counts {
            let registration = reading.registration
            if registration.offersTurnOff != watchdogRegistered { watchdogRegistered = registration.offersTurnOff }
            if registration != watchdogRegistration { watchdogRegistration = registration }
        } else {
            startReading()
        }
        recordWatchdogEvents()
        // A round that's waiting picks it up; the launch pass has its own.
        guard launched, roundsWaiting == 0 else { return }
        Task {
            if watchdog.needsRound(at: UptimeClock.now()) {
                await checkWatchdog()
            } else {
                applyWatchdogHealth(await roundHealth())
            }
        }
    }

    /// Slow readings and late heartbeats, in both logs.
    private func recordWatchdogEvents() {
        for event in watchdog.takeEvents(at: UptimeClock.now()) {
            Self.logger.notice("\(event.text, privacy: .public)")
            eventLog.record(event)
        }
    }

    /// Tells the watchdog the arming state now, outside a round.
    private func reportToWatchdog() {
        noteLidGuardOpened()
        if let armed = watchdog.report(armed: isArmed, disarmFailed: armDisarmFailed) {
            sendHeartbeat(armed: armed)
        }
    }

    /// Heartbeats start once the lid guard has opened (#70): until then a
    /// relaunched app stays silent, so the watchdog's grace disarm clears
    /// a flag this app can't reach. The watchdog wasn't asked meanwhile, so
    /// at the first open a round runs at once, and arming applies nothing
    /// until it has the watchdog's health.
    private func noteLidGuardOpened() {
        // The hold ends even while quitting, so the quit report goes out.
        guard let lidGuard, watchdog.checkLidGuard(lidGuard), !stopped, let arming else { return }
        Self.logger.notice("the lid guard opened; asking the watchdog before deciding")
        arming.awaitWatchdog()
        Task { [weak self] in await self?.roundAfterLidGuardOpened() }
    }

    private func roundAfterLidGuardOpened() async {
        guard let health = await watchdogRound(), let arming, !stopped else { return }
        Self.logger.notice("watchdog after the lid guard opened: \(String(describing: health), privacy: .public)")
        watchdogHealth = health
        arming.watchdogHeard(health, at: Date())
        publish()
    }

    private func sendHeartbeat(armed: Bool) {
        let sentAt = UptimeClock.now()
        watchdogLink.heartbeat(armed: armed) { [weak self] canDisarm in
            self?.watchdog.replied(canDisarm: canDisarm, heartbeatSentAt: sentAt, at: UptimeClock.now())
        }
    }

    private var armDisarmFailed: Bool {
        arming?.controller.disarmFailed ?? false
    }

    private func handle(_ event: ReapplyEventSources.Event) {
        guard let arming else { return }
        logLidEvent(event)
        if event == .wake { eventLog.record(.woke) }
        if case .armed = arming.controller.state {
            Self.logger.debug("re-applying after \(event.rawValue, privacy: .public)")
        }
        arming.reapplyEvent(at: Date())
        turnDisplayOffIfNeeded(after: event)
        publish()
    }

    /// The `AppleClamshellCausesSleep` diagnostic, read only at a real lid
    /// close, where it's fresh (ADR-0007). A DarkWake re-sends the clamshell
    /// message with the lid still closed; that repeat logs at debug level
    /// only, so the persisted log carries no stale reading (#81).
    private func logLidEvent(_ event: ReapplyEventSources.Event) {
        let closed: Bool
        switch event {
        case .lidClosed: closed = true
        case .lidOpened: closed = false
        default: return
        }
        if let change = eventChanges.lid(closed: closed) { eventLog.record(change) }
        switch lidEvents.lidEvent(closed: closed) {
        case .freshClose:
            let causesSleep = ClamshellFlagLidGuard.readObservedState()
            Self.logger.notice("lid closed; AppleClamshellCausesSleep reads \(String(describing: causesSleep), privacy: .public)")
        case .repeatClose:
            Self.logger.debug("lid still closed; no fresh reading")
        case .opened:
            break
        }
    }

    /// Turns the display off on lid close, and again when the screens wake
    /// with the lid still closed (ADR-0008), after the re-apply so it sees
    /// whether the app is still armed.
    private func turnDisplayOffIfNeeded(after event: ReapplyEventSources.Event) {
        switch event {
        case .lidClosed:
            displayOff.lidClosed(armed: isArmed, at: Date())
        case .lidOpened:
            displayOff.lidOpened()
        case .screensWoke:
            displayOff.screensWoke(armed: isArmed, lidClosed: ClamshellFlagLidGuard.readLidClosed(), at: Date())
        default:
            break
        }
    }

    private var isArmed: Bool {
        if case .armed = arming?.controller.state { true } else { false }
    }

    /// Runs Policy again at once, so the thermal rule doesn't wait for the
    /// next poll: while armed it can disarm, and while disarmed it can set
    /// the safety latch but never arms.
    private func thermalStateChanged() {
        guard let arming else { return }
        arming.recheckPolicy(at: Date())
        publish()
    }

    private func systemWillSleep() {
        guard let arming else { return }
        eventLog.record(.goingToSleep)
        let lidClosed = ClamshellFlagLidGuard.readLidClosed()
        if lidClosed == nil {
            Self.logger.error("can't read the lid state at will-sleep")
        }
        let previous = arming.controller.guardFailure
        let now = Date()
        arming.controller.systemWillSleep(lidClosed: lidClosed, at: now)
        // When the Mac slept, for the lid-open summary.
        arming.systemWillSleep(at: now)
        if let failure = arming.controller.guardFailure, failure != previous {
            Self.logger.error("guard failure: the Mac is sleeping while armed, lid \(String(describing: failure.lidState), privacy: .public) (\(failure.reason.description, privacy: .public))")
        }
        publish()
    }

    func dismissGuardFailure() {
        guard let arming else { return }
        arming.controller.dismissGuardFailure()
        publish()
    }

    func dismissDisplayStayedOn() {
        displayOff.dismissDisplayStayedOn()
        publish()
    }

    /// Reads the process list and keep-awake requests off the main actor.
    @concurrent
    private nonisolated static func readSnapshot() async -> SystemSnapshot? {
        do {
            return try LiveSystemSnapshot.read()
        } catch {
            logger.error("can't read the system snapshot: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    private func publish() {
        guard let arming else { return }
        noteLidGuardOpened()
        let controller = arming.controller
        if controller.state != state {
            Self.logger.notice("\(controller.state.description, privacy: .public)")
            state = controller.state
            // Tell the watchdog at once, rather than at the next heartbeat.
            if launched { reportToWatchdog() }
        }
        updateArmedActivity()
        armedSince = controller.armedSince
        override = arming.activeOverride(at: Date())
        disarmFailed = controller.disarmFailed
        guardFailure = controller.guardFailure
        deskMode = arming.deskMode
        if arming.awaitingWatchdog != awaitingWatchdog { awaitingWatchdog = arming.awaitingWatchdog }
        if arming.alsoKeepingAwake != alsoKeepingAwake { alsoKeepingAwake = arming.alsoKeepingAwake }
        if arming.heldOffAgents != heldOffAgents { heldOffAgents = arming.heldOffAgents }
        for event in arming.takeHeldOffLog() {
            Self.logger.notice("\(event.description, privacy: .public)")
        }
        if arming.sessionsRecorded != sessionsRecorded { sessionsRecorded = arming.sessionsRecorded }
        if let summary = arming.takeLidOpenSummary() {
            Self.logger.notice("lid-open summary: \(summary.menuLine, privacy: .public)")
            Task { await summaries.show(summary) }
        }
        if case .disarmed = controller.state {
            displayOff.disarmed()
        }
        if displayOff.displayStayedOn != displayStayedOn {
            if displayOff.displayStayedOn {
                Self.logger.error("the display is still on after turning it off twice with the lid closed; staying armed")
            }
            displayStayedOn = displayOff.displayStayedOn
        }
        scheduleReapply()
        scheduleDisplayCheck()
        let indicator = indicator
        for event in eventChanges.observe(
            state: state, indicator: indicator, latch: arming.latch, watchdog: watchdogHealth)
        {
            eventLog.record(event)
        }
        notifyIfWarningEpisodeChanged(to: indicator)
    }

    /// Posts a notification when the warning episode says to, with the
    /// lid-open summaries' permission. The prompt can wait on the user, so
    /// the episode decides afterwards what's still due, in the current
    /// warning's words. When permission is denied, the menu still shows the
    /// warning.
    private func notifyIfWarningEpisodeChanged(to indicator: MenuBarIndicator) {
        guard let decided = warningEpisode.update(to: indicator) else { return }
        Self.logger.notice("warning notification: \(decided.body, privacy: .public)")
        Task { [weak self, notifications] in
            guard await notifications.requestPermission(), let due = self?.warningEpisode.takeDue() else { return }
            await notifications.post(title: due.title, body: due.body)
        }
    }

    private func updateArmedActivity() {
        if isArmed, armedActivity == nil {
            armedActivity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep,
                reason: "Armed: the heartbeat and re-applies must run on time")
        } else if !isArmed, let activity = armedActivity {
            ProcessInfo.processInfo.endActivity(activity)
            armedActivity = nil
        }
    }

    /// Sleeps until the controller's next re-apply is due. Rescheduled after
    /// every change, so a disarm leaves nothing pending.
    private func scheduleReapply() {
        reapplyTimer?.cancel()
        reapplyTimer = nil
        guard let arming, let due = arming.controller.nextReapply else { return }
        reapplyTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, due.timeIntervalSinceNow)))
            guard let self, !Task.isCancelled else { return }
            arming.reapplyIfDue(at: Date())
            self.publish()
        }
    }

    /// Sleeps until display-off's next check is due, about 2 s after it
    /// turned the displays off.
    private func scheduleDisplayCheck() {
        displayCheckTimer?.cancel()
        displayCheckTimer = nil
        guard let due = displayOff.nextCheck else { return }
        displayCheckTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, due.timeIntervalSinceNow)))
            guard let self, !Task.isCancelled else { return }
            self.displayOff.checkIfDue(
                armed: self.isArmed, lidClosed: ClamshellFlagLidGuard.readLidClosed(), at: Date())
            self.publish()
        }
    }
}

/// A turn-on flow's heartbeats and replies, kept in the watchdog monitor.
extension AppModel: WatchdogTurnOnLink {
    func turnOnStarted() {
        turningWatchdogOn = true
        watchdog.discardReplies()
    }

    func discardReplies() {
        watchdog.discardReplies()
    }

    /// No earlier reading counts, so another starts at once: a round that's
    /// waiting would otherwise find none to go by.
    func registered() {
        watchdog.registered(at: UptimeClock.now())
        startReading()
    }

    func sendHeartbeat() {
        noteLidGuardOpened()
        guard let armed = watchdog.heartbeatSays(armed: isArmed, disarmFailed: armDisarmFailed) else { return }
        sendHeartbeat(armed: armed)
    }

    var heardSinceRegistered: Bool {
        watchdog.heardSinceRegistered
    }

    /// Normal health rounds take over, starting with one now.
    func turnOnEnded() {
        turningWatchdogOn = false
        watchdog.turnOnEnded(at: UptimeClock.now())
        startReading()
        guard launched else { return }
        Task { await checkWatchdog() }
    }
}

/// A turn-off flow, failing closed while it runs.
extension AppModel: WatchdogTurnOffLink {
    /// Armed, or a failed clear may have left the flag set: what the
    /// heartbeats tell the watchdog. Until the launch pass has run, an
    /// earlier run's journal may mean the flag is still set, and while
    /// arming waits for the watchdog after the lid guard first opens, a
    /// decision is pending on it: the app needs it then too. The same
    /// conditions as the menu's `turnOffWatchdogDisabled`, read live.
    var needsWatchdog: Bool {
        !launched || arming?.awaitingWatchdog == true || isArmed || armDisarmFailed
    }

    /// The watchdog counts as not registered from now on, so nothing arms
    /// on it while it's unregistered: replies stop counting, and Policy
    /// runs at once on the unhealthy watchdog rather than waiting for a
    /// round.
    func turnOffStarted() {
        turningWatchdogOff = true
        watchdog.discardReplies()
        watchdogHealth = .unhealthy(.notRegistered)
        Self.logger.notice("turning the watchdog off; it counts as not registered meanwhile")
        guard let arming else { return }
        arming.watchdogHealthChanged(watchdogHealth, at: Date())
        publish()
    }

    /// Normal health rounds take over, starting with one now: they read
    /// the watchdog as not registered, or, after a failed unregister, as
    /// healthy again once it replies. After an unregister the menu stops
    /// offering Turn Off Watchdog at once, rather than at that round.
    func turnOffEnded(unregistered: Bool) {
        turningWatchdogOff = false
        if unregistered {
            watchdogRegistered = false
            watchdogRegistration = .notRegistered
            watchdog.turnedOff(at: UptimeClock.now())
        } else {
            watchdog.turnOnEnded(at: UptimeClock.now())
            startReading()
        }
        guard launched else { return }
        Task { await checkWatchdog() }
    }
}

/// `wns` requests take the menu's own paths: `keepAwakeManually(for:)` and
/// `disarm()`, and `wns log` reads the History window's history.
extension AppModel: CLIApp {
    /// The session log newest first. Throws when it can't be read, so the
    /// window and `wns log` never show that as an empty history.
    func history() throws(JournalError) -> SessionHistory {
        try SessionHistory.read(from: sessionLog)
    }

    /// Runs Policy again first, so an override that ended since the last
    /// reading isn't reported as armed.
    func status() -> AppStatus {
        arming?.recheckPolicy(at: Date())
        publish()
        return AppStatus(
            state: state, override: override, lidClosed: ClamshellFlagLidGuard.readLidClosed(), deskMode: deskMode,
            power: arming?.lastReading?.power, thermal: arming?.lastReading?.thermal, disarmFailed: disarmFailed,
            guardFailure: guardFailure, displayStayedOn: displayStayedOn,
            watchedAgentsUnreadable: watchedAgentsUnreadable, starting: showsStartingUp, heldOff: heldOffAgents)
    }
}
