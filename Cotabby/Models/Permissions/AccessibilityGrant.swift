import Foundation

/// File overview:
/// How much of the Mac the user lets Cotabby read and control.
///
/// Before macOS 27.3 this was a yes/no question. Since then the user can answer "Choose Apps", and
/// `AXIsProcessTrusted()` reports *yes* as soon as one app is allowed. Keeping the third state as its
/// own case stops a partial grant from being mistaken for finished setup.

/// The Accessibility access macOS currently gives Cotabby.
nonisolated enum AccessibilityGrant: Equatable, Sendable {
    case notGranted
    /// macOS 27.3+: allowed for the apps the user picked, and no others.
    ///
    /// This is not enough for Cotabby, even inside the picked apps. macOS still lets the keyboard
    /// event taps be created, but delivers no key events to them, so Cotabby never learns that the
    /// user is typing. It therefore counts as "not granted" everywhere except in the text that
    /// explains how to fix it.
    case chosenAppsOnly
    case full

    /// Why a grant the user believes they already gave is still listed as missing. `nil` unless the
    /// grant is partial, so callers can show it in place of their usual description.
    var limitedAccessNotice: String? {
        guard self == .chosenAppsOnly else {
            return nil
        }
        return "Only some apps are allowed, so macOS hides your typing from Cotabby. " +
            "Choose Override System Protections instead."
    }

    /// Reduces the two trust answers macOS gives to one state.
    ///
    /// - Parameters:
    ///   - isTrusted: `AXIsProcessTrusted()`, which is true for a full *or* a partial grant.
    ///   - isTrustedForAllApps: the all-applications check added in 27.3, or `nil` on an older macOS
    ///     where a grant always covers every app.
    static func resolve(isTrusted: Bool, isTrustedForAllApps: Bool?) -> AccessibilityGrant {
        guard isTrusted else {
            return .notGranted
        }
        return isTrustedForAllApps == false ? .chosenAppsOnly : .full
    }
}
