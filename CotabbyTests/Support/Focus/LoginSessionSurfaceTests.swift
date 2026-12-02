import XCTest
@testable import Cotabby

final class LoginSessionSurfaceTests: XCTestCase {
    func test_loginWindowBundleIsSkipped() {
        XCTAssertTrue(
            LoginSessionSurface.shouldSkipFocusCapture(
                bundleIdentifier: "com.apple.loginwindow",
                applicationName: nil
            )
        )
        XCTAssertTrue(
            LoginSessionSurface.shouldSkipFocusCapture(
                bundleIdentifier: "COM.APPLE.LOGINWINDOW",
                applicationName: "Safari"
            )
        )
    }

    func test_loginWindowNameIsAFallback() {
        XCTAssertTrue(
            LoginSessionSurface.shouldSkipFocusCapture(
                bundleIdentifier: nil,
                applicationName: "loginwindow"
            )
        )
    }

    func test_screensaverEngineIsSkipped() {
        XCTAssertTrue(
            LoginSessionSurface.shouldSkipFocusCapture(
                bundleIdentifier: "com.apple.ScreenSaver.Engine",
                applicationName: nil
            )
        )
        XCTAssertTrue(
            LoginSessionSurface.shouldSkipFocusCapture(
                bundleIdentifier: nil,
                applicationName: "ScreenSaverEngine"
            )
        )
        XCTAssertTrue(
            LoginSessionSurface.isScreensaverEngine(
                bundleIdentifier: "com.apple.ScreenSaver.Engine",
                applicationName: nil
            )
        )
        XCTAssertFalse(
            LoginSessionSurface.isScreensaverEngine(
                bundleIdentifier: "com.apple.loginwindow",
                applicationName: "loginwindow"
            )
        )
    }

    func test_isLoginWindowExcludesTheScreensaver() {
        XCTAssertTrue(
            LoginSessionSurface.isLoginWindow(bundleIdentifier: "com.apple.loginwindow", applicationName: nil)
        )
        XCTAssertTrue(LoginSessionSurface.isLoginWindow(bundleIdentifier: nil, applicationName: "loginwindow"))
        XCTAssertFalse(
            LoginSessionSurface.isLoginWindow(
                bundleIdentifier: "com.apple.ScreenSaver.Engine",
                applicationName: "ScreenSaverEngine"
            )
        )
    }

    func test_ordinaryAppsAreNotSkipped() {
        XCTAssertFalse(
            LoginSessionSurface.shouldSkipFocusCapture(
                bundleIdentifier: "com.tinyspeck.slackmacgap",
                applicationName: "Slack"
            )
        )
        XCTAssertFalse(
            LoginSessionSurface.shouldSkipFocusCapture(
                bundleIdentifier: "com.vivaldi.Vivaldi",
                applicationName: "Vivaldi"
            )
        )
        XCTAssertFalse(
            LoginSessionSurface.shouldSkipFocusCapture(bundleIdentifier: nil, applicationName: nil)
        )
    }
}
