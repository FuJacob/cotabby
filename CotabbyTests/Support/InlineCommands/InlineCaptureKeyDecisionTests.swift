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

        XCTAssertEqual(handoff.answerActiveTap(for: tab) { .pass }, .consume, "no forecast for a key already seen")
        XCTAssertNil(handoff.takeAnswer(for: tab.keyCode), "nothing is left for the next press")
        XCTAssertEqual(handoff.answerActiveTap(for: tab) { nil }, .notHandled)
    }

    func test_tapFirst_theObserverLearnsWhatTheTapDidOnce() {
        for (forecast, consumed) in [(InlineCaptureKeyForecast.consume, true), (.consumeAndClose, true), (.pass, false)] {
            var handoff = InlineCaptureKeyHandoff()
            XCTAssertEqual(handoff.answerActiveTap(for: tab) { forecast }, consumed ? .consume : .passThrough)

            XCTAssertNil(handoff.takeAnswer(for: escape.keyCode), "an earlier key still on its way to the observer")
            XCTAssertEqual(handoff.takeAnswer(for: tab.keyCode), consumed)
            XCTAssertNil(handoff.takeAnswer(for: tab.keyCode))
        }
    }

    /// While the observer is behind, a key is swallowed only if nothing before it can change the capture.
    func test_tapSeveralKeysAhead_swallowsOnlyWhatIsCertain() {
        let cases: [(earlier: InlineCaptureKeyForecast, next: InputMonitorAcceptTapDecision)] = [
            (.consume, .consume), (.consumeAndClose, .passThrough), (.pass, .passThrough)
        ]
        for (earlier, next) in cases {
            var handoff = InlineCaptureKeyHandoff()
            _ = handoff.answerActiveTap(for: escape) { earlier }
            XCTAssertEqual(handoff.answerActiveTap(for: tab) { .consumeAndClose }, next, "after \(earlier)")

            XCTAssertEqual(handoff.takeAnswer(for: escape.keyCode), earlier != .pass)
            XCTAssertEqual(handoff.appIsAhead, next == .passThrough)
            XCTAssertEqual(handoff.takeAnswer(for: tab.keyCode), next == .consume)
            XCTAssertFalse(handoff.appIsAhead)
        }
    }

    func test_answersForKeysTheObserverMissedAreDropped() {
        var handoff = InlineCaptureKeyHandoff()
        _ = handoff.answerActiveTap(for: escape) { .pass }
        _ = handoff.answerActiveTap(for: tab) { .pass }
        XCTAssertEqual(handoff.takeAnswer(for: tab.keyCode), false)
        XCTAssertEqual(handoff, InlineCaptureKeyHandoff())
    }

    func test_withoutACapture_nothingIsRemembered() {
        var handoff = InlineCaptureKeyHandoff()
        XCTAssertEqual(handoff.answerActiveTap(for: tab) { nil }, .notHandled)
        XCTAssertEqual(handoff, InlineCaptureKeyHandoff())
    }

    func test_resetForgetsBothVerdicts() {
        var handoff = InlineCaptureKeyHandoff()
        handoff.record(InlineCaptureKeyDecision(keyCode: 48, consume: true))
        _ = handoff.answerActiveTap(for: escape) { .consume }
        handoff.reset()
        XCTAssertEqual(handoff, InlineCaptureKeyHandoff())
    }
}
