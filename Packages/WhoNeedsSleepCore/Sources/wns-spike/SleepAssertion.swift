import Foundation
import IOKit.pwr_mgt

/// A keep-awake request held while armed. macOS releases it automatically if
/// the process dies, so unlike the lid flag it can't be left behind.
final class SleepAssertion {
    private let id: IOPMAssertionID

    init?(type: CFString, name: String) {
        var id = IOPMAssertionID(0)
        let result = IOPMAssertionCreateWithName(
            type,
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
