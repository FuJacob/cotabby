import XCTest
@testable import Cotabby

/// Locks the recovery matrix independently of AppKit so future lifecycle edits cannot strand a
/// user with both the status item and Settings hidden, or make Settings appear at every login.
/// The boolean inputs are few enough to pin both truth tables exhaustively.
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

    /// Opening Cotabby again shows Settings, unless setup is unfinished.
    func test_reopenAction_truthTable() {
        let cases: [(setup: Bool, settings: Bool, expected: MenuBarRecoveryPolicy.ReopenAction)] = [
            (false, false, .showSettings),
            (false, true, .showSettings),
            (true, false, .showSetup),
            (true, true, .showSetup)
        ]
        for testCase in cases {
            XCTAssertEqual(
                reopenAction(setup: testCase.setup, settings: testCase.settings),
                testCase.expected,
                "setup=\(testCase.setup) settings=\(testCase.settings)"
            )
        }
    }

    /// An app listed twice in the login items can be started twice, and nobody asked for the second one.
    func test_reopenAction_rightAfterLaunchingAtLogin_opensNothingNew() {
        let settled = MenuBarRecoveryPolicy.loginSettlingTime

        XCTAssertEqual(reopenAction(sinceLogin: .zero), .ignore)
        XCTAssertEqual(reopenAction(sinceLogin: settled - .milliseconds(100)), .ignore)
        XCTAssertEqual(reopenAction(sinceLogin: settled), .showSettings)
    }

    /// A window that is already open still answers, for example to a click on its Dock tile.
    func test_reopenAction_rightAfterLaunchingAtLogin_keepsOpenWindowsReachable() {
        XCTAssertEqual(reopenAction(settings: true, sinceLogin: .zero), .showSettings)
        XCTAssertEqual(reopenAction(setup: true, sinceLogin: .zero), .showSetup)
    }

    private func reopenAction(
        setup: Bool = false,
        settings: Bool = false,
        sinceLogin: Duration? = nil
    ) -> MenuBarRecoveryPolicy.ReopenAction {
        MenuBarRecoveryPolicy.reopenAction(
            isSetupWindowOpen: setup,
            isSettingsWindowOpen: settings,
            timeSinceLoginLaunch: sinceLogin
        )
    }
}
