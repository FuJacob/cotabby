import XCTest
@testable import Cotabby

/// Pins when a cursorless terminal is captured again: once on focus, then only while the user types,
/// and with a growing wait while measurements keep finding no cursor.
final class TerminalCursorCapturePacingTests: XCTestCase {
    private let typing: TimeInterval = 0.1
    private let idle: TimeInterval = 30

    func test_firstPollMeasuresEvenWithoutTyping() {
        let pacing = TerminalCursorCapturePacing()
        XCTAssertTrue(pacing.shouldCapture(at: 100, textLength: 10, secondsSinceKeyDown: idle))
    }

    func test_changingOutputDoesNotCaptureWhileTheUserIsNotTyping() {
        var pacing = measured(at: 100, textLength: 10)
        for step in 1...20 {
            let time = 100 + Double(step) * 0.5
            XCTAssertFalse(
                pacing.shouldCapture(at: time, textLength: 10 + step, secondsSinceKeyDown: idle),
                "An agent's output redrawing the screen is not a reason to capture"
            )
        }
        pacing.noteCaptureFailed()
        XCTAssertFalse(pacing.shouldCapture(at: 200, textLength: 99, secondsSinceKeyDown: idle))
    }

    func test_typingCapturesOnChangeAfterTheMinimumInterval() {
        let pacing = measured(at: 100, textLength: 10)
        XCTAssertFalse(pacing.shouldCapture(at: 100.2, textLength: 11, secondsSinceKeyDown: typing))
        XCTAssertTrue(pacing.shouldCapture(at: 100.25, textLength: 11, secondsSinceKeyDown: typing))
    }

    func test_typingWithUnchangedTextRefreshesOnlyAStaleFix() {
        let pacing = measured(at: 100, textLength: 10)
        XCTAssertFalse(pacing.shouldCapture(at: 100.9, textLength: 10, secondsSinceKeyDown: typing))
        XCTAssertTrue(
            pacing.shouldCapture(at: 101.1, textLength: 10, secondsSinceKeyDown: typing),
            "An arrow key moves the cursor without changing the text"
        )
    }

    func test_missedCursorBacksOffAndOneSuccessResets() {
        var pacing = TerminalCursorCapturePacing()
        var time: TimeInterval = 100
        var waits: [TimeInterval] = []
        for _ in 0..<6 {
            pacing.noteCaptureStarted(at: time, textLength: 10)
            pacing.noteCaptureFailed()
            waits.append(pacing.restInterval)
            XCTAssertFalse(pacing.shouldCapture(
                at: time + pacing.restInterval - 0.01, textLength: 11, secondsSinceKeyDown: typing
            ))
            time += pacing.restInterval
            XCTAssertTrue(pacing.shouldCapture(at: time, textLength: 11, secondsSinceKeyDown: typing))
        }
        XCTAssertEqual(waits, [0.5, 1, 2, 4, 8, 8])

        pacing.noteCaptureStarted(at: time, textLength: 11)
        pacing.noteCaptureSucceeded(at: time)
        XCTAssertEqual(pacing.restInterval, TerminalCursorCapturePacing.minimumInterval)
    }

    func test_aKeyPressedDuringTheFailureWaitIsStillMeasuredWhenItEnds() {
        var pacing = TerminalCursorCapturePacing()
        for _ in 0..<4 {
            pacing.noteCaptureStarted(at: 100, textLength: 10)
            pacing.noteCaptureFailed()
        }
        XCTAssertEqual(pacing.restInterval, 4)
        // The last key lands at 100.7, inside the wait; at 104 it is already older than the typing window.
        XCTAssertFalse(pacing.shouldCapture(at: 103.9, textLength: 11, secondsSinceKeyDown: 3.2))
        XCTAssertTrue(pacing.shouldCapture(at: 104, textLength: 11, secondsSinceKeyDown: 3.3))

        // That one attempt settles it: a further miss with no new key is not retried.
        pacing.noteCaptureStarted(at: 104, textLength: 11)
        pacing.noteCaptureFailed()
        XCTAssertFalse(pacing.shouldCapture(at: 120, textLength: 12, secondsSinceKeyDown: 19.3))
    }

    func test_aFixIsDroppedWhenTheTextMovesOnWithoutTyping() {
        let pacing = measured(at: 100, textLength: 10)
        XCTAssertTrue(pacing.trustsFix(textLength: 10, secondsSinceKeyDown: idle))
        XCTAssertFalse(
            pacing.trustsFix(textLength: 60, secondsSinceKeyDown: idle),
            "Output nobody typed moves the cursor, and nothing will measure it again"
        )
        XCTAssertTrue(
            pacing.trustsFix(textLength: 11, secondsSinceKeyDown: typing),
            "While typing, the next measurement is already on its way"
        )
    }

    private func measured(at time: TimeInterval, textLength: Int) -> TerminalCursorCapturePacing {
        var pacing = TerminalCursorCapturePacing()
        pacing.noteCaptureStarted(at: time, textLength: textLength)
        pacing.noteCaptureSucceeded(at: time)
        return pacing
    }
}
