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

    func test_settleSleepIntervalsAreGapsFromTheUnlockEvent() {
        let intervals = FocusSessionPauseMonitor.settleSleepIntervals(from: [0.3, 1, 2])
        XCTAssertEqual(intervals.count, 3)
        XCTAssertEqual(intervals[0], 0.3, accuracy: 0.000_000_1)
        XCTAssertEqual(intervals[1], 0.7, accuracy: 0.000_000_1)
        XCTAssertEqual(intervals[2], 1, accuracy: 0.000_000_1)
    }

    func test_screensWokeDoesNotPublishAnUnlockedStateWhileTheLockKeyIsSet() {
        var session: [String: Any]? = unlockedSession
        let monitor = FocusSessionPauseMonitor(
            sessionInfo: { session },
            frontmostIdentity: { ("com.apple.Safari", "Safari") }
        )
        var unpausedAfterStart = 0
        monitor.onChange = { policy in
            if !policy.isPaused {
                unpausedAfterStart += 1
            }
        }
        monitor.start()
        XCTAssertFalse(monitor.policy.isPaused)

        monitor.handle(.screensSlept)
        XCTAssertEqual(monitor.policy.reason, "Displays are asleep.")
        unpausedAfterStart = 0

        session = lockedSession
        monitor.handle(.screensWoke)
        XCTAssertEqual(unpausedAfterStart, 0, "resume must not run before the lock probe")
        XCTAssertEqual(monitor.policy.reason, "Screen is locked.")
        XCTAssertFalse(monitor.policy.areScreensAsleep)
        monitor.stop()
    }

    func test_refreshClearsAStaleScreensaverFlagWhenANormalAppIsFrontmost() {
        let monitor = FocusSessionPauseMonitor(
            sessionInfo: { self.unlockedSession },
            frontmostIdentity: { ("com.apple.Safari", "Safari") }
        )
        monitor.start()
        monitor.handle(.screensaverStarted)
        XCTAssertEqual(monitor.policy.reason, "Screensaver is running.")

        monitor.refreshObservedState()
        XCTAssertFalse(monitor.policy.isScreensaverActive)
        XCTAssertFalse(monitor.policy.isPaused)
        monitor.stop()
    }

    func test_refreshDoesNotClearScreensaverWhenFrontmostIdentityIsUnknown() {
        var frontmost: (bundle: String?, name: String?) = ("com.apple.Safari", "Safari")
        let monitor = FocusSessionPauseMonitor(
            sessionInfo: { self.unlockedSession },
            frontmostIdentity: { frontmost }
        )
        monitor.start()
        monitor.handle(.screensaverStarted)
        frontmost = (nil, nil)
        monitor.refreshObservedState()
        XCTAssertTrue(monitor.policy.isScreensaverActive)
        XCTAssertEqual(monitor.policy.reason, "Screensaver is running.")
        monitor.stop()
    }

    func test_frontmostScreensaverReportsScreensaverNotLoginWindow() {
        let monitor = FocusSessionPauseMonitor(
            sessionInfo: { self.unlockedSession },
            frontmostIdentity: { ("com.apple.ScreenSaver.Engine", "ScreenSaverEngine") }
        )
        monitor.start()
        XCTAssertFalse(monitor.policy.isLoginSurfaceFrontmost)
        XCTAssertTrue(monitor.policy.isScreensaverActive)
        XCTAssertEqual(monitor.policy.reason, "Screensaver is running.")
        monitor.stop()
    }

    func test_refreshRecoversAMissedDisplayWake() {
        var asleep: Bool? = true
        let monitor = FocusSessionPauseMonitor(
            sessionInfo: { self.unlockedSession },
            frontmostIdentity: { ("com.apple.Safari", "Safari") },
            displayIsAsleep: { asleep }
        )
        monitor.start()
        monitor.handle(.screensSlept)
        monitor.refreshObservedState()
        XCTAssertEqual(monitor.policy.reason, "Displays are asleep.", "an asleep display keeps the pause")

        asleep = nil
        monitor.refreshObservedState()
        XCTAssertTrue(monitor.policy.areScreensAsleep, "an unknown display state must not clear the flag")

        asleep = false
        monitor.refreshObservedState()
        XCTAssertFalse(monitor.policy.isPaused)
        monitor.stop()
    }

    func test_refreshRecoversAMissedSessionActiveOnlyWhenOnConsole() {
        var session: [String: Any] = unlockedSession
        let monitor = FocusSessionPauseMonitor(
            sessionInfo: { session },
            frontmostIdentity: { ("com.apple.Safari", "Safari") },
            displayIsAsleep: { false }
        )
        monitor.start()
        monitor.handle(.sessionResigned)
        monitor.refreshObservedState()
        XCTAssertEqual(monitor.policy.reason, "Login session is inactive.", "no console key, no recovery")

        session[ScreenSessionProbe.onConsoleKey] = false
        monitor.refreshObservedState()
        XCTAssertTrue(monitor.policy.isSessionResigned)

        session[ScreenSessionProbe.onConsoleKey] = true
        monitor.refreshObservedState()
        XCTAssertFalse(monitor.policy.isPaused)
        monitor.stop()
    }

    func test_repeatedStartKeepsADisplaySleepPause() {
        let monitor = FocusSessionPauseMonitor(
            sessionInfo: { self.unlockedSession },
            frontmostIdentity: { ("com.apple.Safari", "Safari") },
            displayIsAsleep: { true }
        )
        monitor.start()
        monitor.handle(.screensSlept)
        XCTAssertEqual(monitor.policy.reason, "Displays are asleep.")

        monitor.start()
        XCTAssertTrue(monitor.policy.areScreensAsleep)
        XCTAssertEqual(monitor.policy.reason, "Displays are asleep.")
        monitor.stop()
    }
}
