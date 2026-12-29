import XCTest
@testable import Cotabby

/// Rules for reading a host's zero-length caret box, fed with boxes shaped like the ones real text
/// views answer. Accessibility coordinates throughout: a larger y is lower on the screen.
final class ZeroLengthCaretClassifierTests: XCTestCase {
    /// The letter at x 100 on a line whose top is at y 200, 17pt tall.
    private let letter = CGRect(x: 100, y: 200, width: 8, height: 17)

    private func caret(top: CGFloat, height: CGFloat = 17, x: CGFloat = 100, width: CGFloat = 0) -> CGRect {
        CGRect(x: x, y: top, width: width, height: height)
    }

    private func verdict(_ caretBox: CGRect, _ characterBox: CGRect) -> ZeroLengthCaretVerdict? {
        ZeroLengthCaretClassifier.witness(caretBox: caretBox, characterBox: characterBox)?.verdict
    }

    // MARK: - One witness

    func test_witness_tellsAShiftedHostFromAllOthers() {
        XCTAssertEqual(verdict(caret(top: 200), letter), .honest)
        XCTAssertEqual(verdict(caret(top: 183), letter), .shifted)
        XCTAssertEqual(verdict(caret(top: 217), letter), .unknown, "a line too low")
        XCTAssertEqual(verdict(caret(top: 191.5), letter), .unknown, "half a line off is not repaired by a whole one")
        XCTAssertEqual(verdict(caret(top: 166), letter), .unknown, "nor is two lines off")
    }

    /// The caret of a right-to-left character stands at its right edge.
    func test_witness_acceptsEitherSideOfTheCharacter() {
        XCTAssertEqual(verdict(caret(top: 183, x: 108), letter), .shifted)
    }

    /// A magnified view scales the box's position but not its height: at 1.5x a 17pt line is painted
    /// 25.5pt tall and reported 17pt tall, its bottom edge still at the painted caret's top.
    func test_magnifiedView_isCorrectedInPositionAndHeight() throws {
        let painted = CGRect(x: 100, y: 200, width: 12, height: 25.5)
        let finding = try XCTUnwrap(
            ZeroLengthCaretClassifier.witness(caretBox: caret(top: 183), characterBox: painted)
        )

        XCTAssertEqual(finding.verdict, .shifted)
        XCTAssertEqual(finding.heightScale, 1.5, accuracy: 0.001)
        XCTAssertEqual(
            ZeroLengthCaretClassifier.correctedBox(caret(top: 208.5, x: 40), finding: finding),
            CGRect(x: 40, y: 225.5, width: 0, height: 25.5)
        )
    }

    /// An emoji on a 14pt system font line set at 0.8 in TextKit 1 (boxes read from a real view). The
    /// line is a line off, but the caret box is 13.6pt tall and the text is laid out in 17.9: undoing
    /// the shift alone would draw the ghost 3.4pt below the text.
    func test_tightLine_isNoWitness() {
        let emoji = CGRect(x: 100, y: 196.6, width: 20.25, height: 17)

        XCTAssertNil(ZeroLengthCaretClassifier.witness(caretBox: caret(top: 186.4, height: 13.6), characterBox: emoji))
    }

    /// The same at 0.9 with an ideograph, whose ink happens to start at the line's top edge. Only its
    /// side, 0.2pt before its own caret, tells the ink from a line box.
    func test_inkBoxThatMeetsTheCaret_isNoWitness() {
        let ideograph = CGRect(x: 99.8, y: 200, width: 14.1, height: 15.46)

        XCTAssertNil(ZeroLengthCaretClassifier.witness(caretBox: caret(top: 184.7, height: 15.3), characterBox: ideograph))
    }

    func test_unusableBoxes_areNoWitnesses() {
        XCTAssertNil(verdict(caret(top: 183), CGRect(x: 100, y: 200, width: 0, height: 17)), "a space past the margin")
        XCTAssertNil(verdict(caret(top: 183), .zero))
        XCTAssertNil(verdict(caret(top: 183, height: 0), letter))
        XCTAssertNil(verdict(caret(top: 183, width: 300), letter), "a line fragment is not a caret")
        XCTAssertNil(verdict(caret(top: .nan), letter))
        XCTAssertNil(verdict(caret(top: 183), CGRect(x: 100, y: CGFloat.infinity, width: 8, height: 17)))
    }

    func test_isSameLineHeight() {
        XCTAssertTrue(ZeroLengthCaretClassifier.isSameLineHeight(caret(top: 183), caret(top: 40, height: 17.2)))
        XCTAssertFalse(ZeroLengthCaretClassifier.isSameLineHeight(caret(top: 183), caret(top: 40, height: 15.3)), "0.9 of it")
        XCTAssertFalse(ZeroLengthCaretClassifier.isSameLineHeight(caret(top: 183), caret(top: 40, height: 28)), "a heading")
        XCTAssertFalse(ZeroLengthCaretClassifier.isSameLineHeight(caret(top: 183), caret(top: 40, height: .nan)))
    }

    // MARK: - Two witnesses

    func test_finding_needsAgreement() {
        let shifted = ZeroLengthCaretFinding(verdict: .shifted, heightScale: 1)
        let honest = ZeroLengthCaretFinding(verdict: .honest, heightScale: 1)

        XCTAssertNil(ZeroLengthCaretClassifier.finding(from: []))
        XCTAssertEqual(ZeroLengthCaretClassifier.finding(from: [shifted]), shifted)
        XCTAssertEqual(ZeroLengthCaretClassifier.finding(from: [shifted, shifted]), shifted)
        XCTAssertEqual(ZeroLengthCaretClassifier.finding(from: [shifted, honest])?.verdict, .unknown)
    }

    /// Characters that agree on the line but not on the height leave the ghost's baseline unproven.
    func test_finding_needsAgreementOnTheHeightToo() {
        let scaled = ZeroLengthCaretFinding(verdict: .shifted, heightScale: 1.5)
        let plain = ZeroLengthCaretFinding(verdict: .shifted, heightScale: 1)

        XCTAssertEqual(ZeroLengthCaretClassifier.finding(from: [scaled, plain])?.verdict, .unknown)
    }

    // MARK: - Correction

    func test_correctedBox_movesOnlyAProvenShift() {
        func corrected(_ box: CGRect, _ verdict: ZeroLengthCaretVerdict) -> CGRect? {
            ZeroLengthCaretClassifier.correctedBox(box, finding: ZeroLengthCaretFinding(verdict: verdict, heightScale: 1))
        }

        XCTAssertEqual(corrected(caret(top: 183), .shifted), caret(top: 200))
        XCTAssertNil(corrected(caret(top: 200), .honest), "left to the caller's line queries")
        XCTAssertNil(corrected(caret(top: 183), .unknown), "an unproven box is never moved")
        XCTAssertNil(corrected(caret(top: 183, width: 300), .shifted))
    }

    func test_isOnLaterLine() {
        XCTAssertTrue(ZeroLengthCaretClassifier.isOnLaterLine(caret(top: 217), thanBreakAt: caret(top: 200)))
        XCTAssertFalse(ZeroLengthCaretClassifier.isOnLaterLine(caret(top: 200), thanBreakAt: caret(top: 200)))
    }
}
