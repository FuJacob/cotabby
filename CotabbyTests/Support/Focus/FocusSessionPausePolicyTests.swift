import XCTest
@testable import Cotabby

/// Verifies the session-pause state machine: any one of lock, loginwindow, screensaver,
/// resigned session, or sleeping displays pauses polling, and polling resumes only once
/// every reason has cleared.
final class FocusSessionPausePolicyTests: XCTestCase {
    func test_defaultPolicyIsNotPaused() {
        XCTAssertFalse(FocusSessionPausePolicy().isPaused)
        XCTAssertNil(FocusSessionPausePolicy().reason)
    }

    func test_eachPauseReasonSetsADistinctReason() {
        XCTAssertEqual(reason(after: .screenLocked), "Screen is locked.")
        XCTAssertEqual(reason(after: .observed(screenLocked: nil, loginSurfaceFrontmost: true)), "Login window is focused.")
        XCTAssertEqual(reason(after: .screensaverStarted), "Screensaver is running.")
        XCTAssertEqual(reason(after: .sessionResigned), "Login session is inactive.")
        XCTAssertEqual(reason(after: .screensSlept), "Displays are asleep.")
    }

    func test_lockReasonWinsWhenMultipleFlagsAreSet() {
        var policy = FocusSessionPausePolicy()
        policy.apply(.screensSlept)
        policy.apply(.sessionResigned)
        policy.apply(.screenLocked)
        XCTAssertEqual(policy.reason, "Screen is locked.")
        XCTAssertTrue(policy.isPaused)
    }

    func test_unlockDoesNotResumeWhileDisplaysAreAsleep() {
        var policy = FocusSessionPausePolicy()
        policy.apply(.screenLocked)
        policy.apply(.screensSlept)
        policy.apply(.screenUnlocked)
        XCTAssertTrue(policy.isPaused)
        XCTAssertEqual(policy.reason, "Displays are asleep.")

        policy.apply(.screensWoke)
        XCTAssertFalse(policy.isPaused)
        XCTAssertNil(policy.reason)
    }

    func test_screensaverAndSessionFlagsClearIndependently() {
        var policy = FocusSessionPausePolicy()
        policy.apply(.screensaverStarted)
        policy.apply(.sessionResigned)
        policy.apply(.screensaverStopped)
        XCTAssertTrue(policy.isPaused)
        XCTAssertEqual(policy.reason, "Login session is inactive.")

        policy.apply(.sessionBecameActive)
        XCTAssertFalse(policy.isPaused)
    }

    func test_observedLockFlagIsIgnoredWhenTheProbeCannotTell() {
        var policy = FocusSessionPausePolicy()
        policy.apply(.screenLocked)
        policy.apply(.observed(screenLocked: nil, loginSurfaceFrontmost: false))
        XCTAssertTrue(policy.isPaused, "a missing probe must not undo a lock notification")
        XCTAssertFalse(policy.isLoginSurfaceFrontmost)
    }

    func test_observedLockFlagIsAuthoritativeWhenPresent() {
        var policy = FocusSessionPausePolicy()
        policy.apply(.observed(screenLocked: true, loginSurfaceFrontmost: false))
        XCTAssertTrue(policy.isPaused)

        policy.apply(.observed(screenLocked: false, loginSurfaceFrontmost: false))
        XCTAssertFalse(policy.isPaused)
    }

    func test_observedScreensaverFlagClearsOnlyWhenTheProbeCanTell() {
        var policy = FocusSessionPausePolicy()
        policy.apply(.screensaverStarted)
        policy.apply(.observed(screenLocked: false, loginSurfaceFrontmost: false, screensaverActive: nil))
        XCTAssertTrue(policy.isScreensaverActive, "a missing screensaver probe must not undo didStart")

        policy.apply(.observed(screenLocked: false, loginSurfaceFrontmost: false, screensaverActive: false))
        XCTAssertFalse(policy.isScreensaverActive)
        XCTAssertFalse(policy.isPaused)
    }

    func test_observedWakeAndConsoleProbesOnlyClear() {
        var policy = FocusSessionPausePolicy()
        policy.apply(.screensSlept)
        policy.apply(.sessionResigned)
        policy.apply(.observed(
            screenLocked: false, loginSurfaceFrontmost: false, screensAsleep: true, sessionOnConsole: false
        ))
        XCTAssertTrue(policy.areScreensAsleep)
        XCTAssertTrue(policy.isSessionResigned)

        policy.apply(.observed(
            screenLocked: false, loginSurfaceFrontmost: false, screensAsleep: false, sessionOnConsole: true
        ))
        XCTAssertFalse(policy.isPaused)

        policy.apply(.observed(
            screenLocked: false, loginSurfaceFrontmost: false, screensAsleep: true, sessionOnConsole: false
        ))
        XCTAssertFalse(policy.isPaused, "a probe never sets these flags")
    }

    func test_startupProbeAdoptsAnAlreadyAsleepDisplayOrOffConsoleSession() {
        var policy = FocusSessionPausePolicy()
        policy.adoptStartupProbe(screensAsleep: true, sessionOnConsole: false)
        XCTAssertTrue(policy.areScreensAsleep)
        XCTAssertTrue(policy.isSessionResigned)
        XCTAssertTrue(policy.isPaused)

        var awake = FocusSessionPausePolicy()
        awake.adoptStartupProbe(screensAsleep: false, sessionOnConsole: true)
        XCTAssertFalse(awake.isPaused)

        var unknown = FocusSessionPausePolicy()
        unknown.adoptStartupProbe(screensAsleep: nil, sessionOnConsole: nil)
        XCTAssertFalse(unknown.isPaused)
    }

    /// Each flag's own reading can stay wrong for as long as the session lasts, so typing must end
    /// the pause even while every one of them still says "inactive".
    func test_typingInAnUnlockedSessionEndsEveryPauseButTheLock() {
        func readingsStillInactive(screenLocked: Bool?) -> FocusSessionPausePolicy.Event {
            .observed(
                screenLocked: screenLocked,
                loginSurfaceFrontmost: true,
                screensaverActive: true,
                screensAsleep: true,
                sessionOnConsole: false,
                keyPressedSincePause: true
            )
        }
        var policy = FocusSessionPausePolicy()
        policy.adoptStartupProbe(screensAsleep: true, sessionOnConsole: false)
        policy.apply(.screensaverStarted)
        policy.apply(readingsStillInactive(screenLocked: false))
        XCTAssertFalse(policy.isPaused)

        // The keys pressed on the lock screen are the password.
        policy.apply(readingsStillInactive(screenLocked: true))
        XCTAssertEqual(policy.reason, "Screen is locked.")

        // Nor may typing undo a lock notification the session cannot confirm.
        policy.apply(readingsStillInactive(screenLocked: nil))
        XCTAssertEqual(policy.reason, "Screen is locked.")
    }

    func test_observedLoginSurfacePausesAndClears() {
        var policy = FocusSessionPausePolicy()
        policy.apply(.observed(screenLocked: false, loginSurfaceFrontmost: true))
        XCTAssertTrue(policy.isPaused)
        XCTAssertEqual(policy.reason, "Login window is focused.")

        policy.apply(.observed(screenLocked: false, loginSurfaceFrontmost: false))
        XCTAssertFalse(policy.isPaused)
    }

    private func reason(after event: FocusSessionPausePolicy.Event) -> String? {
        var policy = FocusSessionPausePolicy()
        policy.apply(event)
        return policy.reason
    }
}
