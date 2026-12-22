import CoreGraphics
import XCTest
@testable import Cotabby

/// The boxes here have the shapes Chromium answered in recorded fields: whole-point edges, a
/// zero-width caret, one line box per visual line. Cocoa coordinates, so the line above has the
/// larger y. Accuracy matters to a quarter of a point, so every expected x is exact.
@MainActor
final class ChromiumCaretRoundingTests: XCTestCase {
    private let lineBox = CGRect(x: 0, y: 500, width: 0, height: 18)

    private func caret(_ x: CGFloat, width: CGFloat = 0, line: Int = 0) -> CGRect {
        CGRect(x: x, y: lineBox.minY - CGFloat(line) * 24, width: width, height: lineBox.height)
    }

    /// The previous character's box, given by the edge that touches the caret in left-to-right text.
    private func character(endingAt right: CGFloat, width: CGFloat = 8, line: Int = 0) -> CGRect {
        caret(right - width, width: width, line: line)
    }

    private func decide(
        caret: CGRect,
        previous: CGRect?,
        lineText: ChromiumCaretRounding.LineText = .notAsked,
        scale: CGFloat? = 2
    ) -> ChromiumCaretRounding.Decision {
        ChromiumCaretRounding.decide(ChromiumCaretRounding.Input(
            caretBox: caret, previousCharacterBox: previous, lineTextBeforeCaret: lineText, displayScale: scale
        ))
    }

    // MARK: - Two edges of one position

    func test_equalEdgesAt2xLoseOnlyTheSteadyQuarterPoint() {
        XCTAssertEqual(decide(caret: caret(100), previous: character(endingAt: 100)), .corrected(caret(99.75)))
    }

    func test_edgesOnePointApartMeetInTheMiddle() {
        XCTAssertEqual(decide(caret: caret(100), previous: character(endingAt: 101)), .corrected(caret(100.25)))
    }

    /// The constant belongs to exactly 2x. Subtracting it at 1x doubled the recorded misses, and no
    /// other scale (a third display density, a page the system scales) showed a bias to remove.
    func test_onlyExactly2xSubtractsAnything() {
        for scale: CGFloat? in [1, 1.5, 1.75, 2.5, 3, nil] {
            XCTAssertEqual(
                decide(caret: caret(100), previous: character(endingAt: 101), scale: scale),
                .corrected(caret(100.5)),
                "scale \(String(describing: scale))"
            )
        }
    }

    func test_theCaretBoxKeepsItsOwnLineAndHeight() {
        // A larger previous character on the same line: only x is taken from it.
        let tall = CGRect(x: 80, y: 496, width: 20, height: 28)
        XCTAssertEqual(decide(caret: caret(100), previous: tall), .corrected(caret(99.75)))
    }

    // MARK: - Edges that do not meet

    func test_rightToLeftTextKeepsTheCaretsOwnEdgeUntouched() {
        // The character is drawn to the right of the caret: its left edge is the caret, give or take
        // the rounding, and its right edge is one glyph away.
        for right: CGFloat in [107, 108, 109] {
            XCTAssertEqual(decide(caret: caret(100), previous: character(endingAt: right)), .corrected(caret(100)))
        }
    }

    /// "mixed " before a Hebrew word: the caret's box is at the far side of that word, 28 to 102pt from
    /// the space it follows. The host's previous-character edge was right in every recorded case.
    func test_whereTwoDirectionsMeetTheHostsCaretStays() {
        XCTAssertEqual(decide(caret: caret(139), previous: character(endingAt: 100, width: 5)), .keepHostAnswer)
        XCTAssertEqual(decide(caret: caret(100), previous: character(endingAt: 98.5)), .keepHostAnswer)
    }

    /// A sliver touches the caret on both sides, so its box cannot say which way the text runs: read as
    /// left-to-right, a right-to-left one put the caret a quarter point off at 2x.
    func test_aCharacterNoWiderThanTheRoundingLeavesTheHostsCaret() {
        XCTAssertEqual(decide(caret: caret(100), previous: character(endingAt: 101, width: 1)), .keepHostAnswer)
        XCTAssertEqual(decide(caret: caret(100), previous: character(endingAt: 100, width: 1)), .keepHostAnswer)
        XCTAssertEqual(decide(caret: caret(100), previous: character(endingAt: 101, width: 3)), .corrected(caret(100.25)))
    }

    func test_aCharacterWithoutWidthLeavesTheCaretsOwnEdge() {
        // The "i" of a joined "fi" has no box of its own to average with.
        XCTAssertEqual(decide(caret: caret(100), previous: character(endingAt: 100, width: 0)), .corrected(caret(100)))
    }

    // MARK: - One-line fields

    func test_onlyOneLineFieldsAtExactly1xKeepTheHostsCaret() {
        XCTAssertTrue(ChromiumCaretRounding.keepsHostCaret(inSingleLineField: true, displayScale: 1))
        XCTAssertFalse(ChromiumCaretRounding.keepsHostCaret(inSingleLineField: false, displayScale: 1))
        for scale: CGFloat? in [1.5, 2, 3, nil] {
            XCTAssertFalse(ChromiumCaretRounding.keepsHostCaret(inSingleLineField: true, displayScale: scale))
        }
    }

    // MARK: - Line starts and soft wraps

    func test_aPreviousCharacterOnAnotherLineAsksWhichLineTheMarkerIsOn() {
        XCTAssertEqual(decide(caret: caret(79, line: 1), previous: character(endingAt: 387)), .needsLineText)
    }

    func test_theStartOfASoftWrappedLineKeepsTheCaretsOwnEdge() {
        XCTAssertEqual(
            decide(caret: caret(79, line: 1), previous: character(endingAt: 387), lineText: .answered("")),
            .corrected(caret(79, line: 1))
        )
    }

    func test_theEndOfASoftWrappedLineMovesToTheEndOfThatLine() {
        let previous = character(endingAt: 387)
        let text = ChromiumCaretRounding.LineText.answered("the last words of a line")
        let caretBox = caret(79, line: 1)
        // One edge alone is half a point too far right at 2x, and exact at every other scale.
        XCTAssertEqual(decide(caret: caretBox, previous: previous, lineText: text), .corrected(caret(386.5)))
        XCTAssertEqual(decide(caret: caretBox, previous: previous, lineText: text, scale: 1), .corrected(caret(387)))
        XCTAssertEqual(decide(caret: caretBox, previous: previous, lineText: text, scale: 3), .corrected(caret(387)))
        XCTAssertEqual(decide(caret: caretBox, previous: previous, lineText: text, scale: 1.5), .corrected(caret(387)))
    }

    func test_theEndOfARightToLeftWrappedLineIsLeftToTheHost() {
        XCTAssertEqual(
            decide(caret: caret(387, line: 1), previous: character(endingAt: 100), lineText: .answered("שלום לכולם")),
            .keepHostAnswer
        )
    }

    func test_afterReturnTheCaretStaysOnItsNewLine() {
        // The previous character is the break: a box without width at the end of the line above, so the
        // line's text is not needed. Some hosts give the break a width, and its text says what it is.
        XCTAssertEqual(
            decide(caret: caret(79, line: 1), previous: character(endingAt: 240, width: 0)), .corrected(caret(79, line: 1))
        )
        XCTAssertEqual(
            decide(caret: caret(79, line: 1), previous: character(endingAt: 240), lineText: .answered("\n")),
            .corrected(caret(79, line: 1))
        )
    }

    // MARK: - Boxes wider than a caret

    func test_aBoxWiderThanTwoPointsIsLeftToTheHost() {
        // An empty line's box is the whole line, and the host's answer is already read as its left edge.
        XCTAssertEqual(decide(caret: caret(79, width: 320), previous: nil), .keepHostAnswer)
        XCTAssertEqual(decide(caret: caret(100, width: 2.5), previous: character(endingAt: 100)), .keepHostAnswer)
        XCTAssertEqual(decide(caret: caret(100, width: 2), previous: character(endingAt: 100)), .corrected(caret(99.75)))
    }

    // MARK: - Missing answers

    func test_withoutThePreviousBoxNothingIsCorrected() {
        XCTAssertEqual(decide(caret: caret(100), previous: nil), .keepHostAnswer)
        XCTAssertEqual(decide(caret: caret(100), previous: .zero), .keepHostAnswer)
    }

    func test_aBlockOfTextIsNotAPreviousCharacter() {
        let block = CGRect(x: 79, y: 440, width: 485, height: 142)
        XCTAssertEqual(decide(caret: caret(100), previous: block), .keepHostAnswer)
    }

    func test_anUnansweredLineKeepsTheHostsCaret() {
        XCTAssertEqual(
            decide(caret: caret(79, line: 1), previous: character(endingAt: 387), lineText: .unanswered), .keepHostAnswer
        )
    }

    func test_aCaretBoxWithoutHeightIsNoAnswer() {
        XCTAssertEqual(decide(caret: .zero, previous: character(endingAt: 100)), .keepHostAnswer)
    }
}
