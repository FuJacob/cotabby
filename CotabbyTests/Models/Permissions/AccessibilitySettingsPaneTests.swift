import XCTest
@testable import Cotabby

/// Pins which System Settings list Cotabby names on each macOS release. A wrong name sends a new user
/// to a list Cotabby cannot appear in, and no developer Mac runs every release to notice.
final class AccessibilitySettingsPaneTests: XCTestCase {
    private func pane(_ major: Int, _ minor: Int, _ patch: Int = 0) -> AccessibilitySettingsPane {
        .shown(on: OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: patch))
    }

    func test_beforeMacOS27_isAccessibility() {
        for (major, minor) in [(14, 0), (15, 8), (26, 0), (26, 7)] {
            XCTAssertEqual(pane(major, minor), .accessibility, "\(major).\(minor)")
        }
    }

    func test_macOS27BeforePoint3_isDeviceControlAndDataAccess() {
        for minor in 0...2 {
            XCTAssertEqual(pane(27, minor, 1), .deviceControlAndDataAccess, "27.\(minor)")
        }
    }

    func test_macOS27Point3AndLater_isSystemAndAppProtectionOverride() {
        // 28.0 has a lower minor version than 27.3, so it catches a comparison that ignores the major.
        for (major, minor) in [(27, 3), (27, 4), (28, 0)] {
            XCTAssertEqual(pane(major, minor), .systemAndAppProtectionOverride, "\(major).\(minor)")
        }
    }

    func test_titlesMatchSystemSettings() {
        XCTAssertEqual(AccessibilitySettingsPane.accessibility.title, "Accessibility")
        XCTAssertEqual(AccessibilitySettingsPane.deviceControlAndDataAccess.title, "Device Control and Data Access")
        XCTAssertEqual(
            AccessibilitySettingsPane.systemAndAppProtectionOverride.title,
            "System & App Protection Override"
        )
    }

    func test_onlyAccessibilityIsRenamed() {
        let pane = AccessibilitySettingsPane.systemAndAppProtectionOverride
        XCTAssertEqual(CotabbyPermissionKind.accessibility.title(in: pane), pane.title)
        XCTAssertEqual(CotabbyPermissionKind.screenRecording.title(in: pane), "Screen Recording")
    }
}
