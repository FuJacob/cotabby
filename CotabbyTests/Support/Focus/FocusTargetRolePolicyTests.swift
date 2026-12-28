import XCTest
@testable import Cotabby

/// The Slack / Vivaldi "Missing text value" reports were focused chrome (AXGroup on a
/// channel list, AXButton / AXLink / AXWebArea on a page), not text fields missing AXValue.
/// Chrome must not be searched as if it wrapped an editor; wrappers still must be.
final class FocusTargetRolePolicyTests: XCTestCase {
    func test_chromeRolesAreNotSearchedForANearbyEditor() {
        for role in ["AXApplication", "AXWindow", "AXButton", "AXLink", "AXCheckBox", "AXRow", "AXCell", "AXOutline", "AXSheet"] {
            XCTAssertFalse(
                FocusTargetRolePolicy.shouldSearchNearbyTextTarget(role: role),
                role
            )
        }
    }

    func test_wrappersAndFieldsStillSearchNearby() {
        for role in ["AXGroup", "AXWebArea", "AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXScrollArea"] {
            XCTAssertTrue(
                FocusTargetRolePolicy.shouldSearchNearbyTextTarget(role: role),
                role
            )
        }
    }

    func test_onlyRowsAndCellsSearchTheirOwnDescendantsForAnEditor() {
        for role in ["AXRow", "AXCell"] {
            XCTAssertTrue(FocusTargetRolePolicy.shouldSearchDescendantEditor(role: role), role)
            XCTAssertFalse(FocusTargetRolePolicy.shouldSearchNearbyTextTarget(role: role), role)
        }
        for role in ["AXButton", "AXOutline", "AXWindow", "AXApplication", "AXStaticText", "AXGroup"] {
            XCTAssertFalse(FocusTargetRolePolicy.shouldSearchDescendantEditor(role: role), role)
        }
    }

    func test_nonTextReasonNamesTheRole() {
        XCTAssertEqual(
            FocusTargetRolePolicy.nonTextInputReason(role: "AXButton"),
            "Focused AXButton is not a text input."
        )
    }

    func test_focusedDescendantWinsOverAnEarlierEditableSibling() {
        let candidates = [
            FocusDescendantEditorSelection.Candidate(isFocused: false, hasFullCapabilities: true),
            FocusDescendantEditorSelection.Candidate(isFocused: true, hasFullCapabilities: true)
        ]
        XCTAssertEqual(FocusDescendantEditorSelection.selectedIndex(candidates), 1)
    }

    func test_singleCapableDescendantIsUsedWhenNoneReportsFocus() {
        let candidates = [
            FocusDescendantEditorSelection.Candidate(isFocused: false, hasFullCapabilities: false),
            FocusDescendantEditorSelection.Candidate(isFocused: false, hasFullCapabilities: true)
        ]
        XCTAssertEqual(FocusDescendantEditorSelection.selectedIndex(candidates), 1)
    }

    func test_severalCapableDescendantsWithoutFocusAreNotGuessed() {
        let candidates = [
            FocusDescendantEditorSelection.Candidate(isFocused: false, hasFullCapabilities: true),
            FocusDescendantEditorSelection.Candidate(isFocused: false, hasFullCapabilities: true)
        ]
        XCTAssertNil(FocusDescendantEditorSelection.selectedIndex(candidates))
    }

    func test_focusedDescendantThatIsNotEditableDoesNotFallBackToASibling() {
        let candidates = [
            FocusDescendantEditorSelection.Candidate(isFocused: true, hasFullCapabilities: false),
            FocusDescendantEditorSelection.Candidate(isFocused: false, hasFullCapabilities: true)
        ]
        XCTAssertNil(FocusDescendantEditorSelection.selectedIndex(candidates))
    }
}
