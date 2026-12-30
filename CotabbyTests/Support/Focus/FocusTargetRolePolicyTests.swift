import XCTest
@testable import Cotabby

/// The Slack / Vivaldi "Missing text value" reports were focused chrome (AXButton / AXLink on a
/// page), not text fields missing AXValue. The role decides only how that is worded.
final class FocusTargetRolePolicyTests: XCTestCase {
    func test_chromeRolesAreNamedAsTheReason() {
        for role in ["AXApplication", "AXWindow", "AXButton", "AXLink", "AXCheckBox", "AXRow", "AXCell", "AXOutline", "AXSheet"] {
            XCTAssertTrue(FocusTargetRolePolicy.isNonTextRole(role), role)
        }
    }

    func test_wrappersAndFieldsKeepTheCapabilityReason() {
        for role in ["AXGroup", "AXWebArea", "AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXScrollArea"] {
            XCTAssertFalse(FocusTargetRolePolicy.isNonTextRole(role), role)
        }
    }

    func test_nonTextReasonNamesTheRole() {
        XCTAssertEqual(
            FocusTargetRolePolicy.nonTextInputReason(role: "AXButton"),
            "Focused AXButton is not a text input."
        )
    }
}
