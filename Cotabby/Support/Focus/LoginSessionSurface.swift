import AppKit
import CoreGraphics
import Foundation

/// Identifies the macOS login window and screensaver, whose focused element is never a
/// field Cotabby should complete into (and the login window hosts the password field).
enum LoginSessionSurface {
    static let loginWindowBundleIdentifier = "com.apple.loginwindow"

    /// The classic engine. On macOS 14 and later it is only a short-lived trigger, so its
    /// absence does not mean the screensaver has stopped.
    private static let screenSaverBundleIdentifiers: Set<String> = [
        "com.apple.screensaver.engine",
        "com.apple.screensaver.engine-x86_64",
        "com.apple.screensaverengine"
    ]

    /// Sonoma and later host legacy saver bundles in this extension. The process can stay
    /// alive after the screensaver stops, so seeing it is not evidence that the saver is up.
    private static let legacyScreenSaverBundleIdentifiers: Set<String> = [
        "com.apple.screensaver.engine.legacyscreensaver",
        "com.apple.screensaver.engine.legacyscreensaver.x86-64"
    ]

    private static let wallpaperBundleIdentifier = "com.apple.wallpaper.agent"

    /// One on-screen window, reduced to the fields that say whether a screensaver is showing.
    struct ScreensaverWindowSample: Equatable {
        var ownerName: String?
        var bundleIdentifier: String?
        var layer: Int?
    }

    /// True when the frontmost (or focused) app is the login window or screensaver.
    /// Bundle identifiers are compared case-insensitively; the localized name is a fallback
    /// for the lock screen, whose logs report the process as loginwindow.
    ///
    /// `screensaverRunning` is asked only for WallpaperAgent, the one host whose identity does not
    /// settle the question. It reads the live window list, too slow for every poll of an ordinary
    /// app, and a parameter so tests do not depend on what the Mac running them is showing.
    static func shouldSkipFocusCapture(
        bundleIdentifier: String?,
        applicationName: String?,
        screensaverRunning: () -> Bool? = { isScreensaverEngineRunning() }
    ) -> Bool {
        isLoginWindow(bundleIdentifier: bundleIdentifier, applicationName: applicationName)
            || isScreensaverEngine(bundleIdentifier: bundleIdentifier, applicationName: applicationName)
            || isLegacyScreenSaver(bundleIdentifier: bundleIdentifier, applicationName: applicationName)
            || (
                isWallpaperAgent(bundleIdentifier: bundleIdentifier, applicationName: applicationName)
                    && screensaverRunning() == true
            )
    }

    /// True only for the login window, so the pause reason can tell it apart from the screensaver.
    static func isLoginWindow(bundleIdentifier: String?, applicationName: String?) -> Bool {
        bundleIdentifier?.lowercased() == loginWindowBundleIdentifier
            || applicationName?.lowercased() == "loginwindow"
    }

    /// True when the process is the classic screensaver engine. Used to recover a missed
    /// screensaver stop without treating loginwindow as the screensaver itself.
    static func isScreensaverEngine(bundleIdentifier: String?, applicationName: String?) -> Bool {
        if let bundle = bundleIdentifier?.lowercased(), screenSaverBundleIdentifiers.contains(bundle) {
            return true
        }
        return applicationName?.lowercased() == "screensaverengine"
    }

    /// True for the Sonoma+ legacy screensaver extension, which can own the focused element
    /// while a saver is showing.
    static func isLegacyScreenSaver(bundleIdentifier: String?, applicationName: String?) -> Bool {
        if let bundle = bundleIdentifier?.lowercased(), legacyScreenSaverBundleIdentifiers.contains(bundle) {
            return true
        }
        let name = applicationName?.lowercased() ?? ""
        return name == "legacyscreensaver" || name == "legacyscreensaver-x86_64"
    }

    /// WallpaperAgent hosts some screensavers, but it also runs for the desktop wallpaper.
    /// Callers must not treat its identity alone as an active screensaver.
    static func isWallpaperAgent(bundleIdentifier: String?, applicationName: String?) -> Bool {
        if bundleIdentifier?.lowercased() == wallpaperBundleIdentifier {
            return true
        }
        let name = applicationName?.lowercased() ?? ""
        return name == "wallpaperagent" || name == "wallpaper"
    }

    /// Whether a live probe says the screensaver is showing.
    ///
    /// True when the classic engine is running, or when an on-screen window owned by a
    /// screensaver host sits at the screensaver window level. That level drops when the saver
    /// stops, including when legacyScreenSaver keeps running afterwards.
    ///
    /// False only when the window list was read and no such window is showing, and the
    /// classic engine is not running. Nil when the window list cannot be read, so a
    /// notification-driven pause is left alone.
    static func isScreensaverEngineRunning() -> Bool? {
        let engineRunning = NSWorkspace.shared.runningApplications.contains { app in
            isScreensaverEngine(bundleIdentifier: app.bundleIdentifier, applicationName: app.localizedName)
        }
        return screensaverActivity(
            classicEngineRunning: engineRunning,
            windows: onScreenWindows()
        )
    }

    /// Pure combination of the process check and the window check, so tests can cover the
    /// macOS 14+ case where the classic engine is absent while the screensaver is showing.
    static func screensaverActivity(
        classicEngineRunning: Bool,
        windows: [ScreensaverWindowSample]?
    ) -> Bool? {
        if classicEngineRunning {
            return true
        }
        guard let windows else {
            return nil
        }
        if windows.contains(where: windowIndicatesActiveScreensaver) {
            return true
        }
        return false
    }

    /// A screensaver host window at the screensaver level. Wallpaper windows sit far below
    /// that level, and a leftover legacyScreenSaver window drops off it after the saver stops.
    static func windowIndicatesActiveScreensaver(_ window: ScreensaverWindowSample) -> Bool {
        guard window.layer == Int(CGWindowLevelForKey(.screenSaverWindow)) else {
            return false
        }
        return isScreensaverEngine(bundleIdentifier: window.bundleIdentifier, applicationName: window.ownerName)
            || isLegacyScreenSaver(bundleIdentifier: window.bundleIdentifier, applicationName: window.ownerName)
            || isWallpaperAgent(bundleIdentifier: window.bundleIdentifier, applicationName: window.ownerName)
    }

    private static func onScreenWindows() -> [ScreensaverWindowSample]? {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        return screensaverLevelSamples(in: info) { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }
    }

    /// Samples only the windows at the screensaver level, since no other window can answer the
    /// question. The level is already in the window list, while each owner lookup is a separate
    /// system call on the main thread: one per window cost several times the list itself.
    static func screensaverLevelSamples(
        in windowList: [[String: Any]],
        bundleIdentifierForPID: (pid_t) -> String?
    ) -> [ScreensaverWindowSample] {
        let screensaverLevel = Int(CGWindowLevelForKey(.screenSaverWindow))
        return windowList.compactMap { window in
            guard let layer = (window[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  layer == screensaverLevel else {
                return nil
            }
            let pid = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
            return ScreensaverWindowSample(
                ownerName: window[kCGWindowOwnerName as String] as? String,
                bundleIdentifier: pid.flatMap(bundleIdentifierForPID),
                layer: layer
            )
        }
    }
}
