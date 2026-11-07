import Foundation
import IOKit.pwr_mgt

/// A `PreventUserIdleSystemSleep` keep-awake request, held while armed so the
/// Mac doesn't idle-sleep with the lid open. macOS releases it automatically if
/// the process dies, so unlike the lid flag it can't be left behind.
final class IdleSleepAssertion {
    private let id: IOPMAssertionID

    init?(name: String) {
        var id = IOPMAssertionID(0)
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertPreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            name as CFString,
            &id)
        guard result == kIOReturnSuccess else { return nil }
        self.id = id
    }

    func release() {
        IOPMAssertionRelease(id)
    }
}
