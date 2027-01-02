import XCTest
@testable import Cotabby

/// A wrong "read-only" takes suggestions away from a field the user types in, so most of these cases
/// are about answers that must not count as one.
final class ReadOnlyFieldDetectorTests: XCTestCase {
    /// What Chromium lists for a text field in a page, shortened to the names that matter here.
    private let chromiumTextField: Set<String> = [
        "AXRole", "AXValue", "AXSelectedTextRange", "AXDOMIdentifier", "ChromeAXNodeId", "AXOwns"
    ]

    private enum Question: Equatable {
        case settable, enabled, webPage
    }

    private func judge(
        settable: Bool?, enabled: Bool? = true, inWebPage: Bool = true
    ) -> (isReadOnly: Bool, asked: [Question]) {
        var asked: [Question] = []
        let isReadOnly = ReadOnlyFieldDetector.isReadOnly(
            isValueSettable: { asked.append(.settable); return settable },
            isEnabled: { asked.append(.enabled); return enabled },
            isInWebPage: { asked.append(.webPage); return inWebPage }
        )
        return (isReadOnly, asked)
    }

    // MARK: - Which fields are judged

    func test_onlyChromiumTextFieldsAreJudged() {
        XCTAssertTrue(ReadOnlyFieldDetector.canJudge(attributes: chromiumTextField))
        // A contenteditable without a text box role, for which one of Chromium's answers is a wrong no.
        XCTAssertFalse(ReadOnlyFieldDetector.canJudge(attributes: chromiumTextField.subtracting(["AXOwns"])))
        // WebKit reflects the DOM too, and calls GitHub's file view settable.
        XCTAssertFalse(ReadOnlyFieldDetector.canJudge(attributes: chromiumTextField.subtracting(["ChromeAXNodeId"])))
        // AppKit text views and terminals.
        XCTAssertFalse(ReadOnlyFieldDetector.canJudge(attributes: ["AXRole", "AXValue", "AXSelectedTextRange"]))
        // A host that did not answer.
        XCTAssertFalse(ReadOnlyFieldDetector.canJudge(attributes: []))
    }

    // MARK: - The verdict

    func test_enabledPageFieldWhoseValueCannotBeSetIsReadOnly() {
        XCTAssertTrue(judge(settable: false).isReadOnly)
    }

    func test_editableFieldIsAskedOneQuestion() {
        let verdict = judge(settable: true)
        XCTAssertFalse(verdict.isReadOnly)
        XCTAssertEqual(verdict.asked, [.settable])
    }

    func test_missingAnswersAreNotEvidence() {
        XCTAssertFalse(judge(settable: nil).isReadOnly)
        XCTAssertFalse(judge(settable: false, enabled: nil).isReadOnly)
    }

    /// `aria-disabled` around a field that still takes typing, or an element that has gone away.
    func test_disabledFieldIsNotReadOnly() {
        let verdict = judge(settable: false, enabled: false)
        XCTAssertFalse(verdict.isReadOnly)
        XCTAssertEqual(verdict.asked, [.settable, .enabled], "The climb to the page is the dear one")
    }

    func test_fieldOutsideAPageIsNotReadOnly() {
        XCTAssertFalse(judge(settable: false, inWebPage: false).isReadOnly, "The address bar must stay supported")
    }
}
