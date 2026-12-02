import Foundation

/// Decides when `TypingHistoryStore` rebuilds its search structures: at most one rebuild at a
/// time, and a burst of requests folded into one.
///
/// Why it exists: a rebuild re-reads every stored text (up to 20,000 records of a few kilobytes),
/// and the store asked for one every time the user left a field with new text. Someone who switches
/// apps and fields constantly started a full rebuild every few seconds, and because a newer request
/// only discarded an older rebuild's result without stopping it, several ran at once. A measured
/// session spent 14 minutes of CPU in 32, including minutes with no typing at all.
///
/// The rules:
/// - One rebuild in flight. A request that arrives meanwhile waits, and when the rebuild finishes
///   exactly one follow-up starts, from the records as they are then.
/// - A `.debounced` request waits `debounce` after the latest request, so a burst of field switches
///   costs one rebuild. `maximumDelay` after the first waiting request it runs anyway, so a user who
///   never pauses still sees new history become searchable.
/// - An `.immediate` request (the archive just loaded, an import, an excluded app's text removed)
///   runs as soon as no rebuild is in flight, and takes any waiting requests with it.
///
/// It is a value type with no clock or tasks of its own: the store passes the current instant in,
/// and acts on the returned `Decision` by starting a rebuild or arming one wake-up timer. That keeps
/// the timing rules deterministic and unit-testable apart from the store's async plumbing. The store
/// owns one instance for its lifetime.
nonisolated struct TypingHistoryRebuildSchedule: Sendable {
    typealias Instant = ContinuousClock.Instant

    enum Urgency: Sendable {
        case immediate
        case debounced
    }

    /// What the store should do now.
    enum Decision: Equatable, Sendable {
        /// Nothing: no request is waiting, or a rebuild is in flight and will ask again when done.
        case none
        /// Start a rebuild now; it covers `coalescedRequests` requests.
        case startRebuild(coalescedRequests: Int)
        /// Call `wake(now:)` at this instant (replacing any earlier wake-up).
        case wake(at: Instant)
    }

    let debounce: Duration
    let maximumDelay: Duration

    private(set) var isRebuilding = false
    /// Requests no rebuild has started for yet.
    private(set) var pendingRequests = 0
    private var firstPendingAt: Instant?
    private var latestPendingAt: Instant?
    private var hasImmediateRequest = false

    init(debounce: Duration, maximumDelay: Duration) {
        self.debounce = debounce
        self.maximumDelay = max(maximumDelay, debounce)
    }

    mutating func request(_ urgency: Urgency, now: Instant) -> Decision {
        pendingRequests += 1
        if firstPendingAt == nil { firstPendingAt = now }
        latestPendingAt = now
        if urgency == .immediate { hasImmediateRequest = true }
        return decide(now: now)
    }

    /// The wake-up timer fired. It may be stale (a later request moved the deadline); then this
    /// answers with the new deadline.
    mutating func wake(now: Instant) -> Decision {
        decide(now: now)
    }

    /// The rebuild in flight finished (its result kept or discarded alike).
    mutating func rebuildFinished(now: Instant) -> Decision {
        isRebuilding = false
        return decide(now: now)
    }

    /// Forgets every waiting request, for Delete All: there is nothing left to rebuild from. A
    /// rebuild already in flight still has to report `rebuildFinished`.
    mutating func cancelPending() {
        pendingRequests = 0
        firstPendingAt = nil
        latestPendingAt = nil
        hasImmediateRequest = false
    }

    /// When the waiting requests are due, or nil when none wait.
    var dueAt: Instant? {
        guard let firstPendingAt, let latestPendingAt else { return nil }
        if hasImmediateRequest { return firstPendingAt }
        return min(latestPendingAt + debounce, firstPendingAt + maximumDelay)
    }

    private mutating func decide(now: Instant) -> Decision {
        guard !isRebuilding, let dueAt else { return .none }
        guard dueAt <= now else { return .wake(at: dueAt) }
        let coalesced = pendingRequests
        cancelPending()
        isRebuilding = true
        return .startRebuild(coalescedRequests: coalesced)
    }
}
