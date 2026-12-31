import Foundation

/// File overview:
/// Serializes access to the llama prompt cache and lets a caller drop that cache without waiting
/// for the operation using it.
///
/// Why it is its own type: a focus change drops the cache from the main actor, while a native prompt
/// batch may hold it for 100-250 ms. Waiting there stalls everything on the main run loop, keyboard
/// event taps included. Handing the drop to another thread instead would let a request made *after*
/// it reach the cache first, and the late drop would then discard the prompt that request decoded.
/// Keeping the ordering rule here, free of llama types, lets tests exercise it without a model.
///
/// `LlamaRuntimeCore` owns one for its whole lifetime. Callers pass the action that frees the
/// cache; it always runs with exclusive access.
nonisolated final class PromptCacheLock: @unchecked Sendable {
    /// Held for the whole of an operation, native decoding included.
    private let accessLock = NSLock()
    /// Guards `isDiscardRequested` only, so it is never held for longer than one read or write.
    private let requestLock = NSLock()
    private var isDiscardRequested = false

    /// Runs `body` as the only user of the cache. A discard requested before this operation got
    /// access runs first, so `body` never sees the cache it was meant to drop; one requested while
    /// `body` runs is carried out as soon as it ends.
    func withExclusiveAccess<Value>(discard: () -> Void, _ body: () throws -> Value) rethrows -> Value {
        accessLock.lock()
        defer {
            discardIfRequested(discard)
            accessLock.unlock()
            // A request can land between the check above and the unlock and find the lock taken.
            settleRequestedDiscard(discard)
        }
        discardIfRequested(discard)
        return try body()
    }

    /// Drops the cache without waiting: now when it is free, otherwise when its current user is
    /// done. Either way, every operation that starts after this call returns finds it dropped.
    func requestDiscard(_ discard: () -> Void) {
        requestLock.withLock { isDiscardRequested = true }
        settleRequestedDiscard(discard)
    }

    /// Drops the cache, first waiting for its current user. For teardown, which must not free the
    /// model underneath an operation that is still decoding.
    func waitAndDiscard(_ discard: () -> Void) {
        accessLock.lock()
        defer { accessLock.unlock() }
        requestLock.withLock { isDiscardRequested = false }
        discard()
    }

    /// Carries out an outstanding request unless someone holds the cache; they settle it instead.
    private func settleRequestedDiscard(_ discard: () -> Void) {
        while requestLock.withLock({ isDiscardRequested }), accessLock.try() {
            discardIfRequested(discard)
            accessLock.unlock()
        }
    }

    /// Must be called with `accessLock` held.
    private func discardIfRequested(_ discard: () -> Void) {
        let wasRequested = requestLock.withLock {
            defer { isDiscardRequested = false }
            return isDiscardRequested
        }
        if wasRequested { discard() }
    }
}
