import AppKit
import Foundation
import Logging

/// File overview:
/// Polls the Accessibility tree on a fixed timer and publishes the latest `FocusSnapshot`.
///
/// Polling is intentionally the only focus-change source. AXObserver delivery is inconsistent in
/// several host apps, and a hybrid push/poll design creates ordering ambiguity. A single polling
/// loop gives Cotabby predictable eventual consistency: every tick re-reads the current frontmost
/// focused element and repairs stale state within one poll interval.
@MainActor
final class FocusTracker {
    var onSnapshotChange: ((FocusSnapshot) -> Void)?
    var onPoll: ((FocusPollingEvent) -> Void)?

    private(set) var snapshot: FocusSnapshot = .inactive {
        didSet {
            onSnapshotChange?(snapshot)
        }
    }

    private var pollInterval: TimeInterval = 0.08
    private let permissionProvider: @MainActor () -> Bool
    private let ignoredBundleIdentifier: String?
    /// AX identifier of the one element inside Cotabby's own UI that is allowed to be captured: the
    /// Context pane's live-preview field. `nil` (the default) keeps the strict "never complete in our
    /// own process" rule with no exception. Keyed on AX identity rather than bundle so every other
    /// element in Cotabby's windows stays blocked.
    private let selfCaptureAllowedElementIdentifier: String?
    /// Returns true when the focused app's bundle should NOT have its AX tree deep-walked. The
    /// gate runs after the cheap system-wide focused-element query but before the expensive
    /// candidate-elements walk in `FocusSnapshotResolver`. macOS popovers (Calendar's event-detail
    /// popover, in particular) self-dismiss when AX attribute enumeration runs against them, so
    /// disabling Cotabby globally or for a specific app must actually stop the walk, not just
    /// stop generating suggestions on top of it (#476).
    private let isCaptureSuppressedForBundle: @MainActor (String?) -> Bool
    private let snapshotResolver: FocusSnapshotResolver

    /// The running poll timer and the interval it was created with; nil while polling is stopped.
    /// The interval is kept so idle-backoff transitions can re-arm the timer only when the effective
    /// interval actually changes (no per-keystroke timer churn while active).
    private var polling: (timer: Timer, interval: TimeInterval)?
    private var pollSequence = 0
    private var focusChangeSequence: UInt64 = 0
    private var lastFocusedInputSignature: FocusedInputPollingSignature?

    // Idle backoff. When consecutive captures stop producing changes, the timer runs the expensive
    // AX snapshot walk on a progressively longer stride instead of every tick — the primary fix for
    // #280, where an 80ms poll kept walking Chrome's Accessibility tree ~12.5x/second (and failing)
    // even with no focus change and the user's hands off the keyboard. The transitions live in the
    // pure `FocusPollBackoff` so they can be unit-tested without a live timer.
    private var backoff = FocusPollBackoff()
    /// Pauses the poll loop while the screen is locked, the screensaver is running, the
    /// login session is resigned, or the displays are asleep. Owned here so start/stop of
    /// polling also start/stop the session observers.
    private let sessionPauseMonitor = FocusSessionPauseMonitor()

    // Cached element resolved via cursor hit-testing for Chromium OOPIF editors (e.g. Gmail
    // compose) that the system-wide focused-element query cannot see. Re-validated each tick via
    // AXFocused and dropped the instant it loses focus or the frontmost app changes, so it never
    // masks a real focus change. Paired with `lastChromeProbeSignature` to keep the diagnostic log
    // to one line per focus-resolution change.
    private var chromiumHitTestCache: (element: AXUIElement, pid: pid_t)?
    private var lastChromeProbeSignature: String?

    /// Codex's native shell can hide its focused web composer from AXFocusedUIElement.
    /// The tracker owns this incremental search; small slices avoid blocking typing, and a
    /// cached field is reused only while AX still marks it focused in the current window.
    private var codexSearch = CodexFocusSearch<AXUIElement>()
    /// The Accessibility reads behind that search. The role is read before focus so a non-editable
    /// node costs one round trip, not two.
    private static let codexSearchHost = CodexFocusSearch<AXUIElement>.Host(
        isSameNode: { CFEqual($0, $1) },
        isFocused: { AXHelper.isFocused($0) },
        isFocusedEditableField: { node in
            let role = AXHelper.stringValue(for: kAXRoleAttribute as CFString, on: node) ?? ""
            return AXHelper.isKnownEditableRole(role) && AXHelper.isFocused(node)
        },
        children: { AXHelper.childElements(of: $0) }
    )

    // Last bundle identifier we logged as suppressed. Used to emit one log line per
    // suppression transition instead of one per 50-80ms poll tick.
    private var lastSuppressedBundleIdentifier: String?

    // Wakes Chromium/Electron web-accessibility trees so their web text becomes readable. Priming
    // is what turns a Chrome renderer from "AX-unaware" (omnibox-only) into a tree the focus
    // queries and hit-test fallback can actually resolve.
    private let chromiumAccessibilityEnabler: ChromiumAccessibilityEnabler

    init(
        permissionProvider: @escaping @MainActor () -> Bool,
        ignoredBundleIdentifier: String?,
        selfCaptureAllowedElementIdentifier: String? = nil,
        isCaptureSuppressedForBundle: @escaping @MainActor (String?) -> Bool = { _ in false },
        terminalCaretProvider: (any TerminalCaretProviding)? = nil
    ) {
        self.permissionProvider = permissionProvider
        self.ignoredBundleIdentifier = ignoredBundleIdentifier
        self.selfCaptureAllowedElementIdentifier = selfCaptureAllowedElementIdentifier
        self.isCaptureSuppressedForBundle = isCaptureSuppressedForBundle
        // Built here rather than as a property default so the resolver can be handed the
        // terminal caret provider, which only the composition root owns.
        self.snapshotResolver = FocusSnapshotResolver(terminalCaretProvider: terminalCaretProvider)
        chromiumAccessibilityEnabler = ChromiumAccessibilityEnabler(isCotabbyOff: isCaptureSuppressedForBundle)
    }

    /// Starts periodic AX polling and immediately captures an initial snapshot.
    func start() {
        startSessionPauseMonitoring()
        if sessionPauseMonitor.policy.isPaused {
            pausePollingForInactiveSession()
            return
        }

        guard polling == nil else {
            refreshNow()
            return
        }

        CotabbyLogger.focus.info("Focus polling started at \(Int(self.pollInterval * 1000))ms interval")
        // Capture once immediately (this also resets idle backoff), then arm the timer at the
        // resulting effective interval.
        refreshNow()
        scheduleTimer()
    }

    /// Stops polling while leaving the most recent snapshot available to callers.
    func stop() {
        CotabbyLogger.focus.info("Focus polling stopped")
        polling?.timer.invalidate()
        polling = nil
        sessionPauseMonitor.onChange = nil
        sessionPauseMonitor.stop()
    }

    /// The interval the poll timer should currently run at: the base interval stretched by idle
    /// backoff. While the user is active the stride is 1, so this is just `pollInterval`.
    private func effectiveInterval() -> TimeInterval {
        pollInterval * Double(backoff.captureStride)
    }

    /// Creates (or replaces) the poll timer at the current effective interval. Each fire performs
    /// exactly one capture, so an idle machine wakes the main thread every `base * stride` instead of
    /// every base tick. The capture cadence is identical to the previous tick-skipping design; only
    /// the no-op wakeups are removed.
    private func scheduleTimer() {
        polling?.timer.invalidate()
        polling = nil
        // A resume (or startup) capture can re-pause synchronously if it finds loginwindow.
        // Do not arm a timer that would keep waking the main thread while paused.
        guard !sessionPauseMonitor.policy.isPaused else {
            return
        }
        let interval = effectiveInterval()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleTimerTick()
            }
        }
        polling = (timer, interval)
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Re-arms the timer only when idle backoff has moved it to a new effective interval. During
    /// active use the stride stays at 1, so this is a no-op and avoids per-keystroke timer churn.
    private func rescheduleTimerIfIntervalChanged() {
        guard let polling, effectiveInterval() != polling.interval else {
            return
        }
        scheduleTimer()
    }

    /// Restarts the polling timer with a new interval. No-op if the interval hasn't changed.
    func updatePollInterval(_ interval: TimeInterval) {
        guard interval != pollInterval else {
            return
        }

        CotabbyLogger.focus.info("Focus poll interval changed to \(Int(interval * 1000))ms")
        pollInterval = interval

        // Only restart if a timer is already running.
        guard polling != nil else {
            return
        }

        stop()
        start()
    }

    /// Performs a synchronous snapshot capture outside the normal polling cadence.
    ///
    /// Other subsystems still call this after input or acceptance events because they know a read is
    /// useful immediately. The implementation is still polling-style: no event is trusted as state;
    /// it only triggers another full AX read. An explicit refresh also resets idle backoff, since it
    /// signals real activity and the poll loop should return to its responsive cadence.
    func refreshNow() {
        if sessionPauseMonitor.policy.isPaused {
            // Keystrokes should not occur on the lock screen, but other subsystems can still
            // request a refresh. Do not walk AX (the password field lives in loginwindow).
            sessionPauseMonitor.refreshObservedState()
            if sessionPauseMonitor.policy.isPaused {
                publishPausedSessionSnapshot()
                return
            }
        }

        backoff.reset()
        performCaptureAndPublish()
        rescheduleTimerIfIntervalChanged()
    }

    /// Drops resolver caches whose contents Cotabby just made stale by mutating the focused field
    /// itself (the static-run walk after a synthetic insert). The next capture pays fresh walks.
    func invalidateTransientCaretCaches() {
        snapshotResolver.invalidateStaticRunWalkCache()
    }

    /// Timer entry point: capture once, fold the result into idle backoff, then re-arm the timer at
    /// the backoff-derived interval.
    ///
    /// While captures keep producing changes (typing, focus churn) the stride stays at 1 and the
    /// timer stays at the base interval. Once captures stop changing, the stride grows and the timer
    /// is re-armed to a longer interval, so an idle machine stops waking ~12.5x/second only to skip
    /// the walk it would not run anyway. That wasteful wake was the dominant idle cost in #280.
    private func handleTimerTick() {
        backoff.recordCapture(didChange: performCaptureAndPublish())
        rescheduleTimerIfIntervalChanged()
    }

    /// Uptime stamp of the most recent completed capture (timer tick or explicit refresh).
    /// Backs `millisecondsSinceLastCapture` so pipeline consumers can skip a synchronous AX walk
    /// when another caller just performed one. Uses uptime (monotonic) so wall-clock adjustments
    /// cannot fake freshness.
    private var lastCaptureUptimeNanoseconds: UInt64?

    /// Age of the last capture in milliseconds, or `nil` before the first capture.
    var millisecondsSinceLastCapture: Int? {
        guard let lastCaptureUptimeNanoseconds else {
            return nil
        }

        let elapsed = DispatchTime.now().uptimeNanoseconds &- lastCaptureUptimeNanoseconds
        return Int(elapsed / 1_000_000)
    }

    /// Captures the current snapshot, publishes any change, and reports whether anything changed.
    /// Returns `true` when the published snapshot or the focused-input identity changed; idle
    /// backoff uses this to decide whether to stay fast or stretch the poll stride.
    @discardableResult
    private func performCaptureAndPublish() -> Bool {
        pollSequence += 1
        let capture = captureSnapshot()
        lastCaptureUptimeNanoseconds = DispatchTime.now().uptimeNanoseconds

        let snapshotChanged = capture.snapshot != snapshot
        if snapshotChanged {
            snapshot = capture.snapshot
        }

        onPoll?(
            FocusPollingEvent(
                sequence: pollSequence,
                focusChangeSequence: focusChangeSequence,
                didChangeFocusedInput: capture.didChangeFocusedInput,
                applicationName: capture.snapshot.applicationName,
                capabilitySummary: capture.snapshot.capability.shortLabel
            )
        )

        return snapshotChanged || capture.didChangeFocusedInput
    }

    /// A system alert or banner can own the system-wide focused element while the user types into
    /// the frontmost app (see `SystemUIFocusShadowPolicy`). Ask the frontmost app for its own focused
    /// element in that case so autocomplete does not vanish for the alert's lifetime; when that
    /// query fails, the system-wide answer stands as before (and `application` stays nil so the
    /// owner is resolved from the element, exactly as for any other system-focused element).
    private func resolvingSystemUIShadow(
        _ systemFocused: AXUIElement
    ) -> (element: AXUIElement, application: NSRunningApplication?) {
        guard let frontmost = NSWorkspace.shared.frontmostApplication,
              SystemUIFocusShadowPolicy.shouldPreferFrontmostApplication(
                  owningBundleIdentifier: AXHelper.owningApplication(of: systemFocused)?.bundleIdentifier,
                  frontmostBundleIdentifier: frontmost.bundleIdentifier
              ),
              let appFocused = AXHelper.focusedElement(forApplicationPID: frontmost.processIdentifier)
        else {
            return (systemFocused, nil)
        }
        return (appFocused, frontmost)
    }

    /// Every consumer keyed on the focus session (visual context, prediction memory, the KV-cache
    /// prefix) restarts when a poll opens a new one, so name the fact that broke continuity.
    private func logNewFocusSession(_ nextSignature: FocusedInputPollingSignature, application: NSRunningApplication) {
        guard let lastFocusedInputSignature else { return }
        let facts = nextSignature.changedFacts(since: lastFocusedInputSignature)
        CotabbyLogger.focus.debug(
            "New focus session: app=\(application.localizedName ?? "?") changed=\(facts.joined(separator: ","))"
        )
    }

    /// Captures the current frontmost application's focused element and reduces it into a snapshot.
    private func captureSnapshot() -> FocusCaptureResult {
        guard permissionProvider() else {
            return inactiveCapture(
                applicationName: "\(AccessibilitySettingsPane.current.title) permission missing",
                bundleIdentifier: nil,
                capability: .blocked("\(AccessibilitySettingsPane.current.title) permission is required.")
            )
        }

        if sessionPauseMonitor.policy.isPaused {
            return pausedSessionCapture()
        }

        // Prime the frontmost app's web-AX tree before reading focus, so a Chromium/Electron
        // renderer is awake within a few seconds. No-op for any other app; the enabler bounds how
        // often a Chromium or Electron one is written to.
        if let frontmost = NSWorkspace.shared.frontmostApplication {
            chromiumAccessibilityEnabler.primeIfNeeded(application: frontmost)
        }

        let systemFocused = AXHelper.focusedElement()
        guard let resolved = resolveFocusedElement(systemFocused: systemFocused) else {
            return captureWithoutFocusedElement()
        }
        let focusedElement = resolved.element
        let preresolvedApplication = resolved.application

        // Identity must come from the app that owns the focused element, not from
        // `frontmostApplication`. Accessory apps with non-activating panels (Raycast, Spotlight,
        // Alfred) leave the previous app frontmost while owning the focused field, so trusting
        // frontmost there would attribute typing to the wrong app and defeat per-app disabling.
        // For a hit-test fallback we attribute to the frontmost browser (`preresolvedApplication`).
        // The fallback only adopts an element the frontmost app owns, but for a Chromium app shim the
        // element's pid can be the host browser's, and the shim is the app the user sees and configures.
        guard let application = preresolvedApplication
            ?? AXHelper.owningApplication(of: focusedElement)
            ?? NSWorkspace.shared.frontmostApplication else {
            return inactiveCapture(
                applicationName: "No active application",
                bundleIdentifier: nil,
                capability: .unsupported("No active application.")
            )
        }

        if let unread = captureWithoutReadingSystemSurface(ownedBy: application) {
            return unread
        }

        // Cotabby never completes inside its own UI, with one sanctioned exception: the Context pane's
        // live-preview field, tagged with a known AX identifier so the user can exercise the real
        // pipeline against their settings. Every other element in Cotabby's own windows (search field,
        // Extended Context editor, menus) stays blocked, so this cannot leak completions into Settings.
        // The identifier AX read is an autoclosure, so it runs only when Cotabby itself is focused.
        if !SelfCaptureGate.allowsCapture(
            focusedBundleIdentifier: application.bundleIdentifier,
            ignoredBundleIdentifier: ignoredBundleIdentifier,
            focusedElementIdentifier: AXHelper.accessibilityIdentifier(of: focusedElement),
            sanctionedElementIdentifier: selfCaptureAllowedElementIdentifier
        ) {
            return inactiveCapture(
                applicationName: application.localizedName ?? "Cotabby",
                bundleIdentifier: application.bundleIdentifier,
                capability: .blocked("Cotabby is focused.")
            )
        }

        // Bail before any AX deep-walk when Cotabby is disabled for the focused app. Stops
        // `FocusSnapshotResolver.resolveSnapshot` from enumerating attributes on transient popover
        // windows (Calendar's event-detail popover dismisses itself when its AX tree is read out
        // from underneath it — #476). The cheap `AXHelper.focusedElement()` query above is fine to
        // run; only the candidate-elements walk hits the popover.
        if isCaptureSuppressedForBundle(application.bundleIdentifier) {
            noteCaptureSuppressed(for: application)
            return inactiveCapture(
                applicationName: application.localizedName ?? "?",
                bundleIdentifier: application.bundleIdentifier,
                capability: .blocked("Cotabby is disabled for this app.")
            )
        }
        noteCaptureResumedIfNeeded()

        let resolveStart = ContinuousClock.now
        let firstPassSnapshot = snapshotResolver.resolveSnapshot(
            focusedElement: focusedElement,
            application: application,
            focusChangeSequence: focusChangeSequence
        )
        logResolveTiming(
            since: resolveStart,
            application: application,
            snapshot: firstPassSnapshot
        )

        guard let context = firstPassSnapshot.context else {
            return FocusCaptureResult(
                snapshot: firstPassSnapshot,
                didChangeFocusedInput: clearFocusedInputSignatureIfNeeded()
            )
        }

        let nextSignature = FocusedInputPollingSignature(context: context)
        if let lastFocusedInputSignature, nextSignature.continuesField(of: lastFocusedInputSignature) {
            // Same field, possibly resized in place. Track its latest frame so later growth is
            // compared with the current edges, without opening a new writing session. A surface
            // fact this poll failed to read (a title or URL query that hit the AX timeout while the
            // host was busy, or a placeholder hidden by typed text) keeps its last known value, so a later genuinely different value is
            // still recognized as navigation rather than compared against a blank.
            self.lastFocusedInputSignature = nextSignature.carryingKnownSurfaceFacts(from: lastFocusedInputSignature)
            return FocusCaptureResult(snapshot: firstPassSnapshot, didChangeFocusedInput: false)
        }

        logNewFocusSession(nextSignature, application: application)
        lastFocusedInputSignature = nextSignature
        focusChangeSequence += 1

        let finalSnapshot = snapshotResolver.resolveSnapshot(
            focusedElement: focusedElement,
            application: application,
            focusChangeSequence: focusChangeSequence
        )
        return FocusCaptureResult(snapshot: finalSnapshot, didChangeFocusedInput: true)
    }

    /// The capture for a macOS surface whose fields must not be read, or nil for any other app.
    private func captureWithoutReadingSystemSurface(ownedBy application: NSRunningApplication) -> FocusCaptureResult? {
        // The lock-screen process is never a text-input target, and we must not read the
        // password field. If session notifications missed the lock, this is the safety net:
        // flip the pause policy and return without resolving.
        if LoginSessionSurface.shouldSkipFocusCapture(
            bundleIdentifier: application.bundleIdentifier,
            applicationName: application.localizedName
        ) {
            sessionPauseMonitor.noteSkippedFocusSurface(
                bundleIdentifier: application.bundleIdentifier,
                applicationName: application.localizedName
            )
            return pausedSessionCapture()
        }

        return passwordDialogCapture(for: application)
    }

    /// The capture when nothing readable has focus. A password dialog that vends no focused element is
    /// still a password dialog, so it is reported as one rather than as a missing field.
    private func captureWithoutFocusedElement() -> FocusCaptureResult {
        let frontmost = NSWorkspace.shared.frontmostApplication
        if let frontmost, let dialog = passwordDialogCapture(for: frontmost) { return dialog }
        return inactiveCapture(
            applicationName: frontmost?.localizedName ?? "No active application",
            bundleIdentifier: frontmost?.bundleIdentifier,
            capability: .unsupported("No focused Accessibility element.")
        )
    }

    /// The capture for a macOS password dialog, or nil for any other app. The dialog comes and goes
    /// while the user keeps working, so nothing is paused: the next poll after it closes reads the
    /// field behind it as usual.
    private func passwordDialogCapture(for application: NSRunningApplication) -> FocusCaptureResult? {
        guard SystemAuthenticationDialogDetector.isAuthenticationDialog(
            bundleIdentifier: application.bundleIdentifier
        ) else { return nil }
        return inactiveCapture(
            applicationName: application.localizedName ?? "macOS",
            bundleIdentifier: application.bundleIdentifier,
            capability: .blocked(SystemAuthenticationDialogDetector.blockedReason)
        )
    }

    /// Picks the Accessibility element to snapshot: a Codex field, the system-wide focus (or the
    /// frontmost app's own focus when a system-UI shadow owns it), or the Chromium hit-test fallback.
    private func resolveFocusedElement(
        systemFocused: AXUIElement?
    ) -> (element: AXUIElement, application: NSRunningApplication?)? {
        if let codex = resolveCodexFocusedField(systemFocused: systemFocused) {
            return (codex.element, codex.application)
        }
        if let systemFocused {
            let resolved = resolvingSystemUIShadow(systemFocused)
            // System focus works here, so we are not in the OOPIF fallback mode; drop any stale
            // hit-test element so it can never shadow a real focus change.
            chromiumHitTestCache = nil
            return (resolved.element, resolved.application)
        }
        if let fallback = resolveChromiumFocusFallback() {
            return (fallback.element, fallback.application)
        }
        return nil
    }

    /// Final link in the focus-resolution chain for Chromium-family apps: when both the system-wide
    /// and app-scoped focused-element queries return nil (the OOPIF case, e.g. Gmail compose),
    /// hit-test at the cursor and climb to the nearest editable container. Runs only for
    /// Chromium/Electron and only after the cheaper queries fail, so the native and normal-Chrome
    /// paths never reach here. The resolved element is cached and re-validated each tick via
    /// AXFocused to avoid re-hit-testing on every poll while the field stays focused. A hit-test
    /// result owned by any other app is rejected (`HitTestOwnershipPolicy`).
    private func resolveChromiumFocusFallback() -> (element: AXUIElement, application: NSRunningApplication)? {
        guard let frontmost = NSWorkspace.shared.frontmostApplication,
            BrowserAppDetector.needsWebAccessibilityPriming(
                bundleIdentifier: frontmost.bundleIdentifier)
        else {
            chromiumHitTestCache = nil
            return nil
        }
        let pid = frontmost.processIdentifier

        // Reuse a still-focused cached hit-test element instead of re-hit-testing every tick.
        if let cache = chromiumHitTestCache, cache.pid == pid, AXHelper.isFocused(cache.element) {
            logChromeFocusProbe(source: "cache", application: frontmost)
            return (cache.element, frontmost)
        }
        chromiumHitTestCache = nil

        // App-scoped focused element: covers some web inputs the system-wide query misses.
        if let appFocused = AXHelper.focusedElement(forApplicationPID: pid) {
            logChromeFocusProbe(source: "app-scoped", application: frontmost)
            return (appFocused, frontmost)
        }

        // Cursor hit-test: the only query that crosses the OOPIF boundary. It is system-wide, so the
        // pointer can rest over another app's window; the result is attributed to `frontmost` below,
        // so a foreign element would be read under the browser's per-app settings. Check ownership
        // before `nearestEditable` so a foreign app's tree is never walked, and again after it,
        // because the climb follows AXParent and must not end outside the frontmost app either.
        if let hit = AXHelper.element(atCocoaPoint: NSEvent.mouseLocation) {
            guard frontmostOwns(hit, frontmost: frontmost) else {
                logChromeFocusProbe(source: "hit-test-foreign", application: frontmost)
                return nil
            }
            let editable = AXHelper.nearestEditable(from: hit)
            guard frontmostOwns(editable, frontmost: frontmost) else {
                logChromeFocusProbe(source: "hit-test-foreign", application: frontmost)
                return nil
            }
            chromiumHitTestCache = (editable, pid)
            logChromeFocusProbe(source: "hit-test", application: frontmost)
            return (editable, frontmost)
        }

        return nil
    }

    /// Whether a hit-test element belongs to the frontmost app (see `HitTestOwnershipPolicy`). The
    /// pid read is local; the bundle lookup runs only when the pids differ.
    private func frontmostOwns(_ element: AXUIElement, frontmost: NSRunningApplication) -> Bool {
        let elementPID = AXHelper.processIdentifier(of: element)
        return HitTestOwnershipPolicy.belongsToFrontmostApplication(
            elementPID: elementPID,
            elementBundleIdentifier: elementPID.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier },
            frontmostPID: frontmost.processIdentifier,
            frontmostBundleIdentifier: frontmost.bundleIdentifier
        )
    }

    /// Search only Codex's active window, accepting an explicitly focused editable node.
    /// This repairs its native-shell/web-content boundary without broadening browser heuristics
    /// or choosing an unfocused composer. The normal resolver still checks security, selection,
    /// geometry and stale-result identity before any generation or insertion can happen.
    private func resolveCodexFocusedField(systemFocused: AXUIElement?)
        -> (element: AXUIElement, application: NSRunningApplication)? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              BrowserAppDetector.isCodexDesktop(bundleIdentifier: app.bundleIdentifier),
              !isCaptureSuppressedForBundle(app.bundleIdentifier),
              systemFocused == nil || AXHelper.owningApplication(of: systemFocused!)?.processIdentifier == app.processIdentifier
        else {
            codexSearch.deactivate()
            return nil
        }
        // A failed window read says nothing about the search, so its progress is kept for the
        // next poll rather than restarted.
        guard let window = AXHelper.focusedWindow(forApplicationPID: app.processIdentifier) else { return nil }
        switch codexSearch.focusedField(in: window, host: Self.codexSearchHost) {
        case .reused(let field):
            return (field, app)
        case .found(let field):
            logChromeFocusProbe(source: "codex-focused-descendant", application: app)
            return (field, app)
        case nil:
            return nil
        }
    }

    /// Emits one `[Focus] CHROME-FOCUS-PROBE` line per focus-resolution change (deduplicated by
    /// app + source) so the diagnostic shows which query resolved focus without spamming the log.
    private func logChromeFocusProbe(source: String, application: NSRunningApplication) {
        guard CotabbyDebugOptions.isEnabled else { return }
        let signature = "\(application.processIdentifier):\(source)"
        guard signature != lastChromeProbeSignature else { return }
        lastChromeProbeSignature = signature
        CotabbyLogger.focus.debug(
            "CHROME-FOCUS-PROBE resolved via \(source) for \(application.localizedName ?? "?")")
    }

    /// Logs how long a single `resolveSnapshot` took on the main thread, with the caret source.
    /// Gated behind `-cotabby-debug`. This is the signal that distinguishes
    /// "keystrokes lag because the synchronous AX resolve is expensive" from other causes — a dump
    /// with consistently high `resolveMs` in a browser confirms the main-thread walk is the stall.
    private func logResolveTiming(
        since start: ContinuousClock.Instant,
        application: NSRunningApplication,
        snapshot: FocusSnapshot
    ) {
        guard CotabbyDebugOptions.isEnabled else {
            return
        }
        let millis = Double((ContinuousClock.now - start).components.attoseconds) / 1e15
        let source = snapshot.context?.caretSource ?? snapshot.capability.shortLabel
        let line = "Resolve timing: app=\(application.localizedName ?? "?") "
            + "resolveMs=\(String(format: "%.1f", millis)) caret=\(source)"
        CotabbyLogger.focus.debug("\(line)")
    }

    /// Emits one log line per suppression transition. The gate is consulted on every poll tick, so
    /// without dedupe this would write ~12-20 lines/second for as long as the user stays in the
    /// disabled app.
    private func noteCaptureSuppressed(for application: NSRunningApplication) {
        let bundleIdentifier = application.bundleIdentifier
        guard lastSuppressedBundleIdentifier != bundleIdentifier else {
            return
        }
        lastSuppressedBundleIdentifier = bundleIdentifier
        let name = application.localizedName ?? "?"
        let id = bundleIdentifier ?? "no bundle id"
        CotabbyLogger.focus.info("Focus capture suppressed for \(name) (\(id))")
    }

    private func noteCaptureResumedIfNeeded() {
        guard lastSuppressedBundleIdentifier != nil else {
            return
        }
        lastSuppressedBundleIdentifier = nil
        CotabbyLogger.focus.info("Focus capture resumed")
    }

    private func startSessionPauseMonitoring() {
        sessionPauseMonitor.onChange = { [weak self] policy in
            self?.handleSessionPausePolicyChange(policy)
        }
        sessionPauseMonitor.start()
    }

    private func handleSessionPausePolicyChange(_ policy: FocusSessionPausePolicy) {
        if policy.isPaused {
            pausePollingForInactiveSession()
        } else {
            resumePollingAfterInactiveSession()
        }
    }

    /// Invalidates the poll timer, publishes a blocked snapshot, and leaves the session
    /// monitor's watchdog to notice unlock. Logged once per transition because `onChange`
    /// already fires only when the pause decision changes.
    private func pausePollingForInactiveSession() {
        let reason = sessionPauseMonitor.policy.reason ?? "Session is inactive."
        if polling != nil {
            CotabbyLogger.focus.info("Focus polling paused: \(reason)")
        } else if snapshot.capability != .blocked(reason) {
            CotabbyLogger.focus.info("Focus polling started paused: \(reason)")
        }
        polling?.timer.invalidate()
        polling = nil
        publishPausedSessionSnapshot()
    }

    private func resumePollingAfterInactiveSession() {
        CotabbyLogger.focus.info("Focus polling resumed")
        backoff.reset()
        performCaptureAndPublish()
        if polling == nil {
            scheduleTimer()
        } else {
            rescheduleTimerIfIntervalChanged()
        }
    }

    private func publishPausedSessionSnapshot() {
        let capture = pausedSessionCapture()
        if capture.snapshot != snapshot {
            snapshot = capture.snapshot
        }
    }

    private func pausedSessionCapture() -> FocusCaptureResult {
        let frontmost = NSWorkspace.shared.frontmostApplication
        let reason = sessionPauseMonitor.policy.reason ?? "Session is inactive."
        return inactiveCapture(
            applicationName: frontmost?.localizedName ?? "Locked session",
            bundleIdentifier: frontmost?.bundleIdentifier,
            capability: .blocked(reason)
        )
    }

    private func inactiveCapture(
        applicationName: String,
        bundleIdentifier: String?,
        capability: FocusCapability
    ) -> FocusCaptureResult {
        FocusCaptureResult(
            snapshot: FocusSnapshot(
                applicationName: applicationName,
                bundleIdentifier: bundleIdentifier,
                capability: capability,
                context: nil
            ),
            didChangeFocusedInput: clearFocusedInputSignatureIfNeeded()
        )
    }

    /// Clears the last field signature when polling no longer finds a usable focused input.
    ///
    /// This matters for a later return to the same AX element. Leaving and re-entering a field is a
    /// new focus session for visual context even if the host app reuses the same AX object.
    private func clearFocusedInputSignatureIfNeeded() -> Bool {
        guard lastFocusedInputSignature != nil else {
            return false
        }

        lastFocusedInputSignature = nil
        focusChangeSequence += 1
        return true
    }
}

private struct FocusCaptureResult {
    let snapshot: FocusSnapshot
    let didChangeFocusedInput: Bool
}
