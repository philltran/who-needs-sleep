import AppKit
import CoreGraphics
import IOKit
import IOKit.ps
import IOKit.pwr_mgt
import notify

/// Watches every event that can clear the lid-sleep flag (ADR-0007), plus
/// system will-sleep for guard-failure detection. Handlers run on the main
/// actor. The C callbacks hold this object unretained, so call `stop()`
/// before releasing it.
@MainActor
final class ReapplyEventSources {
    enum Event: String {
        case powerSource = "power-source change"
        case wake = "system wake"
        case screensSlept = "screens sleep"
        case screensWoke = "screens wake"
        case displays = "display reconfiguration"
        case lidClosed = "lid close"
        case lidOpened = "lid open"
    }

    // IOMessage.h and IOPM.h build these with function-like macros, which
    // Swift doesn't import.
    private nonisolated static let canSystemSleep: UInt32 = 0xE000_0270
    private nonisolated static let systemWillSleep: UInt32 = 0xE000_0280
    private nonisolated static let systemHasPoweredOn: UInt32 = 0xE000_0300
    private nonisolated static let clamshellStateChange: UInt32 = 0xE003_4100

    private var onEvent: (@MainActor (Event) -> Void)?
    private var onWillSleep: (@MainActor () -> Void)?
    private var started = false
    private var powerSourceToken: Int32?
    private var rootPort: io_connect_t = 0
    private var systemPowerPort: IONotificationPortRef?
    private var systemPowerNotifier: io_object_t = 0
    private var displaysWatched = false
    private var lidPort: IONotificationPortRef?
    private var lidNotification: io_object_t = 0
    private var observers: [any NSObjectProtocol] = []

    /// Registers every source and returns what couldn't be watched, named as
    /// in "couldn't watch for …". Only the first call registers.
    func start(onEvent: @escaping @MainActor (Event) -> Void, onWillSleep: @escaping @MainActor () -> Void) -> [String] {
        guard !started else { return [] }
        started = true
        self.onEvent = onEvent
        self.onWillSleep = onWillSleep
        var failed: [String] = []
        if !watchPowerSource() { failed.append("power-source changes") }
        if !watchSystemPower() { failed.append("system sleep and wake") }
        watchScreens()
        if !watchDisplays() { failed.append("display changes") }
        if !watchLid() { failed.append("lid open and close") }
        return failed
    }

    /// Releases every registration. Safe to call more than once.
    func stop() {
        onEvent = nil
        onWillSleep = nil
        if let token = powerSourceToken {
            notify_cancel(token)
            powerSourceToken = nil
        }
        if rootPort != 0 {
            IODeregisterForSystemPower(&systemPowerNotifier)
            IOServiceClose(rootPort)
            rootPort = 0
        }
        if let port = systemPowerPort {
            IONotificationPortDestroy(port)
            systemPowerPort = nil
        }
        if displaysWatched {
            CGDisplayRemoveReconfigurationCallback(Self.displaysChanged, refcon)
            displaysWatched = false
        }
        if lidNotification != 0 {
            IOObjectRelease(lidNotification)
            lidNotification = 0
        }
        if let port = lidPort {
            IONotificationPortDestroy(port)
            lidPort = nil
        }
        let center = NSWorkspace.shared.notificationCenter
        for observer in observers {
            center.removeObserver(observer)
        }
        observers = []
    }

    private var refcon: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }

    private static func from(_ refcon: UnsafeMutableRawPointer?) -> ReapplyEventSources? {
        refcon.map { Unmanaged<ReapplyEventSources>.fromOpaque($0).takeUnretainedValue() }
    }

    private func watchPowerSource() -> Bool {
        var token: Int32 = 0
        let status = notify_register_dispatch(kIOPSNotifyPowerSource, &token, .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onEvent?(.powerSource) }
        }
        guard status == UInt32(NOTIFY_STATUS_OK) else { return false }
        powerSourceToken = token
        return true
    }

    /// Wake, including DarkWake, and will-sleep. Every sleep message must be
    /// answered, or macOS waits for a timeout before sleeping.
    private func watchSystemPower() -> Bool {
        var port: IONotificationPortRef?
        rootPort = IORegisterForSystemPower(refcon, &port, { refcon, _, messageType, argument in
            MainActor.assumeIsolated {
                guard let sources = ReapplyEventSources.from(refcon) else { return }
                switch messageType {
                case ReapplyEventSources.canSystemSleep:
                    IOAllowPowerChange(sources.rootPort, Int(bitPattern: argument))
                case ReapplyEventSources.systemWillSleep:
                    sources.onWillSleep?()
                    IOAllowPowerChange(sources.rootPort, Int(bitPattern: argument))
                case ReapplyEventSources.systemHasPoweredOn:
                    sources.onEvent?(.wake)
                default:
                    break
                }
            }
        }, &systemPowerNotifier)
        guard rootPort != 0, let port else { return false }
        systemPowerPort = port
        IONotificationPortSetDispatchQueue(port, .main)
        return true
    }

    private func watchScreens() {
        let center = NSWorkspace.shared.notificationCenter
        for (name, event) in [
            (NSWorkspace.screensDidSleepNotification, Event.screensSlept),
            (NSWorkspace.screensDidWakeNotification, Event.screensWoke),
        ] {
            observers.append(
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.onEvent?(event) }
                })
        }
    }

    /// Kept as one value so `stop()` removes the same callback it added.
    private nonisolated static let displaysChanged: CGDisplayReconfigurationCallBack = { _, flags, refcon in
        // The begin call comes before anything has changed.
        guard !flags.contains(.beginConfigurationFlag) else { return }
        let address = UInt(bitPattern: refcon)
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                ReapplyEventSources.from(UnsafeMutableRawPointer(bitPattern: address))?.onEvent?(.displays)
            }
        }
    }

    private func watchDisplays() -> Bool {
        displaysWatched = CGDisplayRegisterReconfigurationCallback(Self.displaysChanged, refcon) == .success
        return displaysWatched
    }

    private func watchLid() -> Bool {
        let rootDomain = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard rootDomain != IO_OBJECT_NULL else { return false }
        defer { IOObjectRelease(rootDomain) }
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return false }
        IONotificationPortSetDispatchQueue(port, .main)
        let result = IOServiceAddInterestNotification(port, rootDomain, kIOGeneralInterest, { refcon, _, messageType, argument in
            guard messageType == ReapplyEventSources.clamshellStateChange else { return }
            let closed = (UInt(bitPattern: argument) & UInt(kClamshellStateBit)) != 0
            MainActor.assumeIsolated {
                ReapplyEventSources.from(refcon)?.onEvent?(closed ? .lidClosed : .lidOpened)
            }
        }, refcon, &lidNotification)
        guard result == KERN_SUCCESS else {
            IONotificationPortDestroy(port)
            return false
        }
        lidPort = port
        return true
    }
}
