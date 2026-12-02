import Foundation

struct SyncSchedule {
    private var pending = false
    private var nextDesktopRetry = Date.distantPast

    mutating func deferSync() {
        pending = true
    }

    mutating func takeDeferredSync() -> Bool {
        let requested = pending
        pending = false
        return requested
    }

    mutating func desktopSyncIsDue(at now: Date, canSync: Bool, retriesEnabled: Bool) -> Bool {
        guard canSync, pending || (retriesEnabled && nextDesktopRetry <= now) else { return false }
        pending = false
        nextDesktopRetry = now.addingTimeInterval(12)
        return true
    }

    mutating func canStart(busy: Bool, retryWhenBusy: Bool) -> Bool {
        guard busy else { return true }
        if retryWhenBusy { deferSync() }
        return false
    }
}
