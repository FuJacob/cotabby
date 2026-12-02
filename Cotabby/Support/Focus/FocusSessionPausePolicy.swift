import Foundation

/// Pure bookkeeping for when focus polling should stop walking the Accessibility tree.
///
/// The lock screen, screensaver, a resigned Fast User Switching session, and sleeping displays
/// all leave `loginwindow` (or nothing useful) focused. Polling them just burns AX traffic and
/// floods the debug log with "Missing text value" for an `AXApplication` that will never be a
/// text field. Transitions live here so they can be unit-tested without posting notifications
/// or talking to a live session.
struct FocusSessionPausePolicy: Equatable {
    var isScreenLocked = false
    var isLoginSurfaceFrontmost = false
    var isScreensaverActive = false
    var isSessionResigned = false
    var areScreensAsleep = false

    /// True when the poll loop should not capture a snapshot.
    var isPaused: Bool {
        isScreenLocked
            || isLoginSurfaceFrontmost
            || isScreensaverActive
            || isSessionResigned
            || areScreensAsleep
    }

    /// Short reason for the blocked snapshot and the one-line pause log. `nil` when not paused.
    var reason: String? {
        if isScreenLocked { return "Screen is locked." }
        if isLoginSurfaceFrontmost { return "Login window is focused." }
        if isScreensaverActive { return "Screensaver is running." }
        if isSessionResigned { return "Login session is inactive." }
        if areScreensAsleep { return "Displays are asleep." }
        return nil
    }

    /// A session-lifetime event that can flip one of the pause flags.
    enum Event: Equatable {
        case screenLocked
        case screenUnlocked
        case screensaverStarted
        case screensaverStopped
        case sessionResigned
        case sessionBecameActive
        case screensSlept
        case screensWoke
        /// A live read of the current session. `screenLocked` and `screensaverActive` are `nil`
        /// when the probe cannot tell, so a notification-driven flag is not overwritten with a
        /// guess. A missing lock key in a real snapshot is `false`, not `nil`.
        case observed(screenLocked: Bool?, loginSurfaceFrontmost: Bool, screensaverActive: Bool? = nil)
    }

    mutating func apply(_ event: Event) {
        switch event {
        case .screenLocked:
            isScreenLocked = true
        case .screenUnlocked:
            isScreenLocked = false
        case .screensaverStarted:
            isScreensaverActive = true
        case .screensaverStopped:
            isScreensaverActive = false
        case .sessionResigned:
            isSessionResigned = true
        case .sessionBecameActive:
            isSessionResigned = false
        case .screensSlept:
            areScreensAsleep = true
        case .screensWoke:
            areScreensAsleep = false
        case .observed(let screenLocked, let loginSurfaceFrontmost, let screensaverActive):
            applyObserved(
                screenLocked: screenLocked,
                loginSurfaceFrontmost: loginSurfaceFrontmost,
                screensaverActive: screensaverActive
            )
        }
    }

    private mutating func applyObserved(
        screenLocked: Bool?,
        loginSurfaceFrontmost: Bool,
        screensaverActive: Bool?
    ) {
        if let screenLocked {
            isScreenLocked = screenLocked
        }
        isLoginSurfaceFrontmost = loginSurfaceFrontmost
        if let screensaverActive {
            isScreensaverActive = screensaverActive
        }
    }
}
