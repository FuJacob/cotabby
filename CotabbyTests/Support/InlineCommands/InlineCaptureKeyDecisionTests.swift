import CoreGraphics
import XCTest
@testable import Cotabby

/// Tests for the hand-off between the observer and the active tap: one verdict per key press, and only
/// for the key it was made for.
@MainActor
final class InlineCaptureKeyDecisionTests: XCTestCase {
    private let tab = InputMonitorKeyEvent(keyCode: 48)
    private let escape = InputMonitorKeyEvent(keyCode: 53)

    func test_matchingKey_reportsConsumeOrPassThrough() {
        XCTAssertEqual(InlineCaptureKeyDecision(keyCode: 48, consume: true).tapDecision(for: tab), .consume)
        XCTAssertEqual(InlineCaptureKeyDecision(keyCode: 48, consume: false).tapDecision(for: tab), .passThrough)
    }

    func test_differentKey_hasNoVerdict() {
        XCTAssertNil(InlineCaptureKeyDecision(keyCode: 48, consume: true).tapDecision(for: escape))
    }

    // MARK: - Hand-off

    func test_observerFirst_theTapGetsItsVerdictOnce() {
        var handoff = InlineCaptureKeyHandoff()
        XCTAssertNil(handoff.takeAnswer(for: tab.keyCode), "the tap has not been asked yet")
        handoff.record(InlineCaptureKeyDecision(keyCode: 48, consume: true))

        XCTAssertEqual(handoff.answerActiveTap(for: tab) { false }, .consume, "no forecast for a key already seen")
        XCTAssertNil(handoff.takeAnswer(for: tab.keyCode), "nothing is left for the next press")
        XCTAssertEqual(handoff.answerActiveTap(for: tab) { nil }, .notHandled)
    }

    func test_tapFirst_theObserverLearnsWhatTheTapDidOnce() {
        for (consume, expected) in [(true, InputMonitorAcceptTapDecision.consume), (false, .passThrough)] {
            var handoff = InlineCaptureKeyHandoff()
            XCTAssertEqual(handoff.answerActiveTap(for: tab) { consume }, expected)

            XCTAssertNil(handoff.takeAnswer(for: escape.keyCode), "an earlier key still on its way to the observer")
            XCTAssertEqual(handoff.takeAnswer(for: tab.keyCode), consume)
            XCTAssertNil(handoff.takeAnswer(for: tab.keyCode))
        }
    }

    func test_withoutACapture_nothingIsRemembered() {
        var handoff = InlineCaptureKeyHandoff()
        XCTAssertEqual(handoff.answerActiveTap(for: tab) { nil }, .notHandled)
        XCTAssertEqual(handoff, InlineCaptureKeyHandoff())
    }

    func test_resetForgetsBothVerdicts() {
        var handoff = InlineCaptureKeyHandoff()
        handoff.record(InlineCaptureKeyDecision(keyCode: 48, consume: true))
        _ = handoff.answerActiveTap(for: escape) { true }
        handoff.reset()
        XCTAssertEqual(handoff, InlineCaptureKeyHandoff())
    }
}
