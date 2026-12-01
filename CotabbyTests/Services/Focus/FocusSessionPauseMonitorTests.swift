import XCTest
@testable import Cotabby

@MainActor
final class FocusSessionPauseMonitorTests: XCTestCase {
    private let lockedSession: [String: Any] = [ScreenSessionProbe.screenIsLockedKey: true, "kCGSSessionUserIDKey": 501]
    private let unlockedSession: [String: Any] = ["kCGSSessionUserIDKey": 501]

    /// Regression: after unlock macOS removes the lock key. A watchdog re-read of that snapshot
    /// must clear a stale locked flag; previously the missing key meant "unknown" and the pause
    /// stuck until Cotabby was relaunched.
    func test_refreshClearsStaleLockOnceSessionDropsLockKey() {
        var session: [String: Any]? = lockedSession
        var frontmost: (bundle: String?, name: String?) = ("com.apple.loginwindow", "loginwindow")
        let monitor = FocusSessionPauseMonitor(
            sessionInfo: { session },
            frontmostIdentity: { frontmost }
        )
        var changes: [FocusSessionPausePolicy] = []
        monitor.onChange = { changes.append($0) }

        monitor.start()
        XCTAssertTrue(monitor.policy.isPaused)
        XCTAssertEqual(monitor.policy.reason, "Screen is locked.")

        // Unlocked, but the user's app has not become frontmost yet: still paused.
        session = unlockedSession
        monitor.refreshObservedState()
        XCTAssertEqual(monitor.policy.reason, "Login window is focused.")

        frontmost = ("com.apple.Safari", "Safari")
        monitor.refreshObservedState()
        XCTAssertFalse(monitor.policy.isPaused)
        XCTAssertEqual(changes.last?.isPaused, false)
        monitor.stop()
    }

    func test_refreshKeepsLockWhileKeyIsPresent() {
        let monitor = FocusSessionPauseMonitor(
            sessionInfo: { self.lockedSession },
            frontmostIdentity: { ("com.apple.Safari", "Safari") }
        )
        monitor.start()
        monitor.refreshObservedState()
        XCTAssertEqual(monitor.policy.reason, "Screen is locked.")
        monitor.stop()
    }

    func test_unavailableSnapshotKeepsNotificationDrivenState() {
        let monitor = FocusSessionPauseMonitor(
            sessionInfo: { nil },
            frontmostIdentity: { ("com.apple.Safari", "Safari") }
        )
        monitor.start()
        XCTAssertFalse(monitor.policy.isPaused)
        monitor.stop()
    }
}
