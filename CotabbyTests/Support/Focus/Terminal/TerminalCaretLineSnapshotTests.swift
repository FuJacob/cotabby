import CoreGraphics
import XCTest
@testable import Cotabby

/// `TerminalCaretLineSnapshot`: what is left of a terminal's snapshot once it is cut to the line being
/// typed. That none of the rest reaches a request is pinned in `SuggestionRequestFactoryTests`.
final class TerminalCaretLineSnapshotTests: XCTestCase {
    private let field = CotabbyTestFixtures.focusedInputSnapshot(
        applicationName: "Ghostty", bundleIdentifier: "com.mitchellh.ghostty", elementIdentifier: "tab-1", role: "AXTextArea",
        caretQuality: .estimated, observedContentEdges: ObservedContentEdges(leftX: 4, topY: 90),
        precedingText: "", trailingText: "old output\n$ git sta", trailingTextUnavailable: true,
        focusChangeSequence: 7, windowTitle: "make: ~/secret", fieldPlaceholder: "placeholder"
    )

    func test_aCertainCaretBecomesTheWholeField() {
        let rect = CGRect(x: 72, y: 20, width: 0, height: 18)
        let snapshot = TerminalCaretLineSnapshot.reducing(
            field,
            to: TerminalCaret(line: TerminalCaretLine(before: "$ git sta", after: " x"), caretRect: .zero, cellWidth: 8),
            caretRect: rect
        )
        XCTAssertTrue(snapshot.isTerminalCaretLine)
        XCTAssertEqual(snapshot.precedingText, "$ git sta")
        XCTAssertEqual(snapshot.trailingText, " x")
        XCTAssertEqual(snapshot.selection, NSRange(location: 9, length: 0))
        XCTAssertEqual(snapshot.caretRect, rect)
        XCTAssertEqual(snapshot.caretQuality, .exact)
        XCTAssertEqual(snapshot.observedCharWidth, 8)
        XCTAssertFalse(snapshot.trailingTextUnavailable)
        XCTAssertNil(snapshot.observedContentEdges)
        XCTAssertNil(snapshot.windowTitle)
        XCTAssertNil(snapshot.fieldPlaceholder)
        // Still the same field to the rest of the app.
        XCTAssertEqual(snapshot.elementIdentifier, field.elementIdentifier)
        XCTAssertEqual(snapshot.focusChangeSequence, field.focusChangeSequence)
        XCTAssertEqual(snapshot.bundleIdentifier, field.bundleIdentifier)
    }

    func test_anUncertainCaretLeavesAnEmptyField() {
        let snapshot = TerminalCaretLineSnapshot.reducing(field, to: nil, caretRect: nil)
        XCTAssertTrue(snapshot.isTerminalCaretLine)
        XCTAssertEqual(snapshot.precedingText + snapshot.trailingText, "")
        XCTAssertEqual(snapshot.selection, NSRange(location: 0, length: 0))
        XCTAssertEqual(snapshot.caretRect, field.caretRect)
        XCTAssertNil(snapshot.windowTitle)
    }
}
