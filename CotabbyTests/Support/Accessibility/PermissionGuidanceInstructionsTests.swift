import XCTest
@testable import Cotabby

/// Tests for the steps shown beside System Settings, for macOS releases the test Mac does not run.
final class PermissionGuidanceInstructionsTests: XCTestCase {
    private func instructions(
        _ permission: CotabbyPermissionKind,
        grant: AccessibilityGrant = .notGranted,
        pane: AccessibilitySettingsPane
    ) -> PermissionGuidanceInstructions {
        .make(for: permission, grant: grant, pane: pane, appName: "Cotabby")
    }

    func test_beforeMacOS27Point3_asksForADragAndNamesThePane() {
        XCTAssertEqual(
            instructions(.accessibility, pane: .accessibility),
            .dragIntoList(title: "Drag Cotabby to the list above to allow Accessibility")
        )
        XCTAssertEqual(
            instructions(.accessibility, pane: .deviceControlAndDataAccess),
            .dragIntoList(title: "Drag Cotabby to the list above to allow Device Control and Data Access")
        )
        XCTAssertEqual(
            instructions(.screenRecording, pane: .accessibility),
            .dragIntoList(title: "Drag Cotabby to the list above to allow Screen Recording")
        )
    }

    func test_fromMacOS27Point3_neverAsksForADrag() {
        for permission in CotabbyPermissionKind.allCases {
            for grant in [AccessibilityGrant.notGranted, .chosenAppsOnly] {
                guard case .addWithButton(let title, _) = instructions(
                    permission, grant: grant, pane: .systemAndAppProtectionOverride
                ) else {
                    return XCTFail("\(permission) with \(grant) should use the + button")
                }
                XCTAssertTrue(title.contains("+"), title)
            }
        }
    }

    func test_newGrant_saysWhichChoiceToTake() throws {
        let steps = instructions(.accessibility, pane: .systemAndAppProtectionOverride)
        guard case .addWithButton(_, let detail) = steps else {
            return XCTFail("Expected + button steps")
        }
        XCTAssertTrue(detail.contains("Override System Protections, not Choose Apps"), detail)
    }

    func test_partialGrant_saysToRemoveCotabbyFirst() {
        // macOS only asks "Choose Apps or Override" while adding, so "click +" alone goes nowhere.
        let steps = instructions(.accessibility, grant: .chosenAppsOnly, pane: .systemAndAppProtectionOverride)
        guard case .addWithButton(let title, _) = steps else {
            return XCTFail("Expected + button steps")
        }
        XCTAssertTrue(title.hasPrefix("Remove Cotabby"), title)
    }

    func test_accessibilitySteps_nameTheListInCaseSettingsOpenedSomewhereElse() {
        let pane = AccessibilitySettingsPane.systemAndAppProtectionOverride
        for grant in [AccessibilityGrant.notGranted, .chosenAppsOnly] {
            guard case .addWithButton(_, let detail) = instructions(.accessibility, grant: grant, pane: pane) else {
                return XCTFail("Expected + button steps")
            }
            XCTAssertTrue(detail.contains(pane.title), detail)
        }
    }

    func test_newGrant_worksWhenTheMenuOrTheListIsNotAsExpected() {
        let steps = instructions(.accessibility, pane: .systemAndAppProtectionOverride)
        guard case .addWithButton(let title, let detail) = steps else {
            return XCTFail("Expected + button steps")
        }
        // macOS may not offer Cotabby in the + menu.
        XCTAssertTrue(title.contains("find it in Applications"), title)
        // "Not granted" does not prove that Cotabby is off the list.
        XCTAssertTrue(detail.contains("If Cotabby is already listed there, remove it with − first"), detail)
    }

    func test_partialAccessibilityGrant_doesNotChangeScreenRecordingSteps() {
        let pane = AccessibilitySettingsPane.systemAndAppProtectionOverride
        XCTAssertEqual(
            instructions(.screenRecording, grant: .chosenAppsOnly, pane: pane),
            instructions(.screenRecording, grant: .notGranted, pane: pane)
        )
    }
}
