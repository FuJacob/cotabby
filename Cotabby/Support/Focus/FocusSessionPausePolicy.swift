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
        ///
        /// `screensAsleep` and `sessionOnConsole` can only recover a missed wake or
        /// session-active notification: an awake display clears `areScreensAsleep` and an
        /// on-console session clears `isSessionResigned`. They never set those flags, and an
        /// unlocked session says nothing about either.
        ///
        /// `keyPressedSincePause` says a key was pressed in this login session after the pause
        /// began. Unless the screen is locked, that ends the pause whatever the other readings say.
        case observed(
            screenLocked: Bool?,
            loginSurfaceFrontmost: Bool,
            screensaverActive: Bool? = nil,
            screensAsleep: Bool? = nil,
            sessionOnConsole: Bool? = nil,
            keyPressedSincePause: Bool = false
        )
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
        case .observed(
            let screenLocked,
            let loginSurfaceFrontmost,
            let screensaverActive,
            let screensAsleep,
            let sessionOnConsole,
            let keyPressedSincePause
        ):
            applyObserved(
                screenLocked: screenLocked,
                loginSurfaceFrontmost: loginSurfaceFrontmost,
                screensaverActive: screensaverActive,
                screensAsleep: screensAsleep,
                sessionOnConsole: sessionOnConsole
            )
            if keyPressedSincePause {
                resumeForTypingUser()
            }
        }
    }

    /// Someone typing in an unlocked session needs suggestions, so no other flag may outlast them.
    ///
    /// The other readings can be wrong for as long as the session lasts: a Screen Sharing login never
    /// owns the console, a Mac without a display can report its main display asleep for good, and a
    /// screensaver host can leave a window behind. A pause resting on one of those would never end.
    /// Resuming wrongly costs little, because the tracker still refuses to read an element owned by
    /// the login window or a screensaver and pauses again. The lock flag stays: its reading comes
    /// from the session itself, and the keys pressed there are the password.
    private mutating func resumeForTypingUser() {
        guard !isScreenLocked else {
            return
        }
        self = FocusSessionPausePolicy()
    }

    /// Adopts the live display and console state on the first start.
    ///
    /// Later refreshes are clear-only for these flags, so a launch that happens after the
    /// displays slept or the session left the console would otherwise never pause: the
    /// notifications that set the flags were posted before this process was listening.
    mutating func adoptStartupProbe(screensAsleep: Bool?, sessionOnConsole: Bool?) {
        if screensAsleep == true {
            areScreensAsleep = true
        }
        if sessionOnConsole == false {
            isSessionResigned = true
        }
    }

    private mutating func applyObserved(
        screenLocked: Bool?,
        loginSurfaceFrontmost: Bool,
        screensaverActive: Bool?,
        screensAsleep: Bool?,
        sessionOnConsole: Bool?
    ) {
        if let screenLocked {
            isScreenLocked = screenLocked
        }
        isLoginSurfaceFrontmost = loginSurfaceFrontmost
        if let screensaverActive {
            isScreensaverActive = screensaverActive
        }
        // Clear-only: a probe can recover a missed wake or session-active notification but never
        // sets these flags.
        if screensAsleep == false {
            areScreensAsleep = false
        }
        if sessionOnConsole == true {
            isSessionResigned = false
        }
    }
}
