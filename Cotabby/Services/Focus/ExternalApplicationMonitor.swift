import AppKit
import Combine
import Foundation

/// File overview:
/// Remembers the app the user was in before they turned to Cotabby itself, so a control such as the
/// menu's "Suggest in Slack" still means Slack after opening the menu or Settings has made Cotabby
/// the frontmost app.
///
/// Why this is not derived from `FocusTracker`'s snapshots, which also carry an app name:
/// - The tracker polls, and backs off when nothing changes. Switching to Slack and clicking the menu
///   bar icon between two polls would skip Slack and leave the switch naming the app before it.
/// - A snapshot names the owner of the focused element, which can be a launcher panel, and has no
///   app at all while the Accessibility permission is missing.
/// - A view observing `FocusTrackingModel` redraws on every caret move; this publishes only when the
///   app changes.
///
/// `NSWorkspace` announces every activation, so this needs no timer and reads no Accessibility data.
/// It feeds UI only: suggestion gating keeps using the focus snapshot, which stays the authority on
/// where the user is typing.
///
/// `CotabbyAppEnvironment` owns one instance for the process lifetime. The name is held in memory
/// only, never logged or saved.
@MainActor
final class ExternalApplicationMonitor: ObservableObject {
    /// The most recent frontmost app other than Cotabby. `nil` until one has been seen, and while the
    /// user's app has no bundle identifier, since per-app rules are keyed by it. Showing no switch is
    /// right then: keeping the previous app would offer a switch for an app the user has left.
    ///
    /// Quitting the app does not clear this. The rule belongs to the bundle, not the process, so the
    /// switch still works, and clearing would remove it from under the pointer in an open menu. The
    /// next app to come forward replaces it.
    @Published private(set) var latestExternalApplication: ExternalApplicationIdentity?

    /// Compared at run time rather than hardcoded, so release and `Cotabby Dev` each ignore themselves.
    private let ownBundleIdentifier: String?
    private let notificationCenter: NotificationCenter
    private var activationObserver: NSObjectProtocol?

    /// The parameters exist so tests can post activations to a private center; the app passes only
    /// its own bundle identifier. `NSWorkspace` posts to its own center, not `NotificationCenter.default`.
    init(
        ownBundleIdentifier: String?,
        initialApplication: NSRunningApplication? = NSWorkspace.shared.frontmostApplication,
        notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter
    ) {
        self.ownBundleIdentifier = ownBundleIdentifier
        self.notificationCenter = notificationCenter

        // Notifications report only later changes, so start from the app that is already in front.
        if let initialApplication {
            applicationDidActivate(
                bundleIdentifier: initialApplication.bundleIdentifier,
                localizedName: initialApplication.localizedName
            )
        }

        activationObserver = notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            // Use the app the notification names: `frontmostApplication` may already have moved on.
            guard let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey]
                as? NSRunningApplication else { return }
            let bundleIdentifier = application.bundleIdentifier
            let localizedName = application.localizedName
            // `queue: .main` guarantees the main thread, which the compiler cannot see from here.
            MainActor.assumeIsolated {
                self?.applicationDidActivate(bundleIdentifier: bundleIdentifier, localizedName: localizedName)
            }
        }
    }

    /// `nonisolated` because a `@MainActor` class otherwise tears down through the back-deployed
    /// main-actor shim, which over-releases on macOS 15 and aborts the process. Same workaround as
    /// `SystemInlinePredictionMonitor`; removing an observer is safe from any thread.
    nonisolated deinit {
        if let activationObserver {
            notificationCenter.removeObserver(activationObserver)
        }
    }

    /// Folds one activation into the published value. Internal so tests can cover apps that cannot be
    /// built as an `NSRunningApplication`, such as one without a bundle identifier.
    func applicationDidActivate(bundleIdentifier: String?, localizedName: String?) {
        let activated: ExternalApplicationIdentity?
        if let bundleIdentifier, !bundleIdentifier.isEmpty {
            guard bundleIdentifier != ownBundleIdentifier else { return }
            activated = ExternalApplicationIdentity(
                bundleIdentifier: bundleIdentifier,
                displayName: localizedName ?? bundleIdentifier
            )
        } else {
            activated = nil
        }

        // `@Published` emits on every write, equal or not, and each emission redraws observing views.
        guard latestExternalApplication != activated else { return }
        latestExternalApplication = activated
    }
}
