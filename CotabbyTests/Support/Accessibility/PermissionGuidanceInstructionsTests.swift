import XCTest
@testable import Cotabby

/// Tests for the steps shown beside System Settings, for macOS releases the test Mac does not run.
final class PermissionGuidanceInstructionsTests: XCTestCase {
    private func instructions(
        _ permission: CotabbyPermissionKind,
        grant: AccessibilityGrant = .notGranted,
        pane: AccessibilitySettingsPane,
        isInApplications: Bool = true
    ) -> PermissionGuidanceInstructions {
        .make(for: permission, grant: grant, pane: pane, appName: "Cotabby", isInApplications: isInApplications)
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

    func test_aCopyOutsideApplications_isNotLookedForThere() {
        // A dev build runs from Xcode's build products. The Cotabby in Applications is another app.
        let pane = AccessibilitySettingsPane.systemAndAppProtectionOverride
        for permission in CotabbyPermissionKind.allCases {
            for grant in [AccessibilityGrant.notGranted, .chosenAppsOnly] {
                guard case .addWithButton(let title, let detail) = instructions(
                    permission, grant: grant, pane: pane, isInApplications: false
                ) else {
                    return XCTFail("Expected + button steps")
                }
                XCTAssertFalse((title + detail).contains("Applications"), title + detail)
            }
        }
        XCTAssertEqual(title(of: instructions(.accessibility, pane: pane, isInApplications: false)),
                       "Click + and choose Cotabby, or find the copy you opened")
    }

    func test_isInApplications_onlyInsideAnApplicationsFolder() {
        let home = URL(fileURLWithPath: "/Users/sam", isDirectory: true)
        let expectations = [
            "/Applications/Cotabby.app": true,
            "/Applications/Utilities/Cotabby.app": true,
            "/Users/sam/Applications/Cotabby.app": true,
            "/Users/sam/Downloads/Cotabby.app": false,
            "/Users/kim/Applications/Cotabby.app": false,
            "/Applications Old/Cotabby.app": false,
            // A build product, an archive, and a translocated download.
            "/Users/sam/cotabby/build/DerivedData/Build/Products/Debug/Cotabby Dev.app": false,
            "/Users/sam/cotabby/build/Cotabby.xcarchive/Products/Applications/Cotabby.app": false,
            "/private/var/folders/ab/T/AppTranslocation/6F1C/d/Cotabby.app": false
        ]
        for (path, expected) in expectations {
            XCTAssertEqual(
                PermissionGuidanceInstructions.isInApplications(URL(fileURLWithPath: path), homeDirectory: home),
                expected,
                path
            )
        }
    }

    private func title(of instructions: PermissionGuidanceInstructions) -> String {
        switch instructions {
        case .dragIntoList(let title), .addWithButton(let title, _): title
        }
    }

    func test_partialAccessibilityGrant_doesNotChangeScreenRecordingSteps() {
        let pane = AccessibilitySettingsPane.systemAndAppProtectionOverride
        XCTAssertEqual(
            instructions(.screenRecording, grant: .chosenAppsOnly, pane: pane),
            instructions(.screenRecording, grant: .notGranted, pane: pane)
        )
    }
}
