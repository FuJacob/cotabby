import Foundation

/// File overview:
/// Tells from an app's own bundle whether it is built on Electron, so its dormant web accessibility
/// tree can be woken without the app being named anywhere in Cotabby.
///
/// Why this exists beside `BrowserAppDetector`: that type answers "is this one of the apps we know",
/// from the bundle identifier alone, and its answers also switch on the cursor hit test, the deeper
/// element walk and the Tab exceptions. This one answers "is this app Electron", and only
/// `ChromiumAccessibilityEnabler` asks. A list cannot keep up with Electron apps (every one waits for
/// a user to report that it shows nothing, and Cursor's identifier is an opaque ToDesktop hash),
/// while the bundle says what it embeds.
///
/// Why only Electron and not everything built on Chromium: `AXManualAccessibility`, the one attribute
/// a detected app is sent, is Electron's own addition. Chrome and the Codex shell reject it, and no
/// app embedding CEF has been seen to accept it.
///
/// Data flow: `ElectronBundleInspector` reads `ElectronBundleFacts` from disk, and
/// `ElectronBundleDetector` judges them with no I/O of its own, so the rules are tested on recorded
/// facts.

/// The few facts about an application bundle that detection needs. A plain value, so tests can state
/// a bundle's shape without one on disk.
nonisolated struct ElectronBundleFacts: Equatable, Sendable {
    /// `NSPrincipalClass`: the `NSApplication` subclass the app starts with. Electron and Chromium
    /// each ship their own, which makes it the most direct statement of what is running.
    let principalClass: String?
    /// Whether Info.plist holds `ElectronAsarIntegrity`, the hashes Electron checks its packed
    /// JavaScript against.
    let hasAsarIntegrity: Bool
    /// Names of the items directly inside `Contents/Frameworks`.
    let frameworkNames: Set<String>
}

nonisolated enum ElectronBundleDetector {
    private static let electronPrincipalClass = "AtomApplication"
    private static let chromiumPrincipalClass = "BrowserCrApplication"
    private static let electronFramework = "Electron Framework.framework"

    /// Any one piece of evidence is enough, because apps ship different subsets: Discord has no
    /// Electron framework in its bundle, and older builds have no asar hashes.
    ///
    /// Chromium's own application class overrules them all. The Codex desktop app carries Electron's
    /// asar hashes but starts as that class, and it rejects `AXManualAccessibility` as Chrome does.
    static func isElectron(_ facts: ElectronBundleFacts) -> Bool {
        guard facts.principalClass != chromiumPrincipalClass else { return false }
        return facts.principalClass == electronPrincipalClass
            || facts.hasAsarIntegrity
            || facts.frameworkNames.contains(electronFramework)
    }

    /// Whether a bundle may be opened at all. Desktop, Documents, Downloads and other volumes are
    /// behind a macOS privacy prompt, and Cotabby asking for a user's Downloads folder because they
    /// ran an app from it would be a poor trade for one more detected app. A network volume could
    /// also stall the main thread. An app there stays unknown until it runs from somewhere else.
    static func mayInspect(bundlePath: String, homeDirectory: String) -> Bool {
        let guardedFolders = ["Desktop", "Documents", "Downloads"].map { "\(homeDirectory)/\($0)/" }
        return !(guardedFolders + ["/Volumes/"]).contains { bundlePath.hasPrefix($0) }
    }
}
