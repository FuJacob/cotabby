import XCTest
@testable import Cotabby

/// The sampler turns the caret's own movement into a width sample of the host's real glyphs; these
/// cases are the ways a focus poll can lie about typing, each measured in a Chromium host.
final class CaretAdvanceSamplerTests: XCTestCase {
    private func observation(
        _ text: String,
        x: CGFloat,
        y: CGFloat = 100,
        caret: Int? = nil,
        positioned: Bool = true
    ) -> CaretAdvanceSampler.Observation {
        CaretAdvanceSampler.Observation(
            caretX: x,
            lineY: y,
            documentCaret: caret ?? text.count,
            precedingText: text,
            isPositioned: positioned
        )
    }

    /// Types `text` one character per poll at `advance` points each, starting after `prefix`.
    private func typed(_ text: String, after prefix: String, from x: CGFloat, advance: CGFloat, into sampler: inout CaretAdvanceSampler) -> CGFloat {
        var current = prefix
        var caretX = x
        sampler.observe(observation(current, x: caretX))
        for character in text {
            current.append(character)
            caretX += advance
            sampler.observe(observation(current, x: caretX))
        }
        return caretX
    }

    func testSameLineTypingAccumulatesIntoOneSample() {
        var sampler = CaretAdvanceSampler()
        _ = typed("the user writes", after: "make it pill, as", from: 500, advance: 7.5, into: &sampler)
        let sample = sampler.sample
        XCTAssertEqual(sample?.text, "the user writes")
        XCTAssertEqual(sample?.width ?? 0, 7.5 * 15, accuracy: 0.001)
    }

    func testNothingIsOfferedBeforeTheMinimumLength() {
        var sampler = CaretAdvanceSampler()
        _ = typed("the user wr", after: "as", from: 500, advance: 7.5, into: &sampler)
        XCTAssertNil(sampler.sample, "11 characters carry too much rounding to scale a face")
        _ = typed("i", after: "asthe user wr", from: 500 + 7.5 * 11, advance: 7.5, into: &sampler)
        XCTAssertEqual(sampler.sample?.text, "the user wri")
    }

    func testASampleNeverEndsOnASpaceBecauseALineEndSpaceMayHang() {
        var sampler = CaretAdvanceSampler()
        let x = typed("the user writes", after: "as", from: 500, advance: 7.5, into: &sampler)
        // The space at the end of the line advances nothing until the next letter arrives.
        sampler.observe(observation("asthe user writes ", x: x))
        XCTAssertEqual(sampler.sample?.text, "the user writes", "the running sample stays at the last letter")
        // The next letter carries the deferred space with it: the total is still right.
        sampler.observe(observation("asthe user writes a", x: x + 3.8 + 7.5))
        XCTAssertEqual(sampler.sample?.text, "the user writes a")
        XCTAssertEqual(sampler.sample?.width ?? 0, 7.5 * 16 + 3.8, accuracy: 0.001)
    }

    func testAKeystrokePublishedBeforeItsCaretIsCountedOnceTheCaretMoves() {
        // Chrome's contenteditable: a poll can show the new character in the text while the caret
        // box still sits where it was; the next poll moves the caret. Measured 2026-09-10: without
        // this, the first sample was one advance short and a 15px field rendered at 13.7.
        var sampler = CaretAdvanceSampler()
        var text = "as"; var x: CGFloat = 500
        sampler.observe(observation(text, x: x))
        for character in "the user writes" {
            text.append(character)
            sampler.observe(observation(text, x: x))          // text first, caret unmoved
            x += 7.5
            sampler.observe(observation(text, x: x))          // caret catches up
        }
        XCTAssertEqual(sampler.sample?.text, "the user writes")
        XCTAssertEqual(sampler.sample?.width ?? 0, 7.5 * 15, accuracy: 0.001)
        XCTAssertEqual(sampler.pendingCharacterCount, 0)
        // A character the caret never moved for is not in the sample.
        sampler.observe(observation(text + "x", x: x))
        XCTAssertEqual(sampler.sample?.text, "the user writes")
        XCTAssertEqual(sampler.pendingCharacterCount, 1)
    }

    /// The other order, measured in Chrome's contenteditable (2026-09-10): the caret box moves a
    /// poll before the keystroke's text. Read as an edit, it started the sample over and every
    /// chunk paid one character late; "i Sarah, thanks for s" measured 131.0 for 135.3.
    func testACaretThatMovesBeforeItsTextLendsItsAdvanceToThatText() {
        var sampler = CaretAdvanceSampler()
        var text = "H"; var x: CGFloat = 500
        sampler.observe(observation(text, x: x))
        for character in "i Sarah, thanks" {
            x += 7.5
            sampler.observe(observation(text, x: x, caret: text.count))   // caret first, text unmoved
            text.append(character)
            sampler.observe(observation(text, x: x))                      // text catches up
        }
        XCTAssertEqual(sampler.sample?.text, "i Sarah, thanks")
        XCTAssertEqual(sampler.sample?.width ?? 0, 7.5 * 15, accuracy: 0.001)
    }

    /// Only one poll's lead is the host's lag: a caret that moves twice with no text is not typing.
    func testACaretThatMovesTwiceWithoutTextStartsOver() {
        var sampler = CaretAdvanceSampler()
        let x = typed("the user writes", after: "as", from: 500, advance: 7.5, into: &sampler)
        XCTAssertNotNil(sampler.sample)
        sampler.observe(observation("asthe user writes", x: x + 7.5))
        XCTAssertNotNil(sampler.sample, "one move ahead of its text is held")
        sampler.observe(observation("asthe user writes", x: x + 15))
        XCTAssertNil(sampler.sample, "a second move with no text starts over")
    }

    /// A second move within rounding of none is no move: the lead already held still goes to the
    /// text that follows.
    func testRoundingJitterAfterAnEarlyCaretKeepsItsLead() {
        var sampler = CaretAdvanceSampler()
        let x = typed("the user writes", after: "as", from: 500, advance: 7.5, into: &sampler)
        sampler.observe(observation("asthe user writes", x: x + 7.5))
        sampler.observe(observation("asthe user writes", x: x + 7.505))
        sampler.observe(observation("asthe user writes!", x: x + 7.505))
        XCTAssertEqual(sampler.sample?.text, "the user writes!")
        XCTAssertEqual(sampler.sample?.width ?? 0, 7.5 * 16, accuracy: 0.001)
        XCTAssertEqual(sampler.pendingCharacterCount, 0)
    }

    func testAnIdlePollChangesNothing() {
        // Focus polls run every 80ms whether or not a key was pressed; a poll that saw no change
        // must not reset the evidence gathered so far.
        var sampler = CaretAdvanceSampler()
        let x = typed("the user writes", after: "as", from: 500, advance: 7.5, into: &sampler)
        for _ in 0..<5 {
            sampler.observe(observation("asthe user writes", x: x))
        }
        XCTAssertEqual(sampler.sample?.text, "the user writes")
        _ = typed(" more", after: "asthe user writes", from: x, advance: 7.5, into: &sampler)
        XCTAssertEqual(sampler.sample?.text, "the user writes more")
    }

    func testAnEstimatedCaretContributesNothing() {
        var sampler = CaretAdvanceSampler()
        sampler.observe(observation("as", x: 500, positioned: false))
        sampler.observe(observation("ast", x: 507.5, positioned: false))
        sampler.observe(observation("asth", x: 515, positioned: false))
        XCTAssertNil(sampler.sample)
        // A positioned caret after estimated ones has nothing positioned to pair with yet.
        sampler.observe(observation("asthe", x: 522.5))
        XCTAssertNil(sampler.sample)
    }

    func testEstimatedPollsBetweenPositionedOnesAreSkippedNotReset() {
        // CodeMirror alternates a run-aligned caret with an estimated one from poll to poll; the
        // positioned polls still describe one run of typing.
        var sampler = CaretAdvanceSampler()
        var text = "as"; var x: CGFloat = 500
        sampler.observe(observation(text, x: x))
        for (index, character) in "the user writes".enumerated() {
            text.append(character); x += 7.5
            sampler.observe(observation(text, x: x, positioned: index % 2 == 0))
        }
        XCTAssertNotNil(sampler.sample)
        XCTAssertEqual(sampler.sample?.width ?? 0, 7.5 * 15, accuracy: 0.001, "every skipped character's advance arrives with the next positioned poll")
    }

    func testABackspaceOrACaretMoveStartsOver() {
        var sampler = CaretAdvanceSampler()
        let x = typed("the user writes", after: "as", from: 500, advance: 7.5, into: &sampler)
        XCTAssertNotNil(sampler.sample)
        sampler.observe(observation("asthe user write", x: x - 7.5))
        XCTAssertNil(sampler.sample, "a backspace is not typing")
        _ = typed("s well, and so", after: "asthe user write", from: x - 7.5, advance: 7.5, into: &sampler)
        XCTAssertEqual(sampler.sample?.text, "s well, and so", "the new run is measured on its own")
    }

    func testANewLineStartsOver() {
        var sampler = CaretAdvanceSampler()
        _ = typed("the user writes", after: "as", from: 500, advance: 7.5, into: &sampler)
        // Enter: the caret drops to the next line and returns to the left edge.
        sampler.observe(observation("asthe user writes\n", x: 100, y: 80))
        sampler.observe(observation("asthe user writes\nA", x: 107.5, y: 80))
        XCTAssertNil(sampler.sample)
    }

    func testAPastedBlockIsNotAKeystroke() {
        var sampler = CaretAdvanceSampler()
        sampler.observe(observation("as", x: 500))
        sampler.observe(observation("as the user writes and then", x: 700))
        XCTAssertNil(sampler.sample)
    }

    func testASlidTextWindowStillReadsAsTyping() {
        // The snapshot carries only a bounded tail of the text; as it slides the old characters
        // fall off the front while the document caret keeps counting.
        var sampler = CaretAdvanceSampler()
        let window = String(repeating: "x", count: 40)
        var text = window
        var caret = 4000
        var x: CGFloat = 500
        sampler.observe(observation(text, x: x, caret: caret))
        for character in "the user writes" {
            text = String((text + String(character)).suffix(40))
            caret += 1
            x += 7.5
            sampler.observe(observation(text, x: x, caret: caret))
        }
        XCTAssertEqual(sampler.sample?.text, "the user writes")
    }

    func testChromiumsNonBreakingLineEndSpaceDoesNotBreakTheRun() {
        // Chromium stores the space typed at the end of a line as U+00A0 and turns it back into a
        // plain space when the next letter arrives; both polls describe the same typing.
        var sampler = CaretAdvanceSampler()
        sampler.observe(observation("asthe", x: 500))
        sampler.observe(observation("asthe\u{00A0}", x: 503.8))
        sampler.observe(observation("asthe user", x: 503.8 + 7.5 * 4))
        sampler.observe(observation("asthe user\u{00A0}", x: 503.8 + 7.5 * 4 + 3.8))
        sampler.observe(observation("asthe user writes", x: 500 + 3.8 * 2 + 7.5 * 10))
        XCTAssertEqual(sampler.sample?.text, " user writes")
        XCTAssertEqual(sampler.sample?.width ?? 0, 3.8 * 2 + 7.5 * 10, accuracy: 0.001)
    }

    func testOldChunksFallOffOnceTheSampleIsLongEnough() {
        var sampler = CaretAdvanceSampler()
        let long = "the quick brown fox jumps over the lazy dog again"
        _ = typed(long, after: "", from: 100, advance: 7.5, into: &sampler)
        let sample = sampler.sample
        XCTAssertEqual(sample?.text.count, CaretAdvanceSampler.maximumLength)
        XCTAssertEqual(sample?.text, String(long.suffix(CaretAdvanceSampler.maximumLength)))
        XCTAssertEqual(sample?.width ?? 0, 7.5 * CGFloat(CaretAdvanceSampler.maximumLength), accuracy: 0.001)
    }

    // MARK: - Chromium's rounding undone in some polls

    private func corrected(_ text: String, x: CGFloat, y: CGFloat = 100) -> CaretAdvanceSampler.Observation {
        var observation = observation(text, x: x, y: y)
        observation.isRoundingCorrected = true
        return observation
    }

    /// One query of a corrected field failed, so that poll's caret still carries Chromium's rounding.
    /// Its half point must not be read as text, and the run must not start over because of it.
    func testAPollThatMissedTheCorrectionIsSkipped() {
        var sampler = CaretAdvanceSampler()
        var text = "as"
        var x: CGFloat = 500
        sampler.observe(corrected(text, x: x))
        for (index, character) in "the user writes".enumerated() {
            text.append(character)
            x += 7.5
            sampler.observe(index == 6 ? observation(text, x: x + 0.5) : corrected(text, x: x))
        }
        XCTAssertEqual(sampler.sample?.text, "the user writes")
        XCTAssertEqual(sampler.sample?.width ?? 0, 7.5 * 15, accuracy: 0.001)
    }

    func testTheFirstCorrectedCaretStartsANewRun() {
        var sampler = CaretAdvanceSampler()
        let x = typed("the user", after: "as", from: 500, advance: 7.5, into: &sampler)
        var text = "asthe user"
        var caretX = x - 0.25
        sampler.observe(corrected(text, x: caretX))
        for character in " writes again" {
            text.append(character)
            caretX += 7.5
            sampler.observe(corrected(text, x: caretX))
        }
        XCTAssertEqual(sampler.sample?.text, " writes again", "nothing from before the correction is counted")
        XCTAssertEqual(sampler.sample?.width ?? 0, 7.5 * 13, accuracy: 0.001)
    }

    /// A few failed polls in a row are still failures: the run goes on once a corrected caret returns.
    func testSeveralMissedCorrectionsInARowAreStillSkipped() {
        var sampler = CaretAdvanceSampler()
        var text = "as"
        var x: CGFloat = 500
        sampler.observe(corrected(text, x: x))
        for (index, character) in "the user writes".enumerated() {
            text.append(character)
            x += 7.5
            let isMissed = (6..<6 + CaretAdvanceSampler.maximumMissedCorrections).contains(index)
            sampler.observe(isMissed ? observation(text, x: x + 0.5) : corrected(text, x: x))
        }
        XCTAssertEqual(sampler.sample?.text, "the user writes")
        XCTAssertEqual(sampler.sample?.width ?? 0, 7.5 * 15, accuracy: 0.001)
    }

    /// A one-line field whose window moves from a 2x to a 1x display is not corrected any more. Its
    /// old sample must not stay for good, and the new carets are measured on their own.
    func testAFieldThatStopsBeingCorrectedStartsOver() {
        var sampler = CaretAdvanceSampler()
        var text = "as"
        var x: CGFloat = 500
        sampler.observe(corrected(text, x: x))
        for character in "the user writes" {
            text.append(character)
            x += 7.5
            sampler.observe(corrected(text, x: x))
        }
        XCTAssertNotNil(sampler.sample)
        for _ in 0...CaretAdvanceSampler.maximumMissedCorrections {
            sampler.observe(observation(text, x: x + 0.5))
        }
        XCTAssertNil(sampler.sample)
        _ = typed(" and more text", after: text, from: x + 0.5, advance: 8, into: &sampler)
        XCTAssertEqual(sampler.sample?.text, " and more text")
        XCTAssertEqual(sampler.sample?.width ?? 0, 8 * 14, accuracy: 0.001)
    }

    /// The start of a wrapped row and the end of the row above are one text offset. A click from the
    /// first to the second is no caret ahead of its keystroke, whose advance the next text would claim.
    func testAClickToTheRowAboveAtAWrapLendsNoAdvance() {
        var sampler = CaretAdvanceSampler()
        var text = "a full row of text "
        sampler.observe(corrected(text, x: 100, y: 80))
        sampler.observe(corrected(text, x: 300, y: 100))
        for (index, character) in "the user writes".enumerated() {
            text.append(character)
            sampler.observe(corrected(text, x: 300 + 7.5 * CGFloat(index + 1), y: 100))
        }
        XCTAssertEqual(sampler.sample?.text, "the user writes")
        XCTAssertEqual(sampler.sample?.width ?? 0, 7.5 * 15, accuracy: 0.001)
    }

    func testAScrolledPageKeepsACorrectedSample() {
        var sampler = CaretAdvanceSampler()
        var text = "as"
        sampler.observe(corrected(text, x: 500))
        for (index, character) in "the user writes".enumerated() {
            text.append(character)
            sampler.observe(corrected(text, x: 500 + 7.5 * CGFloat(index + 1)))
        }
        sampler.observe(corrected(text, x: 500 + 7.5 * 15, y: 340))
        XCTAssertEqual(sampler.sample?.text, "the user writes")
    }
}
