import Foundation

/// Identifies the macOS process that asks for a name and password, for example an administrator's
/// when the Mac shuts down while someone else is logged in.
///
/// The password field there is secure and was always left alone, but the name field is an ordinary
/// text field, so Cotabby suggested text in it and Tab, the way to the password, accepted it. Users
/// cannot turn Cotabby off there themselves: the process is not an app that Settings can add.
///
/// `FocusTracker` asks this before it reads anything from the focused field, and the input monitor
/// before it looks at a key. It is deliberately not part of `LoginSessionSurface`, which pauses focus
/// polling for the whole session: this dialog comes and goes while the user keeps working.
nonisolated enum SystemAuthenticationDialogDetector {
    static let blockedReason = "Cotabby is not available in macOS password dialogs."

    /// SecurityAgent draws the dialog. Its helpers, one per processor type, load the plug-ins that
    /// can supply the dialog's contents, so either may own the focused field. Read from the bundles in
    /// Security.framework on macOS 26.6. Lowercased; matched case-insensitively.
    private static let bundleIdentifiers: Set<String> = [
        "com.apple.securityagent",
        "com.apple.securityagenthelper.arm64",
        "com.apple.securityagenthelper.x86_64"
    ]

    static func isAuthenticationDialog(bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier else { return false }
        return bundleIdentifiers.contains(bundleIdentifier.lowercased())
    }
}
