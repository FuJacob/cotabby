import CoreGraphics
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

    func test_legacyScreenSaverIsSkipped() {
        XCTAssertTrue(
            LoginSessionSurface.shouldSkipFocusCapture(
                bundleIdentifier: "com.apple.ScreenSaver.Engine.legacyScreenSaver",
                applicationName: nil
            )
        )
        XCTAssertTrue(
            LoginSessionSurface.isLegacyScreenSaver(
                bundleIdentifier: nil,
                applicationName: "legacyScreenSaver"
            )
        )
        XCTAssertFalse(
            LoginSessionSurface.isScreensaverEngine(
                bundleIdentifier: "com.apple.ScreenSaver.Engine.legacyScreenSaver",
                applicationName: "legacyScreenSaver"
            )
        )
    }

    /// WallpaperAgent also draws the ordinary desktop, so only a running screensaver makes it a
    /// surface to skip. The reading is passed in: the live one depends on the Mac running the test.
    func test_wallpaperAgentIsSkippedOnlyWhileAScreensaverRuns() {
        for (running, isSkipped) in [(true, true), (false, false), (nil, false)] as [(Bool?, Bool)] {
            XCTAssertEqual(
                LoginSessionSurface.shouldSkipFocusCapture(
                    bundleIdentifier: "com.apple.wallpaper.agent",
                    applicationName: "Wallpaper",
                    screensaverRunning: { running }
                ),
                isSkipped,
                "screensaver running: \(String(describing: running))"
            )
        }
    }

    /// The live reading walks every window on screen, so a poll of an ordinary app must not ask.
    func test_ordinaryAppsNeverAskForTheLiveScreensaverReading() {
        var liveReadings = 0
        XCTAssertFalse(
            LoginSessionSurface.shouldSkipFocusCapture(
                bundleIdentifier: "com.apple.Safari",
                applicationName: "Safari",
                screensaverRunning: {
                    liveReadings += 1
                    return true
                }
            )
        )
        XCTAssertEqual(liveReadings, 0)
    }

    func test_modernScreensaverWindowCountsEvenWhenClassicEngineIsGone() {
        let level = 1000
        let showing = LoginSessionSurface.ScreensaverWindowSample(
            ownerName: "legacyScreenSaver",
            bundleIdentifier: "com.apple.ScreenSaver.Engine.legacyScreenSaver",
            layer: level
        )
        XCTAssertEqual(
            LoginSessionSurface.screensaverActivity(classicEngineRunning: false, windows: [showing]),
            true
        )

        let wallpaperHost = LoginSessionSurface.ScreensaverWindowSample(
            ownerName: "Wallpaper",
            bundleIdentifier: "com.apple.wallpaper.agent",
            layer: level
        )
        XCTAssertEqual(
            LoginSessionSurface.screensaverActivity(classicEngineRunning: false, windows: [wallpaperHost]),
            true
        )
    }

    func test_leftoverLegacyWindowBelowScreensaverLevelIsNotActive() {
        let leftover = LoginSessionSurface.ScreensaverWindowSample(
            ownerName: "legacyScreenSaver",
            bundleIdentifier: "com.apple.ScreenSaver.Engine.legacyScreenSaver",
            layer: 0
        )
        let desktopWallpaper = LoginSessionSurface.ScreensaverWindowSample(
            ownerName: "Wallpaper",
            bundleIdentifier: "com.apple.wallpaper.agent",
            layer: -2147483625
        )
        XCTAssertEqual(
            LoginSessionSurface.screensaverActivity(
                classicEngineRunning: false,
                windows: [leftover, desktopWallpaper]
            ),
            false
        )
    }

    /// Looking up a window's owner is the slow part of the live reading, and it runs on the main
    /// thread, so ordinary windows must be dropped by their level first.
    func test_onlyScreensaverLevelWindowsHaveTheirOwnerLookedUp() {
        func window(owner: String, pid: Int, layer: Int) -> [String: Any] {
            [
                kCGWindowOwnerName as String: owner,
                kCGWindowOwnerPID as String: NSNumber(value: pid),
                kCGWindowLayer as String: NSNumber(value: layer)
            ]
        }
        let level = Int(CGWindowLevelForKey(.screenSaverWindow))
        var lookedUp: [pid_t] = []

        let samples = LoginSessionSurface.screensaverLevelSamples(
            in: [
                window(owner: "Safari", pid: 10, layer: 0),
                window(owner: "Wallpaper", pid: 20, layer: -2_147_483_625),
                window(owner: "legacyScreenSaver", pid: 30, layer: level),
                [kCGWindowOwnerName as String: "No level"]
            ],
            bundleIdentifierForPID: { pid in
                lookedUp.append(pid)
                return "com.apple.ScreenSaver.Engine.legacyScreenSaver"
            }
        )

        XCTAssertEqual(lookedUp, [30])
        XCTAssertEqual(samples.map(\.ownerName), ["legacyScreenSaver"])
        XCTAssertEqual(LoginSessionSurface.screensaverActivity(classicEngineRunning: false, windows: samples), true)
    }

    func test_unreadableWindowListDoesNotReportScreensaverStopped() {
        XCTAssertNil(
            LoginSessionSurface.screensaverActivity(classicEngineRunning: false, windows: nil)
        )
        XCTAssertEqual(
            LoginSessionSurface.screensaverActivity(classicEngineRunning: true, windows: nil),
            true
        )
    }
}
