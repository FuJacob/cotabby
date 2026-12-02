import Foundation

/// Identifies the macOS login window and screensaver engine, whose focused element is never a
/// field Cotabby should complete into (and the login window hosts the password field).
enum LoginSessionSurface {
    static let loginWindowBundleIdentifier = "com.apple.loginwindow"

    private static let screenSaverBundleIdentifiers: Set<String> = [
        "com.apple.screensaver.engine",
        "com.apple.screensaver.engine-x86_64",
        "com.apple.screensaverengine"
    ]

    /// True when the frontmost (or focused) app is the login window or screensaver.
    /// Bundle identifiers are compared case-insensitively; the localized name is a fallback
    /// for the lock screen, whose logs report the process as `loginwindow`.
    static func shouldSkipFocusCapture(bundleIdentifier: String?, applicationName: String?) -> Bool {
        if bundleIdentifier?.lowercased() == loginWindowBundleIdentifier {
            return true
        }
        if applicationName?.lowercased() == "loginwindow" {
            return true
        }
        return isScreensaverEngine(bundleIdentifier: bundleIdentifier, applicationName: applicationName)
    }

    /// True when the process is the screensaver engine. Used to recover a missed
    /// `screensaver.didStop` without treating loginwindow as the screensaver itself.
    static func isScreensaverEngine(bundleIdentifier: String?, applicationName: String?) -> Bool {
        if let bundle = bundleIdentifier?.lowercased(), screenSaverBundleIdentifiers.contains(bundle) {
            return true
        }
        return applicationName?.lowercased() == "screensaverengine"
    }
}
