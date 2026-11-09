import Foundation
import IOKit.ps
import notify

/// Runs `onChange` on the main queue each time `notifyName` is posted. Returns
/// false if the registration failed. It lasts for the life of the process.
@MainActor
func watchPowerSourceChanges(notifyName: String, _ onChange: @escaping @MainActor () -> Void) -> Bool {
    var token: Int32 = 0
    let status = notify_register_dispatch(notifyName, &token, .main) { _ in
        MainActor.assumeIsolated { onChange() }
    }
    return status == UInt32(NOTIFY_STATUS_OK)
}

/// What is powering the Mac right now, such as `AC Power` or `Battery Power`.
func providingPowerSource() -> String {
    IOPSGetProvidingPowerSourceType(nil)?.takeUnretainedValue() as String? ?? "unknown"
}
