import Dispatch

extension DispatchQueue {
    /// Checks of local items. A check on an unresponsive disk can hold its
    /// thread indefinitely, even after Cancel. The queue is concurrent so the
    /// next check does not wait behind it. The system stops adding threads after
    /// about 64 stuck checks.
    static let filesystemChecks = DispatchQueue(
        label: "MPVLauncher.filesystem-checks", qos: .userInitiated, attributes: .concurrent
    )

    /// Runs a call that can block on this queue's own threads. Swift's
    /// cooperative pool has about one thread per CPU core, so blocked calls
    /// there can stall every other task.
    func performBlocking<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            async { continuation.resume(returning: body()) }
        }
    }
}
