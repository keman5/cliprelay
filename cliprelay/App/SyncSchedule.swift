import Foundation

struct SyncSchedule {
    private(set) var isRunning = false
    private var pending = false
    private var automaticScheduled = false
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
        guard !isRunning, !automaticScheduled, canSync, pending || (retriesEnabled && nextDesktopRetry <= now) else { return false }
        pending = false
        nextDesktopRetry = now.addingTimeInterval(12)
        return true
    }

    mutating func scheduleAutomatic() -> Bool {
        guard !automaticScheduled, canStart(retryWhenBusy: true) else { return false }
        automaticScheduled = true
        return true
    }

    mutating func takeScheduledAutomatic() {
        automaticScheduled = false
    }

    private mutating func canStart(retryWhenBusy: Bool) -> Bool {
        guard isRunning else { return true }
        if retryWhenBusy { deferSync() }
        return false
    }

    mutating func begin(retryWhenBusy: Bool) -> Bool {
        guard canStart(retryWhenBusy: retryWhenBusy) else { return false }
        isRunning = true
        return true
    }

    mutating func finish() {
        isRunning = false
    }
}
