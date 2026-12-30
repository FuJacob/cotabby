import Foundation
import XCTest
@testable import Cotabby

/// `TerminalCursorSchedule`: when a capture is due, and from when the terminal's text can be believed.
/// Times are uptimes in seconds; the last key is at 100 unless a test says otherwise.
final class TerminalCursorScheduleTests: XCTestCase {
    private func schedule(owesCapture: Bool = true) -> TerminalCursorSchedule {
        var schedule = TerminalCursorSchedule()
        schedule.noteInput(at: 100, owesCapture: owesCapture)
        return schedule
    }

    func test_nothingIsDueBeforeAnyKey() {
        XCTAssertNil(TerminalCursorSchedule().nextCaptureAt)
        XCTAssertNil(TerminalCursorSchedule().textIsCurrentFrom)
    }

    func test_aPauseGetsOneCaptureAndOneRetryAWholeBlinkLater() throws {
        var schedule = schedule()
        XCTAssertEqual(try XCTUnwrap(schedule.nextCaptureAt), 100.3, accuracy: 0.001)
        // A capture that started a little late must not push the retry another blink away.
        schedule.noteCapture(at: 100.35)
        XCTAssertEqual(try XCTUnwrap(schedule.nextCaptureAt), 101.5, accuracy: 0.001)
        schedule.noteCapture(at: 101.5)
        XCTAssertNil(schedule.nextCaptureAt, "two captures are all a pause is worth")
    }

    func test_eachKeyStartsThePauseOver() throws {
        var schedule = schedule()
        schedule.noteInput(at: 100.2, owesCapture: true)
        XCTAssertEqual(try XCTUnwrap(schedule.nextCaptureAt), 100.5, accuracy: 0.001)
    }

    func test_aKeyThatLeavesTheLineUnknownOwesNoCapture() {
        XCTAssertNil(schedule(owesCapture: false).nextCaptureAt)
        var cancelled = schedule()
        cancelled.cancel()
        XCTAssertNil(cancelled.nextCaptureAt)
    }

    /// Ghostty answers from a copy of its text up to half a second old.
    func test_textIsBelievedOnlyOnceNoCopyFromBeforeTheKeyIsLeft() throws {
        let textIsCurrentFrom = try XCTUnwrap(schedule().textIsCurrentFrom)
        XCTAssertGreaterThan(textIsCurrentFrom, 100.5)
        XCTAssertLessThan(textIsCurrentFrom, 101, "still a short pause")
    }

    /// The bound the feature states: however the user types, at most 55 captures in any minute.
    func test_noWayOfTypingTakesMoreThan55CapturesAMinute() {
        for pause in stride(from: 0.05, through: 3, by: 0.05) {
            var schedule = TerminalCursorSchedule()
            var captures: [TimeInterval] = []
            var key: TimeInterval = 100
            while key < 280 {
                schedule.noteInput(at: key, owesCapture: true)
                key += pause
                while let due = schedule.nextCaptureAt, due < key {
                    schedule.noteCapture(at: due)
                    captures.append(due)
                }
            }
            let busiestMinute = captures.map { start in captures.filter { (start..<(start + 60)).contains($0) }.count }.max() ?? 0
            XCTAssertLessThanOrEqual(busiestMinute, 55, "a key every \(pause) s")
        }
    }

    func test_theBoundHoldsAcrossTabs() throws {
        var schedule = schedule()
        schedule.noteCapture(at: 100.3)
        // Another tab: what was owed is dropped, but not the time of the last capture.
        schedule.cancel()
        schedule.noteInput(at: 100.4, owesCapture: true)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(schedule.nextCaptureAt), 100.3 + TerminalCursorSchedule.minimumCaptureInterval)
    }
}
