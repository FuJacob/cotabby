import XCTest
@testable import Cotabby

/// Locks the recovery matrix independently of AppKit so future lifecycle edits cannot strand a
/// user with both the status item and Settings hidden, or make Settings appear at every login.
/// Each policy's boolean inputs are small enough to pin both truth tables exhaustively.
@MainActor
final class MenuBarRecoveryPolicyTests: XCTestCase {
    /// Manual launches with a hidden icon recover through Settings; login launches stay in the
    /// background; an explicit Settings request always wins.
    func test_shouldShowSettingsOnColdLaunch_truthTable() {
        let cases: [(iconVisible: Bool, atLogin: Bool, requested: Bool, expected: Bool)] = [
            (false, false, false, true),
            (false, true, false, false),
            (true, false, false, false),
            (true, true, false, false),
            (false, false, true, true),
            (false, true, true, true),
            (true, false, true, true),
            (true, true, true, true)
        ]
        for testCase in cases {
            XCTAssertEqual(
                MenuBarRecoveryPolicy.shouldShowSettingsOnColdLaunch(
                    isMenuBarIconVisible: testCase.iconVisible,
                    wasLaunchedAtLogin: testCase.atLogin,
                    wasSettingsExplicitlyRequested: testCase.requested
                ),
                testCase.expected,
                "icon=\(testCase.iconVisible) login=\(testCase.atLogin) requested=\(testCase.requested)"
            )
        }
    }

    /// An existing Settings window is always restored by Cotabby itself (even when the status item
    /// is visible), the status item alone lets AppKit handle reopen, and with neither available
    /// Cotabby opens Settings so the reopen has a visible response.
    func test_reopenAction_truthTable() {
        let cases: [(iconVisible: Bool, settingsOpen: Bool, expected: MenuBarRecoveryPolicy.ReopenAction)] = [
            (true, false, .letAppKitHandle),
            (true, true, .focusExistingSettings),
            (false, true, .focusExistingSettings),
            (false, false, .openSettingsForRecovery)
        ]
        for testCase in cases {
            XCTAssertEqual(
                MenuBarRecoveryPolicy.reopenAction(
                    isMenuBarIconVisible: testCase.iconVisible,
                    isSettingsWindowOpen: testCase.settingsOpen
                ),
                testCase.expected,
                "icon=\(testCase.iconVisible) settings=\(testCase.settingsOpen)"
            )
        }
    }

    /// Positions measured on a MacBook whose menu bar was full.
    func test_isHiddenByNotch() {
        let rightOfNotch = CGRect(x: 1138, y: 1291, width: 918, height: 38)
        let cases: [(name: String, x: CGFloat, isWindowVisible: Bool, notch: CGRect?, expected: Bool)] = [
            ("behind the notch", 1015, false, rightOfNotch, true),
            ("beside the notch, not drawn", 1152, false, rightOfNotch, true),
            ("beside the notch, drawn", 1171, true, rightOfNotch, false),
            ("near the clock", 1722, true, rightOfNotch, false),
            ("near the clock, menu bar hides itself", 1722, false, rightOfNotch, false),
            ("no notch, menu bar hides itself", 1015, false, nil, false)
        ]
        for testCase in cases {
            XCTAssertEqual(
                MenuBarRecoveryPolicy.isHiddenByNotch(
                    icon: CGRect(x: testCase.x, y: 1290, width: 42, height: 39),
                    isWindowVisible: testCase.isWindowVisible,
                    rightOfNotch: testCase.notch
                ),
                testCase.expected,
                testCase.name
            )
        }
    }
}
