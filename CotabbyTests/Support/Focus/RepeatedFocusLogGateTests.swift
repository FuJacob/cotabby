import XCTest
@testable import Cotabby

final class RepeatedFocusLogGateTests: XCTestCase {
    func test_firstOccurrenceIsLogged() {
        let gate = RepeatedFocusLogGate(repeatInterval: 60, now: { 0 })
        let decision = gate.allow("loginwindow:missing")
        XCTAssertTrue(decision.shouldLog)
        XCTAssertEqual(decision.suppressedCount, 0)
    }

    func test_identicalRepeatsAreSuppressedUntilTheIntervalElapses() {
        var now: TimeInterval = 0
        let gate = RepeatedFocusLogGate(repeatInterval: 60, now: { now })

        XCTAssertTrue(gate.allow("slack:AXGroup").shouldLog)
        XCTAssertFalse(gate.allow("slack:AXGroup").shouldLog)
        XCTAssertFalse(gate.allow("slack:AXGroup").shouldLog)

        let suppressed = gate.allow("slack:AXGroup")
        XCTAssertFalse(suppressed.shouldLog)
        XCTAssertEqual(suppressed.suppressedCount, 3)

        now = 60
        let reminder = gate.allow("slack:AXGroup")
        XCTAssertTrue(reminder.shouldLog)
        XCTAssertEqual(reminder.suppressedCount, 3)
    }

    func test_aChangedKeyIsLoggedImmediately() {
        var now: TimeInterval = 0
        let gate = RepeatedFocusLogGate(repeatInterval: 60, now: { now })

        XCTAssertTrue(gate.allow("slack:AXGroup").shouldLog)
        _ = gate.allow("slack:AXGroup")
        _ = gate.allow("slack:AXGroup")

        now = 5
        let changed = gate.allow("vivaldi:AXButton")
        XCTAssertTrue(changed.shouldLog)
        XCTAssertEqual(changed.suppressedCount, 2)
    }
}
