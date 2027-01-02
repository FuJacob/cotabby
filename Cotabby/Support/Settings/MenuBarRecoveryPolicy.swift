import Foundation

/// Decides when Cotabby shows a window without its menu being used: on a cold launch, and when the user
/// opens Cotabby again while it is running.
///
/// This pure policy lives in `Support/` so AppKit launch details stay in `AppDelegate`, while the
/// product rule remains deterministic and unit-testable. Manual launches recover users who hid the
/// status item; login-item launches remain background-only; the development override always wins.
enum MenuBarRecoveryPolicy {
    /// What `applicationShouldHandleReopen` should do.
    enum ReopenAction: Equatable {
        case showSettings
        /// Bring the open setup window or permission reminder forward.
        case showSetup
        case ignore
    }

    /// How long after a launch at login a reopen is taken for macOS starting Cotabby a second time. The
    /// second start follows the first within moments, and a user who is that quick can open Cotabby again.
    static let loginSettlingTime: Duration = .seconds(10)

    static func shouldShowSettingsOnColdLaunch(
        isMenuBarIconVisible: Bool,
        wasLaunchedAtLogin: Bool,
        wasSettingsExplicitlyRequested: Bool
    ) -> Bool {
        wasSettingsExplicitlyRequested
            || (!isMenuBarIconVisible && !wasLaunchedAtLogin)
    }

    /// Opening Cotabby again shows Settings, unless the user is in the middle of setting it up.
    ///
    /// An open Settings window comes before the login rule, because then Cotabby has a Dock tile and this is
    /// usually a click on it.
    /// - Parameter timeSinceLoginLaunch: `nil` unless macOS started Cotabby at login. An app listed twice
    ///   in the login items can be started twice, and the second start arrives as a reopen nobody asked for.
    static func reopenAction(
        isSetupWindowOpen: Bool,
        isSettingsWindowOpen: Bool,
        timeSinceLoginLaunch: Duration?
    ) -> ReopenAction {
        if isSetupWindowOpen { return .showSetup }
        if isSettingsWindowOpen { return .showSettings }
        if let timeSinceLoginLaunch, timeSinceLoginLaunch < loginSettlingTime { return .ignore }
        return .showSettings
    }
}
