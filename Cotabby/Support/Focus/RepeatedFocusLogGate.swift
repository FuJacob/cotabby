import Foundation

/// Allows the first log line for a key, suppresses identical repeats, and allows another line
/// after `repeatInterval` so a stuck state is not silent for an entire debug session.
///
/// Focus polling used to emit "Focus unsupported in loginwindow: Missing text value." on every
/// tick (~16.5k lines in a three-hour lock). The gate is a reference type so the value-typed
/// snapshot resolver can carry it across polls the same way it carries its walk throttles.
final class RepeatedFocusLogGate {
    /// How long a repeated key stays quiet before a reminder line is allowed. One minute is long
    /// enough to flatten a hot poll and short enough that a stuck focus is still visible.
    static let defaultRepeatInterval: TimeInterval = 60

    private let repeatInterval: TimeInterval
    private let now: () -> TimeInterval
    private var lastKey: String?
    private var lastLoggedAt: TimeInterval = 0
    private var suppressedCount = 0

    init(
        repeatInterval: TimeInterval = RepeatedFocusLogGate.defaultRepeatInterval,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.repeatInterval = repeatInterval
        self.now = now
    }

    // Xcode 26.0-26.3 emits an isolated deinit for a stored-property main-actor class whose
    // teardown aborts the process ("pointer being freed was not allocated"). Nothing here needs
    // main-actor cleanup, so a nonisolated deinit is equivalent.
    nonisolated deinit {}

    /// Whether the caller should log `key` now. `suppressedCount` is how many times this same
    /// key was swallowed since the last allowed line. A new key starts at 0 so its first line
    /// does not inherit the previous key's count.
    func allow(_ key: String) -> (shouldLog: Bool, suppressedCount: Int) {
        let timestamp = now()
        if key == lastKey {
            if timestamp - lastLoggedAt < repeatInterval {
                suppressedCount += 1
                return (false, suppressedCount)
            }
            let suppressed = suppressedCount
            suppressedCount = 0
            lastLoggedAt = timestamp
            return (true, suppressed)
        }

        lastKey = key
        lastLoggedAt = timestamp
        suppressedCount = 0
        return (true, 0)
    }
}
