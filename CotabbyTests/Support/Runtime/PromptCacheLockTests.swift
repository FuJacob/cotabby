import XCTest
@testable import Cotabby

/// Exercises the ordering rules of `PromptCacheLock` with a plain value standing in for the native
/// sequence, so they run without a model.
final class PromptCacheLockTests: XCTestCase {
    /// The stand-in cache. Only touched with exclusive access; the lock under test is what makes
    /// that safe, so a broken lock shows up as a wrong value or an overlap.
    private final class Cache: @unchecked Sendable {
        var contents: String?
        var discardCount = 0
        var users = 0
        var overlapped = false

        func discard() {
            if users > 0 { overlapped = true }
            contents = nil
            discardCount += 1
        }

        func use(_ body: () -> Void = {}) {
            users += 1
            if users > 1 { overlapped = true }
            body()
            users -= 1
        }
    }

    private struct Failure: Error {}

    func test_requestDiscard_onAFreeCacheDropsItAtOnce() {
        let lock = PromptCacheLock(), cache = Cache()
        cache.contents = "old field"

        lock.requestDiscard(cache.discard)

        XCTAssertNil(cache.contents)
        lock.withExclusiveAccess(discard: cache.discard) {}
        XCTAssertEqual(cache.discardCount, 1, "One request drops the cache once")
    }

    func test_requestDiscard_returnsWhileTheCacheIsInUseAndDropsItWhenTheUseEnds() {
        let lock = PromptCacheLock(), cache = Cache()
        let operation = startOperation(lock, cache, leaving: "old field")

        // Returning at all is the point: the operation cannot end until `finish` is signalled below.
        lock.requestDiscard(cache.discard)
        XCTAssertEqual(cache.discardCount, 0, "The cache must not be dropped while it is in use")

        operation.finish.signal()
        wait(for: [operation.ended], timeout: 5)
        XCTAssertNil(cache.contents)
        XCTAssertEqual(cache.discardCount, 1)
    }

    /// The case a drop handed to another thread gets wrong: the new field's request is already
    /// waiting when the old one ends, and what it stores must survive.
    func test_operationStartedAfterTheRequest_startsEmptyAndKeepsItsOwnResult() {
        let lock = PromptCacheLock(), cache = Cache()
        let operation = startOperation(lock, cache, leaving: "old field")
        lock.requestDiscard(cache.discard)

        let nextEnded = expectation(description: "next operation ended")
        DispatchQueue.global().async {
            lock.withExclusiveAccess(discard: cache.discard) {
                XCTAssertNil(cache.contents, "The dropped cache reached a later request")
                cache.contents = "new field"
            }
            nextEnded.fulfill()
        }
        operation.finish.signal()
        wait(for: [operation.ended, nextEnded], timeout: 5)

        XCTAssertEqual(cache.contents, "new field")
        XCTAssertEqual(cache.discardCount, 1)
    }

    func test_requestDiscard_isCarriedOutWhenTheOperationThrows() {
        let lock = PromptCacheLock(), cache = Cache()
        XCTAssertThrowsError(try lock.withExclusiveAccess(discard: cache.discard) {
            cache.contents = "partial"
            lock.requestDiscard(cache.discard)
            throw Failure()
        })
        XCTAssertNil(cache.contents)
        XCTAssertEqual(cache.discardCount, 1)
    }

    func test_waitAndDiscard_waitsForTheRunningOperation() {
        let lock = PromptCacheLock(), cache = Cache()
        let operation = startOperation(lock, cache, leaving: "old field")

        let discarded = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            lock.waitAndDiscard(cache.discard)
            discarded.signal()
        }
        XCTAssertEqual(discarded.wait(timeout: .now() + 0.1), .timedOut)

        operation.finish.signal()
        wait(for: [operation.ended], timeout: 5)
        XCTAssertEqual(discarded.wait(timeout: .now() + 5), .success)
        XCTAssertNil(cache.contents)
        XCTAssertFalse(cache.overlapped)
    }

    /// Many threads using and dropping the cache at once: uses and drops never overlap, and no
    /// request is left behind once everyone is done.
    func test_concurrentUsesAndDiscards_neverOverlapOrLoseARequest() {
        let lock = PromptCacheLock(), cache = Cache()
        DispatchQueue.concurrentPerform(iterations: 4_000) { index in
            if index.isMultiple(of: 3) {
                lock.requestDiscard(cache.discard)
            } else {
                lock.withExclusiveAccess(discard: cache.discard) {
                    cache.use { cache.contents = "field \(index)" }
                }
            }
        }
        lock.withExclusiveAccess(discard: cache.discard) { cache.contents = "last" }
        let settled = cache.discardCount
        lock.withExclusiveAccess(discard: cache.discard) {}
        XCTAssertEqual(cache.discardCount, settled, "A request outlived the operations that should have settled it")
        XCTAssertEqual(cache.contents, "last")
        XCTAssertFalse(cache.overlapped)
        XCTAssertGreaterThan(cache.discardCount, 0)
    }

    /// Starts an operation that holds the cache until `finish` is signalled, and returns once it does.
    private func startOperation(
        _ lock: PromptCacheLock, _ cache: Cache, leaving contents: String
    ) -> (finish: DispatchSemaphore, ended: XCTestExpectation) {
        let started = expectation(description: "operation started")
        let ended = expectation(description: "operation ended")
        let finish = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            lock.withExclusiveAccess(discard: cache.discard) {
                cache.use {
                    cache.contents = contents
                    started.fulfill()
                    finish.wait()
                }
            }
            ended.fulfill()
        }
        wait(for: [started], timeout: 5)
        return (finish, ended)
    }
}
