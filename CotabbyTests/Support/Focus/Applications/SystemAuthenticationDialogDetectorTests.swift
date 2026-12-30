import XCTest
@testable import Cotabby

final class SystemAuthenticationDialogDetectorTests: XCTestCase {
    func testTheDialogAndItsHelpersAreRecognized() {
        for bundleIdentifier in [
            "com.apple.SecurityAgent",
            "com.apple.SecurityAgentHelper.arm64",
            "com.apple.SecurityAgentHelper.x86_64"
        ] {
            XCTAssertTrue(
                SystemAuthenticationDialogDetector.isAuthenticationDialog(bundleIdentifier: bundleIdentifier),
                bundleIdentifier
            )
        }
    }

    func testOtherProcessesAreNot() {
        for bundleIdentifier in ["com.apple.TextEdit", "com.apple.systempreferences", "com.apple.loginwindow", "", nil] {
            XCTAssertFalse(
                SystemAuthenticationDialogDetector.isAuthenticationDialog(bundleIdentifier: bundleIdentifier),
                bundleIdentifier ?? "no bundle id"
            )
        }
    }

    /// A match in `LoginSessionSurface` would pause focus polling for the whole session, so
    /// suggestions would stop everywhere because one dialog had been on screen.
    func testTheDialogDoesNotPauseTheSession() {
        XCTAssertFalse(
            LoginSessionSurface.shouldSkipFocusCapture(
                bundleIdentifier: "com.apple.SecurityAgent",
                applicationName: "SecurityAgent",
                screensaverRunning: { false }
            )
        )
    }

    /// The dialog owns the focus while another app is in front. Falling back to that app's field would
    /// offer its suggestion, on Tab, to someone typing in the dialog.
    func testFocusInTheDialogIsNotAttributedToTheAppBehindIt() {
        XCTAssertFalse(
            SystemUIFocusShadowPolicy.shouldPreferFrontmostApplication(
                owningBundleIdentifier: "com.apple.SecurityAgent",
                frontmostBundleIdentifier: "com.apple.TextEdit"
            )
        )
    }
}
