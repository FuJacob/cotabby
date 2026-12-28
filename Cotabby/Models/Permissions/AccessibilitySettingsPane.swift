import Foundation

/// File overview:
/// Names the System Settings list that holds Cotabby's Accessibility grant on each macOS release.
///
/// The permission itself never changed: it is still the Accessibility trust that `AXIsProcessTrusted`
/// answers for, and `Privacy_Accessibility` still deep-links to it. What changed is the label the
/// user has to find and the way an app gets onto the list. Every user-facing string reads the name
/// from here so onboarding, Settings, and the menu cannot send people to a list that does not exist.

/// The Privacy & Security list an ordinary (non-assistive) app is granted Accessibility access in.
nonisolated enum AccessibilitySettingsPane: Equatable, Sendable {
    /// macOS 26 and earlier.
    case accessibility
    /// macOS 27.0 through 27.2: renamed, but granted the same way.
    case deviceControlAndDataAccess
    /// macOS 27.3 and later. "Accessibility" still exists beside it, but only lists apps Apple has
    /// designated as assistive technology, so Cotabby can never appear there.
    case systemAndAppProtectionOverride

    /// The pane on the Mac Cotabby is running on.
    static let current = shown(on: ProcessInfo.processInfo.operatingSystemVersion)

    static func shown(on version: OperatingSystemVersion) -> AccessibilitySettingsPane {
        // Swift compares tuples element by element, so this reads as "27.3 or later".
        if (version.majorVersion, version.minorVersion) >= (27, 3) {
            return .systemAndAppProtectionOverride
        }
        return version.majorVersion == 27 ? .deviceControlAndDataAccess : .accessibility
    }

    var title: String {
        switch self {
        case .accessibility:
            "Accessibility"
        case .deviceControlAndDataAccess:
            "Device Control and Data Access"
        case .systemAndAppProtectionOverride:
            "System & App Protection Override"
        }
    }

    /// Whether this macOS adds apps to its privacy lists with the + button only.
    ///
    /// From 27.3 the Accessibility request shows no dialog, and the lists ignore an app dropped onto
    /// them, so both halves of Cotabby's older flow (prompt first, then a drag helper) do nothing.
    var addsAppsWithButtonOnly: Bool {
        self == .systemAndAppProtectionOverride
    }
}
