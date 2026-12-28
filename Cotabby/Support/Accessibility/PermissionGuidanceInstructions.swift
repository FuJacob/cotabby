import Foundation

/// File overview:
/// Pure rule for what the helper beside System Settings tells the user to do.
///
/// The steps depend on the macOS release, the permission, and whether a partial grant has to be
/// undone first. Deciding that here keeps `PermissionOverlayWindowController` to layout, and lets the
/// wording for a macOS release be tested on a Mac that does not run it.
nonisolated enum PermissionGuidanceInstructions: Equatable, Sendable {
    /// Before macOS 27.3: drop Cotabby's icon onto the list.
    case dragIntoList(title: String)
    /// macOS 27.3 and later: the list only takes apps through its + button.
    case addWithButton(title: String, detail: String)

    /// - Parameter isInApplications: whether the running copy is in an Applications folder, see
    ///   `isInApplications(_:homeDirectory:)`.
    static func make(
        for permission: CotabbyPermissionKind,
        grant: AccessibilityGrant,
        pane: AccessibilitySettingsPane,
        appName: String,
        isInApplications: Bool
    ) -> PermissionGuidanceInstructions {
        guard pane.addsAppsWithButtonOnly else {
            return .dragIntoList(title: "Drag \(appName) to the list above to allow \(permission.title(in: pane))")
        }

        switch permission {
        case .accessibility where grant == .chosenAppsOnly:
            // macOS only offers the two choices while an app is being added, so a partial grant is
            // widened by removing the app and adding it again.
            return .addWithButton(
                title: "Remove \(appName) with −, then add it again with +",
                detail: "Do this in \(pane.title), and this time choose Override System Protections. With Choose " +
                    "Apps, macOS hides your typing from \(appName), so no suggestions appear."
            )
        case .accessibility:
            // The + menu may not offer the app, and "not granted" does not prove that it is off the
            // list: reports from macOS 27.3 differ on whether a Choose Apps entry with no apps in it
            // still reads as a partial grant. The steps cover both cases instead of assuming either.
            //
            // A copy running from elsewhere, such as a dev build, must not send the user to
            // Applications, where they may find another copy and allow that one. Its folder is not named
            // because macOS can run a downloaded app from a random path (App Translocation).
            let place = isInApplications ? "find it in Applications" : "find the copy you opened"
            return .addWithButton(
                title: "Click + and choose \(appName), or \(place)",
                detail: "Do this in \(pane.title). If \(appName) is already listed there, remove it with − first. " +
                    "Choose Override System Protections, not Choose Apps, then click OK on each item and Allow."
            )
        case .screenRecording:
            return .addWithButton(
                title: "Click + and choose \(appName)",
                detail: "If \(appName) is already in the list, turn it on there."
            )
        }
    }

    /// Whether an app is in the Mac's Applications folder or the user's own, at any depth.
    static func isInApplications(_ bundleURL: URL, homeDirectory: URL) -> Bool {
        ["/Applications/", homeDirectory.path + "/Applications/"].contains { bundleURL.path.hasPrefix($0) }
    }
}
