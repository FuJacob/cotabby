import AppKit
import Foundation

/// File overview:
/// Coordinates Cotabby's guided permission flow.
///
/// `PermissionManager` answers whether a permission is granted. This controller answers how we
/// guide the user through granting it. Keeping those roles separate avoids turning the permission
/// state store into an AppKit window manager.
@MainActor
final class PermissionGuidanceController {
    private let permissionManager: PermissionManager
    private let hostApp: PermissionHostApp
    private let pane: AccessibilitySettingsPane

    /// Everything one guided flow owns. Held as a single optional (`nil` means no guidance is
    /// showing) so the overlay window, its tracking timer and observer, and the overlay phase are
    /// created and torn down together.
    nonisolated private struct GuidanceSession {
        let permission: CotabbyPermissionKind
        /// Where the fly-in starts: the onboarding or menu control that asked for help.
        let sourceFrameInScreen: CGRect?
        let overlay: PermissionOverlayWindowController
        var trackingTimer: Timer?
        var activationObserver: NSObjectProtocol?
        var overlayPhase = PermissionOverlayPhase.notPresented
    }

    private var session: GuidanceSession?

    /// The steps the helper is showing, or `nil` when no guidance is up.
    var shownInstructions: PermissionGuidanceInstructions? {
        session?.overlay.instructions
    }

    /// - Parameter pane: the System Settings list of the macOS release to guide for. Tests replace it
    ///   to cover releases the test Mac does not run.
    init(
        permissionManager: PermissionManager,
        hostApp: PermissionHostApp? = nil,
        pane: AccessibilitySettingsPane = .current
    ) {
        self.permissionManager = permissionManager
        self.hostApp = hostApp ?? PermissionHostApp.current()
        self.pane = pane
    }

    deinit {
        session?.trackingTimer?.invalidate()
        if let activationObserver = session?.activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
        }
    }

    /// Public entry point used by onboarding and menu-bar permission buttons.
    ///
    /// Callers only ask for help with a permission. The system prompt is tried first, and the
    /// guided System Settings overlay is the fallback when macOS will not grant from the prompt.
    /// From macOS 27.3 there is no Accessibility prompt, so the overlay is the whole flow.
    func requestAccess(for permission: CotabbyPermissionKind, sourceFrameInScreen: CGRect? = nil) {
        permissionManager.refresh()
        guard !permissionManager.isGranted(permission) else {
            return
        }

        permissionManager.requestSystemAccess(for: permission)
        guard !permissionManager.isGranted(permission) else {
            return
        }

        presentGuidance(for: permission, sourceFrameInScreen: sourceFrameInScreen)
    }

    func dismiss() {
        guard let session else {
            return
        }
        // Cleared first so the overlay's own dismiss callback, if closing triggers it, finds
        // nothing left to tear down.
        self.session = nil

        session.trackingTimer?.invalidate()
        if let activationObserver = session.activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
        }
        session.overlay.close()
    }

    private func presentGuidance(for permission: CotabbyPermissionKind, sourceFrameInScreen: CGRect?) {
        dismiss()
        permissionManager.refresh()
        guard !permissionManager.isGranted(permission) else {
            return
        }

        beginSession(for: permission, sourceFrameInScreen: sourceFrameInScreen)
        permissionManager.openSettings(for: permission)
        startTracking()
    }

    /// Creates the helper without opening System Settings or starting the timer, so tests can run the
    /// ticks themselves. Everything else goes through `requestAccess`.
    func beginSession(for permission: CotabbyPermissionKind, sourceFrameInScreen: CGRect? = nil) {
        session = GuidanceSession(
            permission: permission,
            sourceFrameInScreen: sourceFrameInScreen,
            overlay: PermissionOverlayWindowController(
                hostApp: hostApp,
                instructions: currentInstructions(for: permission),
                onDismiss: { [weak self] in
                    self?.dismiss()
                }
            )
        )
    }

    private func currentInstructions(for permission: CotabbyPermissionKind) -> PermissionGuidanceInstructions {
        .make(
            for: permission,
            grant: permissionManager.accessibilityGrant,
            pane: pane,
            appName: hostApp.displayName,
            isInApplications: PermissionGuidanceInstructions.isInApplications(
                hostApp.bundleURL,
                homeDirectory: FileManager.default.homeDirectoryForCurrentUser
            )
        )
    }

    private func startTracking() {
        session?.trackingTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
            guard let self else {
                return
            }
            MainActor.assumeIsolated {
                self.refreshOverlay()
            }
        }

        session?.activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else {
                return
            }
            MainActor.assumeIsolated {
                self.refreshOverlay()
            }
        }

        refreshOverlay()
    }

    /// One tick: re-reads the permission, then brings the helper's steps and position up to date.
    func refreshOverlay() {
        guard let session else {
            return
        }

        permissionManager.refresh()
        guard !permissionManager.isGranted(session.permission) else {
            dismiss()
            return
        }

        // The user can change the grant without finishing, and that changes what to do next. Picking
        // "Choose Apps" makes "click +" a dead end, because macOS only offers the full override while
        // an app is being added; removing Cotabby afterwards makes "click +" right again. So the
        // steps always follow the current grant, and match what a newly opened helper would say. A
        // partial grant may also stop being reported while Cotabby is still listed, so the "click +"
        // steps say to remove it first in that case.
        let instructions = currentInstructions(for: session.permission)
        if instructions != session.overlay.instructions {
            session.overlay.updateInstructions(instructions)
            // New steps for a missing grant mean a partial one just ended, most likely because the user
            // removed Cotabby to add it again. This runs once per change, not on every tick.
            if pane.addsAppsWithButtonOnly, session.permission == .accessibility,
               permissionManager.accessibilityGrant == .notGranted {
                permissionManager.requestListingInAddMenu()
            }
        }

        // The tracker fires on a timer *and* on every app activation. Route the decision through a
        // pure rule and only touch the window when the action actually changes — re-ordering or
        // hiding on every tick is what made the helper flicker as focus moved between System
        // Settings, the macOS permission dialog, and Cotabby's own windows.
        let snapshot = SystemSettingsWindowLocator.frontmostWindow()
        let (transition, nextPhase) = PermissionOverlayTracker.transition(
            settingsFrame: snapshot?.frame,
            phase: session.overlayPhase
        )
        self.session?.overlayPhase = nextPhase

        // `present` and `reposition` are only ever decided when a Settings window was found.
        switch (transition, snapshot) {
        case (.present, let snapshot?):
            session.overlay.present(
                from: session.sourceFrameInScreen,
                settingsFrame: snapshot.frame,
                visibleFrame: snapshot.visibleFrame
            )

        case (.reposition, let snapshot?):
            session.overlay.updatePosition(
                with: snapshot.frame,
                visibleFrame: snapshot.visibleFrame
            )

        case (.hide, _):
            session.overlay.hide()

        case (.none, let snapshot?):
            session.overlay.updatePositionIfDisplaysChanged(
                with: snapshot.frame,
                visibleFrame: snapshot.visibleFrame
            )

        case (.none, nil), (.present, nil), (.reposition, nil):
            break
        }
    }
}
