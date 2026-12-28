import XCTest
@testable import Cotabby

@MainActor
final class FocusSessionPauseMonitorTests: XCTestCase {
    private let lockedSession: [String: Any] = [ScreenSessionProbe.screenIsLockedKey: true, "kCGSSessionUserIDKey": 501]
    private let unlockedSession: [String: Any] = ["kCGSSessionUserIDKey": 501]

    /// Every reading a test does not set is a fixed "nothing is wrong" value. The production
    /// defaults read the real Mac, so a test left on them fails while its own screensaver is up or
    /// its display is asleep. Retained because releasing a main-actor object inside a test can crash
    /// the runner (see `TestLifetime`); each test still calls `stop()`.
    private func makeMonitor(
        sessionInfo: @escaping () -> [String: Any]?,
        frontmostIdentity: @escaping () -> (bundle: String?, name: String?),
        displayIsAsleep: @escaping () -> Bool? = { false },
        screensaverEngineRunning: @escaping () -> Bool? = { false },
        secondsSinceKeyPress: @escaping () -> TimeInterval = { .infinity },
        uptime: @escaping () -> TimeInterval = { 0 }
    ) -> FocusSessionPauseMonitor {
        TestLifetime.retain(FocusSessionPauseMonitor(
            sessionInfo: sessionInfo,
            frontmostIdentity: frontmostIdentity,
            displayIsAsleep: displayIsAsleep,
            screensaverEngineRunning: screensaverEngineRunning,
            secondsSinceKeyPress: secondsSinceKeyPress,
            uptime: uptime
        ))
    }

    /// Regression: after unlock macOS removes the lock key. A watchdog re-read of that snapshot
    /// must clear a stale locked flag; previously the missing key meant "unknown" and the pause
    /// stuck until Cotabby was relaunched.
    func test_refreshClearsStaleLockOnceSessionDropsLockKey() {
        var session: [String: Any]? = lockedSession
        var frontmost: (bundle: String?, name: String?) = ("com.apple.loginwindow", "loginwindow")
        let monitor = makeMonitor(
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
        let monitor = makeMonitor(
            sessionInfo: { self.lockedSession },
            frontmostIdentity: { ("com.apple.Safari", "Safari") }
        )
        monitor.start()
        monitor.refreshObservedState()
        XCTAssertEqual(monitor.policy.reason, "Screen is locked.")
        monitor.stop()
    }

    func test_unavailableSnapshotKeepsNotificationDrivenState() {
        let monitor = makeMonitor(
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
        let monitor = makeMonitor(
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

    /// A missed `didstop` is recovered from the engine process, not from the frontmost app:
    /// once the engine has exited, a refresh clears the stale screensaver flag.
    func test_refreshClearsAStaleScreensaverFlagOnceTheEngineExits() {
        var engineRunning: Bool? = true
        let monitor = makeMonitor(
            sessionInfo: { self.unlockedSession },
            frontmostIdentity: { ("com.apple.Safari", "Safari") },
            screensaverEngineRunning: { engineRunning }
        )
        monitor.start()
        monitor.handle(.screensaverStarted)
        XCTAssertEqual(monitor.policy.reason, "Screensaver is running.")

        engineRunning = false
        monitor.refreshObservedState()
        XCTAssertFalse(monitor.policy.isScreensaverActive)
        XCTAssertFalse(monitor.policy.isPaused)
        monitor.stop()
    }

    /// Regression: the screensaver can cover the desktop while the app underneath stays
    /// frontmost. A watchdog or manual refresh must not read that app as "screensaver stopped".
    func test_refreshKeepsScreensaverPauseWhileEngineRunsBehindFrontmostApp() {
        let monitor = makeMonitor(
            sessionInfo: { self.unlockedSession },
            frontmostIdentity: { ("com.apple.Safari", "Safari") },
            screensaverEngineRunning: { true }
        )
        monitor.start()
        monitor.handle(.screensaverStarted)
        XCTAssertEqual(monitor.policy.reason, "Screensaver is running.")

        monitor.refreshObservedState()
        XCTAssertTrue(monitor.policy.isScreensaverActive)
        XCTAssertEqual(monitor.policy.reason, "Screensaver is running.")
        monitor.stop()
    }

    func test_refreshDoesNotClearScreensaverWhenEngineStateIsUnknown() {
        var frontmost: (bundle: String?, name: String?) = ("com.apple.Safari", "Safari")
        var engineRunning: Bool? = true
        let monitor = makeMonitor(
            sessionInfo: { self.unlockedSession },
            frontmostIdentity: { frontmost },
            screensaverEngineRunning: { engineRunning }
        )
        monitor.start()
        monitor.handle(.screensaverStarted)
        frontmost = (nil, nil)
        engineRunning = nil
        monitor.refreshObservedState()
        XCTAssertTrue(monitor.policy.isScreensaverActive)
        XCTAssertEqual(monitor.policy.reason, "Screensaver is running.")
        monitor.stop()
    }

    /// Launching while the screensaver is already running missed `didstart`, and the app
    /// underneath can still be frontmost. The running engine pauses polling at start.
    func test_startPausesWhenScreensaverEngineIsAlreadyRunning() {
        let monitor = makeMonitor(
            sessionInfo: { self.unlockedSession },
            frontmostIdentity: { ("com.apple.Safari", "Safari") },
            displayIsAsleep: { false },
            screensaverEngineRunning: { true }
        )
        monitor.start()
        XCTAssertTrue(monitor.policy.isScreensaverActive)
        XCTAssertEqual(monitor.policy.reason, "Screensaver is running.")
        monitor.stop()
    }

    /// Regression: a launch after the displays slept missed `screensDidSleep`. The first start
    /// adopts the live asleep reading, and the watchdog can still clear it once they wake.
    func test_startPausesWhenDisplaysAreAlreadyAsleep() {
        var asleep: Bool? = true
        let monitor = makeMonitor(
            sessionInfo: { self.unlockedSession },
            frontmostIdentity: { ("com.apple.Safari", "Safari") },
            displayIsAsleep: { asleep },
            screensaverEngineRunning: { false }
        )
        monitor.start()
        XCTAssertTrue(monitor.policy.areScreensAsleep)
        XCTAssertEqual(monitor.policy.reason, "Displays are asleep.")

        asleep = false
        monitor.refreshObservedState()
        XCTAssertFalse(monitor.policy.isPaused)
        monitor.stop()
    }

    /// Regression: a launch after Fast User Switching missed `sessionDidResignActive`.
    func test_startPausesWhenSessionIsAlreadyOffConsole() {
        var session = unlockedSession
        session[ScreenSessionProbe.onConsoleKey] = false
        let monitor = makeMonitor(
            sessionInfo: { session },
            frontmostIdentity: { ("com.apple.Safari", "Safari") },
            displayIsAsleep: { false },
            screensaverEngineRunning: { false }
        )
        monitor.start()
        XCTAssertTrue(monitor.policy.isSessionResigned)
        XCTAssertEqual(monitor.policy.reason, "Login session is inactive.")
        monitor.stop()
    }

    func test_laterRefreshStillDoesNotSetSleepOrResignedFromTheProbe() {
        var asleep: Bool? = false
        var session = unlockedSession
        session[ScreenSessionProbe.onConsoleKey] = true
        let monitor = makeMonitor(
            sessionInfo: { session },
            frontmostIdentity: { ("com.apple.Safari", "Safari") },
            displayIsAsleep: { asleep },
            screensaverEngineRunning: { false }
        )
        monitor.start()
        XCTAssertFalse(monitor.policy.isPaused)

        asleep = true
        session[ScreenSessionProbe.onConsoleKey] = false
        monitor.refreshObservedState()
        XCTAssertFalse(monitor.policy.areScreensAsleep, "a later probe stays clear-only")
        XCTAssertFalse(monitor.policy.isSessionResigned, "a later probe stays clear-only")
        monitor.stop()
    }

    /// The tracker safety net must attribute a screensaver capture to the screensaver, and the
    /// next refresh must not undo it just because another app is frontmost.
    func test_screensaverCaptureNotesScreensaverNotLoginWindow() {
        let monitor = makeMonitor(
            sessionInfo: { self.unlockedSession },
            frontmostIdentity: { ("com.apple.Safari", "Safari") },
            screensaverEngineRunning: { true }
        )
        monitor.start()
        monitor.noteSkippedFocusSurface(
            bundleIdentifier: "com.apple.ScreenSaver.Engine",
            applicationName: "ScreenSaverEngine"
        )
        XCTAssertFalse(monitor.policy.isLoginSurfaceFrontmost)
        XCTAssertEqual(monitor.policy.reason, "Screensaver is running.")

        monitor.refreshObservedState()
        XCTAssertEqual(monitor.policy.reason, "Screensaver is running.")
        monitor.stop()
    }

    func test_loginWindowCaptureStillNotesLoginWindow() {
        let monitor = makeMonitor(
            sessionInfo: { self.unlockedSession },
            frontmostIdentity: { ("com.apple.loginwindow", "loginwindow") },
            screensaverEngineRunning: { false }
        )
        monitor.start()
        monitor.noteSkippedFocusSurface(bundleIdentifier: "com.apple.loginwindow", applicationName: "loginwindow")
        XCTAssertTrue(monitor.policy.isLoginSurfaceFrontmost)
        XCTAssertEqual(monitor.policy.reason, "Login window is focused.")
        monitor.stop()
    }

    /// macOS posts the screensaver notifications in lowercase, and distributed notification
    /// names are case-sensitive. Assert the names the monitor registers, without broadcasting
    /// them: a real post is delivered to every Cotabby instance in the login session.
    func test_screensaverNotificationNamesAreTheLowercaseOnesMacOSPosts() {
        XCTAssertEqual(
            FocusSessionPauseMonitor.screensaverDidStartNotification.rawValue,
            "com.apple.screensaver.didstart"
        )
        XCTAssertEqual(
            FocusSessionPauseMonitor.screensaverDidStopNotification.rawValue,
            "com.apple.screensaver.didstop"
        )
    }

    func test_screensaverStartAndStopEventsPauseAndResume() {
        var engineRunning: Bool? = false
        let monitor = makeMonitor(
            sessionInfo: { self.unlockedSession },
            frontmostIdentity: { ("com.apple.Safari", "Safari") },
            displayIsAsleep: { false },
            screensaverEngineRunning: { engineRunning }
        )
        monitor.start()
        XCTAssertFalse(monitor.policy.isPaused)

        engineRunning = true
        monitor.handle(.screensaverStarted)
        XCTAssertEqual(monitor.policy.reason, "Screensaver is running.")

        engineRunning = false
        monitor.handle(.screensaverStopped)
        XCTAssertFalse(monitor.policy.isScreensaverActive)
        XCTAssertFalse(monitor.policy.isPaused)
        monitor.stop()
    }

    /// A refresh must not treat "classic engine is not running" as "screensaver stopped"
    /// when the probe cannot tell. On macOS 14+ the engine is short-lived, and a false
    /// reading would clear the flag set by didstart.
    func test_refreshKeepsScreensaverPauseWhenProbeCannotTell() {
        let monitor = makeMonitor(
            sessionInfo: { self.unlockedSession },
            frontmostIdentity: { ("com.apple.Safari", "Safari") },
            displayIsAsleep: { false },
            screensaverEngineRunning: { nil }
        )
        monitor.start()
        monitor.handle(.screensaverStarted)
        monitor.refreshObservedState()
        XCTAssertTrue(monitor.policy.isScreensaverActive)
        XCTAssertEqual(monitor.policy.reason, "Screensaver is running.")
        monitor.stop()
    }

    func test_legacyScreenSaverCaptureNotesScreensaverNotLoginWindow() {
        let monitor = makeMonitor(
            sessionInfo: { self.unlockedSession },
            frontmostIdentity: { ("com.apple.Safari", "Safari") },
            screensaverEngineRunning: { true }
        )
        monitor.start()
        monitor.noteSkippedFocusSurface(
            bundleIdentifier: "com.apple.ScreenSaver.Engine.legacyScreenSaver",
            applicationName: "legacyScreenSaver"
        )
        XCTAssertFalse(monitor.policy.isLoginSurfaceFrontmost)
        XCTAssertEqual(monitor.policy.reason, "Screensaver is running.")
        monitor.stop()
    }

    func test_frontmostScreensaverReportsScreensaverNotLoginWindow() {
        let monitor = makeMonitor(
            sessionInfo: { self.unlockedSession },
            frontmostIdentity: { ("com.apple.ScreenSaver.Engine", "ScreenSaverEngine") },
            screensaverEngineRunning: { false }
        )
        monitor.start()
        XCTAssertFalse(monitor.policy.isLoginSurfaceFrontmost)
        XCTAssertTrue(monitor.policy.isScreensaverActive)
        XCTAssertEqual(monitor.policy.reason, "Screensaver is running.")
        monitor.stop()
    }

    func test_refreshRecoversAMissedDisplayWake() {
        var asleep: Bool? = true
        let monitor = makeMonitor(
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
        let monitor = makeMonitor(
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

    /// A Screen Sharing login never owns the console and a Mac without a display can read as asleep
    /// for good, so those readings never clear by themselves. Typing there must still bring
    /// suggestions back; a key pressed before the pause (the shortcut that caused it) must not.
    func test_typingEndsAPauseWhoseReadingsNeverClear() {
        var session = unlockedSession
        session[ScreenSessionProbe.onConsoleKey] = false
        var now: TimeInterval = 100
        var lastKeyPress: TimeInterval = 99
        let monitor = makeMonitor(
            sessionInfo: { session },
            frontmostIdentity: { ("com.apple.Safari", "Safari") },
            displayIsAsleep: { true },
            secondsSinceKeyPress: { now - lastKeyPress },
            uptime: { now }
        )
        monitor.start()
        XCTAssertEqual(monitor.policy.reason, "Login session is inactive.")

        now = 105
        monitor.refreshObservedState()
        XCTAssertTrue(monitor.policy.isPaused, "the last key press came before the pause")

        lastKeyPress = 107
        now = 110
        monitor.refreshObservedState()
        XCTAssertFalse(monitor.policy.isPaused)

        now = 115
        monitor.refreshObservedState()
        XCTAssertFalse(monitor.policy.isPaused, "the same readings must not pause it again")
        monitor.stop()
    }

    func test_typingThePasswordDoesNotEndALock() {
        var now: TimeInterval = 100
        let monitor = makeMonitor(
            sessionInfo: { self.lockedSession },
            frontmostIdentity: { ("com.apple.loginwindow", "loginwindow") },
            secondsSinceKeyPress: { 1 },
            uptime: { now }
        )
        monitor.start()
        now = 105
        monitor.refreshObservedState()
        XCTAssertEqual(monitor.policy.reason, "Screen is locked.")
        monitor.stop()
    }

    /// Force Quit belongs to the login window but locks nothing, so no unlock notification follows
    /// it. The app that comes back to the front is what ends that pause.
    func test_leavingALoginWindowDialogResumesWhenAnotherAppComesForward() {
        var frontmost: (bundle: String?, name: String?) = ("com.apple.loginwindow", "loginwindow")
        var frontmostReads = 0
        let monitor = makeMonitor(
            sessionInfo: { self.unlockedSession },
            frontmostIdentity: {
                frontmostReads += 1
                return frontmost
            }
        )
        monitor.start()
        XCTAssertEqual(monitor.policy.reason, "Login window is focused.")

        frontmost = ("com.apple.Safari", "Safari")
        monitor.frontmostApplicationChanged()
        XCTAssertFalse(monitor.policy.isPaused)

        let readsWhenResumed = frontmostReads
        monitor.frontmostApplicationChanged()
        XCTAssertEqual(frontmostReads, readsWhenResumed, "an app switch while polling reads nothing")
        monitor.stop()
    }

    func test_repeatedStartKeepsADisplaySleepPause() {
        let monitor = makeMonitor(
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
