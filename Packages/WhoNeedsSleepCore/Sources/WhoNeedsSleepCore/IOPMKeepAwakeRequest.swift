import Foundation
import IOKit.pwr_mgt
import Synchronization

/// The app's `PreventUserIdleSystemSleep` request, held while armed. macOS
/// releases it automatically if the process dies, so unlike the lid flag it
/// can't be left behind.
public final class IOPMKeepAwakeRequest: KeepAwakeRequest {
    private let name: String
    private let id = Mutex<IOPMAssertionID?>(nil)

    public init(name: String) {
        self.name = name
    }

    deinit {
        release()
    }

    public func acquire() -> Bool {
        id.withLock { id in
            if id != nil { return true }
            var newID = IOPMAssertionID(0)
            let result = IOPMAssertionCreateWithName(
                kIOPMAssertPreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                name as CFString,
                &newID)
            guard result == kIOReturnSuccess else { return false }
            id = newID
            return true
        }
    }

    public func release() {
        id.withLock { id in
            guard let held = id else { return }
            IOPMAssertionRelease(held)
            id = nil
        }
    }
}
