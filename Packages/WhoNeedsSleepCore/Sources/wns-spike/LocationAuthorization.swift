import CoreLocation
import Foundation

/// Gets the Location permission macOS requires before it shows Wi‑Fi network
/// names. Asked only by the commands that need names, never up front.
final class LocationAuthorization: NSObject, CLLocationManagerDelegate {
    enum Outcome {
        case authorized
        case refused(String)
        /// Nobody answered the prompt in time, or macOS never showed one.
        case noAnswer
    }

    /// How long to wait for the user to answer the permission prompt.
    static let answerTimeout: TimeInterval = 60

    private let manager = CLLocationManager()

    /// Asks if the user hasn't answered before, then waits up to `timeout` for
    /// an answer. Core Location delivers it on the run loop of the thread that
    /// made the manager, so this runs the main run loop while waiting.
    @MainActor
    static func ensure(timeout: TimeInterval = answerTimeout) -> Outcome {
        guard CLLocationManager.locationServicesEnabled() else {
            return .refused("Location Services is off (System Settings > Privacy & Security > Location Services)")
        }
        let authorization = LocationAuthorization()
        return withExtendedLifetime(authorization) { authorization.wait(timeout: timeout) }
    }

    private func wait(timeout: TimeInterval) -> Outcome {
        manager.delegate = self
        if manager.authorizationStatus == .notDetermined {
            log("asking for Location permission, which macOS needs before it shows Wi‑Fi network names")
            manager.requestWhenInUseAuthorization()
        }
        let deadline = Date().addingTimeInterval(timeout)
        while manager.authorizationStatus == .notDetermined, Date() < deadline {
            RunLoop.main.run(mode: .default, before: min(deadline, Date().addingTimeInterval(0.2)))
        }
        switch manager.authorizationStatus {
        case .authorizedAlways:
            return .authorized
        case .denied:
            return .refused("Location permission was denied (System Settings > Privacy & Security > Location Services)")
        case .restricted:
            return .refused("Location permission is restricted on this Mac")
        case .notDetermined:
            return .noAnswer
        @unknown default:
            return .refused("unrecognised Location permission status \(manager.authorizationStatus.rawValue)")
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        // Nothing to do: `wait` reads the status each time the run loop wakes.
    }
}

/// Exits 1 unless Location permission is granted: without it, network names
/// are redacted and every result would be misleading.
@MainActor
func requireLocationAuthorization() {
    switch LocationAuthorization.ensure() {
    case .authorized:
        return
    case .refused(let reason):
        logError("\(reason); network names are hidden without it")
        exit(1)
    case .noAnswer:
        logError(
            "no answer to the Location permission request within \(Int(LocationAuthorization.answerTimeout)) s; "
                + "network names are hidden without it")
        exit(1)
    }
}
