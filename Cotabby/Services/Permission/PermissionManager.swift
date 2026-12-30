import AppKit
import ApplicationServices
import Combine
import CoreGraphics
import Logging

/// File overview:
/// Polls and exposes the two system permissions Cotabby depends on: Accessibility for reading
/// focus state and observing/intercepting keystrokes, and Screen Recording for screenshot context
/// that improves autocomplete relevance.
///
/// There is deliberately no Input Monitoring (`ListenEvent`) permission. An Accessibility-trusted
/// process may create both `.listenOnly` and `.defaultTap` keyboard event taps, so Input
/// Monitoring would only duplicate a grant the app already requires. `InputMonitor` gates every tap
/// on Accessibility instead; creating a listen-only tap *without* it would make macOS prompt for
/// Input Monitoring, which is why the gate must stay in place.
///
/// From macOS 27.3 the user can allow Cotabby to control only the apps they choose. Event taps
/// receive nothing under that grant, so it is published as its own state but never counts as granted.
///
/// `@MainActor` guarantees permission state is mutated on the UI thread.
@MainActor
final class PermissionManager: ObservableObject {
    /// The full answer, for surfaces that explain a partial grant.
    @Published private(set) var accessibilityGrant = AccessibilityGrant.notGranted
    @Published private(set) var screenRecordingGranted = false

    /// Whether Cotabby can work: only access to every app counts. Services gate on this, which also
    /// means the event taps are first created once macOS will really deliver keys to them.
    var accessibilityGranted: Bool {
        accessibilityGrant == .full
    }

    private let readAccessibilityGrant: @MainActor () -> AccessibilityGrant
    private let requestPostEventAccess: @MainActor () -> Void
    private var pollTimer: Timer?
    private var activationObserver: NSObjectProtocol?
    private var systemSettingsSubscription: AnyCancellable?

    /// Keeps UI state aligned with permission changes the user makes in System Settings.
    ///
    /// A permission can only change while the user is in System Settings, i.e. while Cotabby is
    /// backgrounded; returning to the app fires `didBecomeActive`, and the menu/settings surfaces
    /// already call `refresh()` when they appear. So instead of a forever-running 2s poll (a 0.5 Hz
    /// main-thread wake for the whole session, long after every grant is already in place), we
    /// refresh on activation, and when the user leaves System Settings for any app, so the menu bar icon
    /// warns about a permission that was just turned off. We keep the short catch-up poll alive ONLY
    /// while a required permission is still missing — the onboarding window where snappy feedback matters. Once the required set
    /// is granted the timer is torn down, so an established user pays zero idle wakeups here.
    ///
    /// - Parameters:
    ///   - readAccessibilityGrant: reads the live grant. Tests replace it, because a test process
    ///     cannot change its own macOS permissions.
    ///   - requestPostEventAccess: asks macOS for event posting. Tests replace it, because before
    ///     macOS 27.3 the real call shows a prompt.
    ///   - systemSettingsLeft: fires when System Settings stops being the app in front or quits. Nil listens to
    ///     macOS; tests pass their own.
    init(
        readAccessibilityGrant: @escaping @MainActor () -> AccessibilityGrant = AccessibilityTrustReader.currentGrant,
        requestPostEventAccess: @escaping @MainActor () -> Void = { _ = CGRequestPostEventAccess() },
        systemSettingsLeft: AnyPublisher<Void, Never>? = nil
    ) {
        self.readAccessibilityGrant = readAccessibilityGrant
        self.requestPostEventAccess = requestPostEventAccess
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // The observer closure is not formally actor-isolated even though `queue: .main`
            // guarantees main-thread delivery. `assumeIsolated` makes the hop explicit for strict
            // concurrency checking (and keeps the refresh synchronous with activation, so surfaces
            // reading permission state on this same turn see fresh values). Same pattern as
            // `SystemMetricsStore`'s main-queue timer.
            MainActor.assumeIsolated {
                self?.refresh()
            }
        }
        systemSettingsSubscription = (systemSettingsLeft ?? Self.systemSettingsLeft())
            .sink { [weak self] in self?.refresh() }
        // `refresh()` also (re)configures polling for the current grant state, so a process that
        // launches with every permission already granted never arms the timer at all.
        refresh()
    }

    deinit {
        pollTimer?.invalidate()
        if let activationObserver {
            NotificationCenter.default.removeObserver(activationObserver)
        }
    }

    /// Quitting counts as leaving too: macOS does not promise a deactivation for an app that quits while
    /// in front. When both arrive, the second refresh finds nothing changed. The parameters exist so
    /// tests can post to a private center about an app that is running.
    static func systemSettingsLeft(
        notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        bundleIdentifier: String = SystemSettingsWindowLocator.bundleIdentifier
    ) -> AnyPublisher<Void, Never> {
        notificationCenter.publisher(for: NSWorkspace.didDeactivateApplicationNotification)
            .merge(with: notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification))
            .filter { notification in
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                return app?.bundleIdentifier == bundleIdentifier
            }
            .map { _ in () }
            .receive(on: DispatchQueue.main)
            .eraseToAnyPublisher()
    }

    /// Re-reads the current system permission state and republishes any changes to observers.
    func refresh() {
        let latestAccessibilityGrant = readAccessibilityGrant()
        let latestScreenRecordingGranted = CGPreflightScreenCaptureAccess()

        // `@Published` notifies on assignment, even when the value is unchanged. Compare first so
        // the 2-second poll does not redraw SwiftUI surfaces that already have the right state.
        if accessibilityGrant != latestAccessibilityGrant {
            CotabbyLogger.app.info("Accessibility permission changed: \(latestAccessibilityGrant)")
            accessibilityGrant = latestAccessibilityGrant
        }

        if screenRecordingGranted != latestScreenRecordingGranted {
            CotabbyLogger.app.info("Screen Recording permission changed: \(latestScreenRecordingGranted)")
            screenRecordingGranted = latestScreenRecordingGranted
        }

        updatePollingForCurrentState()
    }

    /// Arms the 2-second catch-up poll only while a required permission is still missing, and stops
    /// it once the required set is granted. Permission changes after that are rare and deliberate,
    /// and every one is followed by the user returning to the app (`didBecomeActive`) or opening a
    /// Cotabby surface that already calls `refresh()`, so the standing timer buys nothing but idle
    /// main-thread wakeups.
    private func updatePollingForCurrentState() {
        if requiredPermissionsGranted {
            stopPolling()
        } else {
            startPollingIfNeeded()
        }
    }

    private func startPollingIfNeeded() {
        guard pollTimer == nil else { return }
        let pollTimer = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { self?.refresh() }
        }
        // Menu panels and drag sessions can move the main run loop out of its default mode. Common
        // modes keep the permission cache from freezing during exactly the flows that change
        // permissions.
        RunLoop.main.add(pollTimer, forMode: .common)
        self.pollTimer = pollTimer
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    /// Asks macOS to register or prompt for the current process before showing manual guidance.
    ///
    /// The drag helper is useful once the user is in System Settings, but TCC permissions are
    /// ultimately granted to the current app's code identity. Calling the native request API first
    /// makes macOS resolve that identity itself instead of relying only on a file dragged into the
    /// Settings table.
    ///
    /// The request calls' own answers are dropped: `refresh()` re-reads every permission right
    /// after, and callers decide from that published state.
    func requestSystemAccess(for permission: CotabbyPermissionKind) {
        switch permission {
        case .accessibility where AccessibilitySettingsPane.current.addsAppsWithButtonOnly:
            // The Accessibility request below shows no prompt on macOS 27.3, so there is nothing to
            // wait for. A partly allowed app is still listed and needs no entry in the + menu until the
            // user removes it. Asking before that could use up the request (see below).
            if accessibilityGrant == .notGranted {
                requestListingInAddMenu()
            }

        case .accessibility:
            let options = [
                kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true
            ] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)

        case .screenRecording:
            _ = CGRequestScreenCaptureAccess()
        }

        refresh()
    }

    /// Asks macOS 27.3 and later to offer Cotabby under "Recently Requested" in the + menu of System &
    /// App Protection Override, so the user need not look for it in Applications.
    ///
    /// Event posting is covered by the same grant, and asking for it shows nothing on those releases.
    /// It is best effort: another app's authors measured that macOS acts on it once per launch, so a
    /// second call may do nothing. The helper's steps therefore also say where else to find Cotabby.
    func requestListingInAddMenu() {
        requestPostEventAccess()
    }

    /// Returns the latest cached grant state for a specific permission kind.
    ///
    /// Keeping this switch here means higher-level UI can reason in terms of `CotabbyPermissionKind`
    /// instead of hard-coding separate boolean properties everywhere.
    func isGranted(_ permission: CotabbyPermissionKind) -> Bool {
        switch permission {
        case .accessibility:
            accessibilityGranted
        case .screenRecording:
            screenRecordingGranted
        }
    }

    /// Why `permission` still counts as missing although the user already allowed Cotabby, or `nil`
    /// when there is nothing to explain. Only Accessibility can be granted for part of the Mac.
    func limitedAccessNotice(for permission: CotabbyPermissionKind) -> String? {
        permission == .accessibility ? accessibilityGrant.limitedAccessNotice : nil
    }

    /// Core autocomplete depends on Accessibility. Screen Recording is
    /// optional (without it the app runs the text-only Fast Mode path), so it is intentionally
    /// excluded here via `CotabbyPermissionKind.isRequiredForAutocomplete`.
    var requiredPermissionsGranted: Bool {
        CotabbyPermissionKind.allCases
            .filter(\.isRequiredForAutocomplete)
            .allSatisfy(isGranted(_:))
    }

    /// Whether every permission Cotabby can use (required ones plus the optional Screen Recording
    /// enhancement) is granted. Surfaces that list all permissions (the menu-bar Permissions card)
    /// use this so they keep showing the still-missing optional permission instead of vanishing as
    /// soon as the required ones are satisfied. Does not gate autocomplete; that stays on
    /// `requiredPermissionsGranted`.
    var allPermissionsGranted: Bool {
        CotabbyPermissionKind.allCases.allSatisfy(isGranted(_:))
    }

    /// Shared opener used by onboarding and the menu-bar shortcuts.
    func openSettings(for permission: CotabbyPermissionKind) {
        NSWorkspace.shared.open(permission.settingsURL)
    }

}

extension PermissionManager: SuggestionPermissionProviding {
    /// The coordinator subscribes through erased publishers so it can depend on a protocol instead
    /// of the concrete `@Published` storage details of `PermissionManager`.
    ///
    /// `@Published` emits from `willSet`, so a subscriber that re-reads `accessibilityGranted` (as
    /// `InputMonitor.refresh()` does through its permission provider) would see the *old* value and,
    /// on a grant, leave the event taps uninstalled until some later change. Hopping to the next main
    /// queue turn delivers after the assignment lands, so every reader sees the new state.
    var accessibilityGrantedPublisher: AnyPublisher<Bool, Never> {
        $accessibilityGrant
            .map { $0 == .full }
            // "Chosen apps only" and "not granted" are the same answer to every subscriber.
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .eraseToAnyPublisher()
    }

    var screenRecordingGrantedPublisher: AnyPublisher<Bool, Never> {
        $screenRecordingGranted.eraseToAnyPublisher()
    }
}
