@testable import Cotabby
import XCTest

final class TypingHistoryRebuildScheduleTests: XCTestCase {
    private let start = ContinuousClock.now

    private func at(_ seconds: Double) -> ContinuousClock.Instant {
        start + .milliseconds(Int(seconds * 1_000))
    }

    private func makeSchedule() -> TypingHistoryRebuildSchedule {
        TypingHistoryRebuildSchedule(debounce: .seconds(2), maximumDelay: .seconds(10))
    }

    func test_aDebouncedRequestWaitsForTheDebounce() {
        var schedule = makeSchedule()

        XCTAssertEqual(schedule.request(.debounced, now: at(0)), .wake(at: at(2)))
        XCTAssertEqual(schedule.wake(now: at(1.5)), .wake(at: at(2)), "An early wake-up re-arms")
        XCTAssertEqual(schedule.wake(now: at(2)), .startRebuild(coalescedRequests: 1))
        XCTAssertTrue(schedule.isRebuilding)
    }

    func test_aBurstOfFieldSwitchesCostsOneRebuild() {
        var schedule = makeSchedule()

        _ = schedule.request(.debounced, now: at(0))
        _ = schedule.request(.debounced, now: at(0.5))
        XCTAssertEqual(schedule.request(.debounced, now: at(1.5)), .wake(at: at(3.5)), "Each request moves the deadline")
        XCTAssertEqual(schedule.wake(now: at(2)), .wake(at: at(3.5)), "The first deadline is stale")
        XCTAssertEqual(schedule.wake(now: at(3.5)), .startRebuild(coalescedRequests: 3))
        XCTAssertEqual(schedule.rebuildFinished(now: at(4)), .none)
    }

    func test_aUserWhoNeverPausesStillGetsARebuildAfterTheMaximumDelay() {
        var schedule = makeSchedule()

        var decision = schedule.request(.debounced, now: at(0))
        for second in stride(from: 1.0, through: 9.0, by: 1.0) {
            decision = schedule.request(.debounced, now: at(second))
        }
        XCTAssertEqual(decision, .wake(at: at(10)), "Capped at the first request plus the maximum delay")
        XCTAssertEqual(schedule.wake(now: at(10)), .startRebuild(coalescedRequests: 10))
    }

    func test_anImmediateRequestStartsAtOnceAndTakesWaitingRequestsWithIt() {
        var schedule = makeSchedule()

        _ = schedule.request(.debounced, now: at(0))
        XCTAssertEqual(schedule.request(.immediate, now: at(0.5)), .startRebuild(coalescedRequests: 2))
    }

    func test_requestsDuringARebuildWaitForItAndThenRunExactlyOnce() {
        var schedule = makeSchedule()
        XCTAssertEqual(schedule.request(.immediate, now: at(0)), .startRebuild(coalescedRequests: 1))

        XCTAssertEqual(schedule.request(.debounced, now: at(0.2)), .none, "Never two rebuilds at once")
        XCTAssertEqual(schedule.request(.immediate, now: at(0.4)), .none, "Not even an immediate one")
        XCTAssertEqual(schedule.request(.debounced, now: at(0.6)), .none)
        XCTAssertEqual(schedule.wake(now: at(1)), .none, "A wake-up while rebuilding defers to the finish")

        XCTAssertEqual(schedule.rebuildFinished(now: at(3)), .startRebuild(coalescedRequests: 3))
        XCTAssertEqual(schedule.rebuildFinished(now: at(4)), .none, "One follow-up, not one per request")
    }

    func test_aDebouncedFollowUpStillWaitsOutItsDebounce() {
        var schedule = makeSchedule()
        _ = schedule.request(.immediate, now: at(0))
        _ = schedule.request(.debounced, now: at(0.5))

        XCTAssertEqual(schedule.rebuildFinished(now: at(1)), .wake(at: at(2.5)))
        XCTAssertEqual(schedule.wake(now: at(2.5)), .startRebuild(coalescedRequests: 1))
    }

    func test_cancellingDropsWaitingRequestsButNotTheRebuildInFlight() {
        var schedule = makeSchedule()
        _ = schedule.request(.immediate, now: at(0))
        _ = schedule.request(.debounced, now: at(0.5))

        schedule.cancelPending()

        XCTAssertTrue(schedule.isRebuilding)
        XCTAssertEqual(schedule.pendingRequests, 0)
        XCTAssertEqual(schedule.rebuildFinished(now: at(1)), .none)
        XCTAssertEqual(schedule.request(.debounced, now: at(5)), .wake(at: at(7)), "Later requests work as before")
    }
}
