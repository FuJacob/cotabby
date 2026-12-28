import AppKit
import ApplicationServices
import Foundation

/// Watches session, lock, screensaver, and display-sleep notifications and publishes a
/// `FocusSessionPausePolicy` so `FocusTracker` can stop Accessibility polling until the user
/// is back at an unlocked session.
///
/// Notifications can be missed (the process launched already locked, or a distributed
/// notification was dropped), so a live `CGSession` / frontmost-app probe runs at start and
/// on a short timer while paused. The tracker never has to discover `loginwindow` via a
/// 500ms AX walk to realize it should have stopped.
@MainActor
final class FocusSessionPauseMonitor {
    /// How often to re-read lock state while paused, so a missed unlock cannot leave polling
    /// stopped indefinitely.
    static let recheckInterval: TimeInterval = 5

    /// macOS posts these distributed notifications in lowercase, and the names are case-sensitive.
    static let screensaverDidStartNotification = Notification.Name("com.apple.screensaver.didstart")
    static let screensaverDidStopNotification = Notification.Name("com.apple.screensaver.didstop")

    /// Deadlines in seconds, measured from an unlock-like notification, for the quick re-reads
    /// that cover a lagging session dictionary. The 5s watchdog remains the backstop.
    static let settleRecheckDelays: [TimeInterval] = [0.3, 1, 2]

    /// Sleep intervals that land probes at `delays` measured from the start, not stacked delays.
    /// `[0.3, 1, 2]` becomes `[0.3, 0.7, 1]`.
    static func settleSleepIntervals(from delays: [TimeInterval] = settleRecheckDelays) -> [TimeInterval] {
        var previous: TimeInterval = 0
        return delays.map { deadline in
            let interval = max(0, deadline - previous)
            previous = deadline
            return interval
        }
    }

    private(set) var policy = FocusSessionPausePolicy()
    var onChange: ((FocusSessionPausePolicy) -> Void)?

    private var observers: [NSObjectProtocol] = []
    private var recheckTimer: Timer?
    private var settleTask: Task<Void, Never>?
    private var isStarted = false
    private let sessionInfo: () -> [String: Any]?
    private let frontmostIdentity: () -> (bundle: String?, name: String?)
    private let displayIsAsleep: () -> Bool?
    private let screensaverEngineRunning: () -> Bool?
    private let secondsSinceKeyPress: () -> TimeInterval
    private let uptime: () -> TimeInterval
    /// When the current pause began, on the `uptime` clock; `nil` while polling is allowed. Only a
    /// key pressed after this counts as someone typing, so the shortcut that locked the screen or
    /// put the displays to sleep does not end the pause it caused.
    private var pausedSince: TimeInterval?

    init(
        sessionInfo: @escaping () -> [String: Any]? = {
            CGSessionCopyCurrentDictionary() as? [String: Any]
        },
        frontmostIdentity: @escaping () -> (bundle: String?, name: String?) = {
            let app = NSWorkspace.shared.frontmostApplication
            return (app?.bundleIdentifier, app?.localizedName)
        },
        displayIsAsleep: @escaping () -> Bool? = {
            CGDisplayIsAsleep(CGMainDisplayID()) != 0
        },
        screensaverEngineRunning: @escaping () -> Bool? = {
            LoginSessionSurface.isScreensaverEngineRunning()
        },
        // The combined state covers this login session only, including keys that arrive through
        // Screen Sharing. It reports the age of the last press, never which key it was.
        secondsSinceKeyPress: @escaping () -> TimeInterval = {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        },
        uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.sessionInfo = sessionInfo
        self.frontmostIdentity = frontmostIdentity
        self.displayIsAsleep = displayIsAsleep
        self.screensaverEngineRunning = screensaverEngineRunning
        self.secondsSinceKeyPress = secondsSinceKeyPress
        self.uptime = uptime
    }

    deinit {
        // Observers and the timer are registered on the main run loop; `stop()` is also
        // invoked from `FocusTracker.stop()`, but deinit must still clean up if the tracker
        // is released without an explicit stop.
        for observer in observers {
            DistributedNotificationCenter.default().removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        recheckTimer?.invalidate()
        settleTask?.cancel()
    }

    /// Starts observing and immediately reconciles against the live session so a process that
    /// launches into an already-locked screen begins paused.
    ///
    /// A second `start()` without `stop()` keeps the current policy and observers. Resetting
    /// here would drop notification-only flags such as display sleep, which the live probe
    /// cannot restore.
    ///
    /// The first start also adopts a display that is already asleep or a session that is
    /// already off console. Those notifications fired before this process was listening, and
    /// later refreshes only ever clear the two flags.
    func start() {
        if isStarted {
            refreshObservedState()
            return
        }
        policy = FocusSessionPausePolicy()
        registerObservers()
        refreshObservedState()
        policy.adoptStartupProbe(
            screensAsleep: displayIsAsleep(),
            sessionOnConsole: ScreenSessionProbe.isOnConsole(in: sessionInfo())
        )
        armOrCancelRecheck()
        isStarted = true
    }

    func stop() {
        for observer in observers {
            DistributedNotificationCenter.default().removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        observers = []
        recheckTimer?.invalidate()
        recheckTimer = nil
        settleTask?.cancel()
        settleTask = nil
        pausedSince = nil
        isStarted = false
    }

    /// Updates the login-surface flag from an already-resolved application (the process that
    /// owns the focused element). Used as a safety net when the tracker sees `loginwindow`
    /// even if a lock notification was missed.
    func noteLoginSurfaceFrontmost(_ presented: Bool) {
        apply(.observed(screenLocked: nil, loginSurfaceFrontmost: presented))
    }

    /// Safety net for a focused element owned by the login window or the screensaver engine
    /// when the matching notification was missed. Each surface sets its own flag, so a
    /// screensaver capture reports "Screensaver is running." rather than the login window.
    /// The screensaver flag is set directly: the engine often is not
    /// `NSWorkspace.frontmostApplication`, so a frontmost-app read cannot confirm it.
    func noteSkippedFocusSurface(bundleIdentifier: String?, applicationName: String?) {
        // This is only called for a surface shouldSkipFocusCapture already rejected.
        // Anything other than the login window is a screensaver host, including
        // legacyScreenSaver and WallpaperAgent on macOS 14+.
        if LoginSessionSurface.isLoginWindow(
            bundleIdentifier: bundleIdentifier,
            applicationName: applicationName
        ) {
            noteLoginSurfaceFrontmost(true)
            return
        }
        apply(.observed(screenLocked: nil, loginSurfaceFrontmost: false, screensaverActive: true))
    }

    /// Re-reads the current lock flag, frontmost app, and screensaver engine, then publishes
    /// if the pause decision changed. Called at start, from the while-paused watchdog, and as
    /// a safety net when the tracker notices `loginwindow` itself.
    func refreshObservedState() {
        apply(currentObservedEvent())
    }

    /// Another app came to the front. The login window also owns dialogs in an unlocked session, such
    /// as Force Quit, and closing one posts no unlock notification: without this, suggestions would
    /// stay off until the next watchdog tick. The live read runs only while paused, so ordinary app
    /// switches cost nothing. Internal so tests can call it without posting to the shared center.
    func frontmostApplicationChanged() {
        guard policy.isPaused else {
            return
        }
        refreshObservedState()
    }

    /// Session and display notifications. Internal so tests can drive the same path without
    /// posting real distributed notifications.
    func handle(_ event: FocusSessionPausePolicy.Event) {
        switch event {
        case .screenUnlocked, .screensaverStopped, .sessionBecameActive, .screensWoke:
            // Unlock, wake, and session-active can land on the lock screen (password after
            // sleep). Apply the notification and a live probe before publishing, so a
            // resume capture cannot run before the lock key is re-read. A probe is not
            // consulted on the way *into* a pause, so a lagging dictionary cannot undo a
            // lock notification in the same turn.
            let previous = policy
            policy.apply(event)
            policy.apply(currentObservedEvent())
            armOrCancelRecheck()
            publishIfChanged(from: previous)
            scheduleSettleRecheckIfPaused()
        case .screenLocked, .screensaverStarted, .sessionResigned, .screensSlept, .observed:
            apply(event)
            refreshLoginSurfaceOnly()
        }
    }

    private func apply(_ event: FocusSessionPausePolicy.Event) {
        let previous = policy
        policy.apply(event)
        armOrCancelRecheck()
        publishIfChanged(from: previous)
    }

    private func publishIfChanged(from previous: FocusSessionPausePolicy) {
        if previous.isPaused != policy.isPaused || previous.reason != policy.reason {
            onChange?(policy)
        }
    }

    private func currentObservedEvent() -> FocusSessionPausePolicy.Event {
        let identity = frontmostIdentity()
        let session = sessionInfo()
        return .observed(
            screenLocked: ScreenSessionProbe.isScreenLocked(in: session),
            loginSurfaceFrontmost: LoginSessionSurface.isLoginWindow(
                bundleIdentifier: identity.bundle,
                applicationName: identity.name
            ),
            screensaverActive: observedScreensaverActive(frontmost: identity),
            screensAsleep: displayIsAsleep(),
            sessionOnConsole: ScreenSessionProbe.isOnConsole(in: session),
            keyPressedSincePause: keyPressedSincePause()
        )
    }

    private func keyPressedSincePause() -> Bool {
        guard let pausedSince else {
            return false
        }
        return secondsSinceKeyPress() < uptime() - pausedSince
    }

    /// Whether the screensaver is running, independent of which app is frontmost.
    ///
    /// The screensaver can cover the desktop while the app underneath stays
    /// `NSWorkspace.frontmostApplication`, so "frontmost is not the engine" is not evidence
    /// that the screensaver stopped. The engine process is: it exists while the screensaver
    /// runs and exits when it stops. A frontmost engine still counts as running. `nil` when
    /// neither source can tell, which leaves the notification-driven flag alone.
    private func observedScreensaverActive(frontmost: (bundle: String?, name: String?)) -> Bool? {
        if LoginSessionSurface.isScreensaverEngine(
            bundleIdentifier: frontmost.bundle,
            applicationName: frontmost.name
        ) {
            return true
        }
        return screensaverEngineRunning()
    }

    /// Frontmost-app identity is cheap and reliable; keep the login-surface flag current
    /// even while other pause flags stay notification-driven.
    private func refreshLoginSurfaceOnly() {
        let identity = frontmostIdentity()
        apply(
            .observed(
                screenLocked: nil,
                loginSurfaceFrontmost: LoginSessionSurface.isLoginWindow(
                    bundleIdentifier: identity.bundle,
                    applicationName: identity.name
                )
            )
        )
    }

    /// The session dictionary and frontmost app can lag the unlock notification by a few
    /// milliseconds (loginwindow is still frontmost and the lock flag is still set when the
    /// notification lands). Re-read once shortly after, instead of waiting for the slower
    /// watchdog, so typing right after unlock is not ignored.
    private func scheduleSettleRecheckIfPaused() {
        settleTask?.cancel()
        settleTask = nil
        guard policy.isPaused else {
            return
        }
        settleTask = Task { @MainActor [weak self] in
            for delay in Self.settleSleepIntervals() {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled, let self else {
                    return
                }
                self.refreshObservedState()
                if !self.policy.isPaused {
                    return
                }
            }
        }
    }

    private func armOrCancelRecheck() {
        recheckTimer?.invalidate()
        recheckTimer = nil
        guard policy.isPaused else {
            pausedSince = nil
            return
        }
        if pausedSince == nil {
            pausedSince = uptime()
        }

        let timer = Timer(timeInterval: Self.recheckInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                // stop() cannot cancel a task already enqueued by the timer; do not let it
                // re-arm the watchdog on a stopped monitor.
                guard let self, self.isStarted else {
                    return
                }
                self.refreshObservedState()
            }
        }
        recheckTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func registerObservers() {
        let distributed = DistributedNotificationCenter.default()
        let workspace = NSWorkspace.shared.notificationCenter

        func observe(
            _ center: NotificationCenter,
            name: Notification.Name,
            event: FocusSessionPausePolicy.Event
        ) {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handle(event)
                }
            }
            observers.append(token)
        }

        observe(distributed, name: Notification.Name("com.apple.screenIsLocked"), event: .screenLocked)
        observe(distributed, name: Notification.Name("com.apple.screenIsUnlocked"), event: .screenUnlocked)
        // Distributed notification names are case-sensitive, and macOS posts these in lowercase.
        observe(distributed, name: Self.screensaverDidStartNotification, event: .screensaverStarted)
        observe(distributed, name: Self.screensaverDidStopNotification, event: .screensaverStopped)
        observe(workspace, name: NSWorkspace.sessionDidResignActiveNotification, event: .sessionResigned)
        observe(workspace, name: NSWorkspace.sessionDidBecomeActiveNotification, event: .sessionBecameActive)
        observe(workspace, name: NSWorkspace.screensDidSleepNotification, event: .screensSlept)
        observe(workspace, name: NSWorkspace.screensDidWakeNotification, event: .screensWoke)
        // A machine wake can land on the lock screen; handle it like a display wake so
        // the follow-up probe can keep polling paused when the password UI is up.
        observe(workspace, name: NSWorkspace.didWakeNotification, event: .screensWoke)

        observers.append(workspace.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.frontmostApplicationChanged()
            }
        })
    }
}
