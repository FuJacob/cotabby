import CoreGraphics
import XCTest
@testable import Cotabby

/// The boxes here have the shapes Chromium answered in recorded fields: whole-point edges, a
/// zero-width caret, one line box per visual line. Cocoa coordinates, so the line above has the
/// larger y. Accuracy matters to a quarter of a point, so every expected x is exact.
@MainActor
final class ChromiumCaretRoundingTests: XCTestCase {
    private let caret = CGRect(x: 100, y: 500, width: 0, height: 18)

    /// The previous character's box, given by the edge that touches the caret in left-to-right text.
    private func character(endingAt right: CGFloat, width: CGFloat = 8, raisedBy rise: CGFloat = 0, height: CGFloat = 18) -> CGRect {
        CGRect(x: right - width, y: 500 + rise, width: width, height: height)
    }

    private func caretX(caret: CGRect? = nil, previous: CGRect) -> CGFloat? {
        ChromiumCaretRounding.caretX(caretBox: caret ?? self.caret, previousCharacterBox: previous)
    }

    // MARK: - Two edges of one position

    func test_theCaretIsTheMiddleOfTheTwoEdgesLessTheSteadyQuarterPoint() {
        XCTAssertEqual(caretX(previous: character(endingAt: 100)), 99.75)
        XCTAssertEqual(caretX(previous: character(endingAt: 101)), 100.25)
        // Line boxes are rounded outwards as well, so the two may differ by a point up and down.
        XCTAssertEqual(caretX(previous: character(endingAt: 101, raisedBy: -1, height: 20)), 100.25)
        XCTAssertEqual(caretX(caret: CGRect(x: 100, y: 500, width: 2, height: 18), previous: character(endingAt: 101)), 100.25)
    }

    /// The whole of what a wrong decision can cost: whichever edge the host's caret was taken from, the
    /// corrected one is less than a point away.
    func test_noCorrectionMovesTheCaretMoreThanThreeQuartersOfAPoint() throws {
        for right in stride(from: CGFloat(100), through: 101, by: 0.125) {
            let corrected = try XCTUnwrap(caretX(previous: character(endingAt: right)))
            XCTAssertLessThanOrEqual(abs(corrected - right), 0.75, "previous edge at \(right)")
            XCTAssertLessThanOrEqual(abs(corrected - caret.minX), 0.75, "previous edge at \(right)")
        }
    }

    /// `CaretLagPolicy` hides a suggestion whose caret is within a point of its line's start behind text.
    /// The narrowest character the rule accepts, first on its line, must not end up there.
    func test_aCorrectedCaretIsNeverTakenForOneThatLagsItsText() throws {
        for right: CGFloat in [100, 101] {
            let first = CGRect(x: 98, y: 500, width: right - 98, height: 18)
            let corrected = try XCTUnwrap(caretX(previous: first))
            XCTAssertGreaterThan(corrected - first.minX, CaretLagPolicy.edgeTolerance)
        }
    }

    // MARK: - Another line, or text of another size

    func test_aCaretOnAnotherLineThanThePreviousCharacterIsLeftAlone() {
        // The start of a soft-wrapped row, 24pt below the row the previous character ends.
        XCTAssertNil(caretX(previous: character(endingAt: 387, raisedBy: 24)))
        // Even where the row above happens to end right over the caret, and rows so tight that their
        // boxes overlap by more than half (24pt boxes every 10pt).
        XCTAssertNil(caretX(previous: character(endingAt: 100, raisedBy: 24)))
        let tightCaret = CGRect(x: 100, y: 500, width: 0, height: 24)
        XCTAssertNil(caretX(caret: tightCaret, previous: character(endingAt: 100, raisedBy: 10, height: 24)))
    }

    func test_raisedLoweredAndDifferentlySizedTextIsLeftAlone() {
        XCTAssertNil(caretX(previous: character(endingAt: 100, raisedBy: 7, height: 12)), "raised")
        XCTAssertNil(caretX(previous: character(endingAt: 100, raisedBy: -4, height: 12)), "lowered")
        XCTAssertNil(caretX(previous: character(endingAt: 100, raisedBy: -4, height: 28)), "larger")
        XCTAssertNil(caretX(previous: CGRect(x: 79, y: 440, width: 21, height: 142)), "a block of text")
    }

    // MARK: - Edges that are not one position

    func test_edgesThatOutwardRoundingCannotExplainAreLeftAlone() {
        XCTAssertNil(caretX(previous: character(endingAt: 101.5)))
        XCTAssertNil(caretX(previous: character(endingAt: 99.5)), "rounding never moves the previous edge left of the caret")
        // "mixed " before a Hebrew word: the caret's box is at the far side of that word, 28 to 102pt off.
        XCTAssertNil(caretX(previous: character(endingAt: 61, width: 5)))
    }

    func test_rightToLeftTextIsLeftAlone() {
        // The character before the caret is drawn to its right.
        for right: CGFloat in [102, 107, 108, 109] {
            XCTAssertNil(caretX(previous: CGRect(x: 100, y: 500, width: right - 100, height: 18)))
        }
    }

    func test_aCharacterThatTouchesTheCaretOnBothSidesIsLeftAlone() {
        XCTAssertNil(caretX(previous: character(endingAt: 101, width: 1)))
        XCTAssertNil(caretX(previous: character(endingAt: 100, width: 1)))
        XCTAssertNil(caretX(previous: character(endingAt: 101, width: 2)))
        XCTAssertNil(caretX(previous: character(endingAt: 100, width: 0)), "the \"i\" of a joined \"fi\"")
        XCTAssertEqual(caretX(previous: character(endingAt: 101, width: 3)), 100.25)
    }

    // MARK: - Boxes that are no caret

    func test_aBoxThatIsNoInsertionPointIsLeftAlone() {
        XCTAssertNil(caretX(caret: CGRect(x: 100, y: 500, width: 320, height: 18), previous: character(endingAt: 100)), "an empty line")
        XCTAssertNil(caretX(caret: CGRect(x: 100, y: 500, width: 2.5, height: 18), previous: character(endingAt: 100)))
        XCTAssertNil(caretX(caret: .zero, previous: .zero))
    }
}
