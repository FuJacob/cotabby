import XCTest
@testable import Cotabby

/// Pins how soon a pixel capture is tried again after captures fail: at once while nothing has
/// failed, then after a doubling wait capped at a few seconds, and at once again after a success.
final class PixelCaptureRetryPolicyTests: XCTestCase {
    func test_capturesFreelyUntilOneFails() {
        let policy = PixelCaptureRetryPolicy()
        XCTAssertTrue(policy.allowsCapture(at: 0))
        XCTAssertTrue(policy.allowsCapture(at: 100))
        XCTAssertEqual(policy.backoff, 0)
    }

    func test_failuresInARowDoubleTheWaitUpToTheCap() {
        var policy = PixelCaptureRetryPolicy()
        var time: TimeInterval = 100
        var waits: [TimeInterval] = []
        for _ in 0..<7 {
            policy.noteFailure(at: time)
            waits.append(policy.backoff)
            XCTAssertFalse(
                policy.allowsCapture(at: time + policy.backoff - 0.01),
                "A keystroke inside the wait must not capture again"
            )
            time += policy.backoff
            XCTAssertTrue(policy.allowsCapture(at: time))
        }
        XCTAssertEqual(waits, [0.5, 1, 2, 4, 8, 8, 8])
    }

    func test_oneSuccessResetsTheWait() {
        var policy = PixelCaptureRetryPolicy()
        for step in 0..<5 {
            policy.noteFailure(at: Double(step) * 10)
        }
        policy.noteSuccess()
        XCTAssertEqual(policy.consecutiveFailures, 0)
        XCTAssertTrue(policy.allowsCapture(at: 40.01))
        policy.noteFailure(at: 50)
        XCTAssertEqual(policy.backoff, PixelCaptureRetryPolicy.firstBackoff)
    }
}
