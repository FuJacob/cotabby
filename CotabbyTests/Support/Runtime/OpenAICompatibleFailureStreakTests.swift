import XCTest
@testable import Cotabby

/// Pins when Cotabby stops sending requests an endpoint keeps refusing, and which failures never
/// count toward that.
final class OpenAICompatibleFailureStreakTests: XCTestCase {
    func test_pausesOnlyAfterTheSameRefusalRepeats() {
        var streak = OpenAICompatibleFailureStreak()
        streak.recordFailure(signature: "401 bad key")
        streak.recordFailure(signature: "401 bad key")
        XCTAssertFalse(streak.isPaused)
        streak.recordFailure(signature: "404 no model")
        XCTAssertEqual(streak.count, 1, "A different refusal starts a new streak")
        streak.recordFailure(signature: "404 no model")
        streak.recordFailure(signature: "404 no model")
        XCTAssertTrue(streak.isPaused)

        streak.reset()
        XCTAssertFalse(streak.isPaused)
    }

    func test_failuresThatMayClearUpBreakTheStreak() {
        var streak = OpenAICompatibleFailureStreak()
        streak.recordFailure(signature: "401 bad key")
        streak.recordFailure(signature: "401 bad key")
        streak.recordFailure(signature: nil)
        XCTAssertEqual(streak.count, 0)
    }

    func test_refusalSignature_coversClientErrorsExceptTimeoutsAndRateLimits() {
        func signature(_ status: Int) -> String? {
            OpenAICompatibleFailureStreak.refusalSignature(
                for: OpenAICompatibleClientError.server(.init(statusCode: status, message: "m"))
            )
        }
        XCTAssertEqual(signature(400), "400 m")
        XCTAssertEqual(signature(401), "401 m")
        XCTAssertEqual(signature(404), "404 m")
        XCTAssertNil(signature(408))
        XCTAssertNil(signature(429))
        XCTAssertNil(signature(500))
        XCTAssertNil(OpenAICompatibleFailureStreak.refusalSignature(for: URLError(.timedOut)))
    }
}
