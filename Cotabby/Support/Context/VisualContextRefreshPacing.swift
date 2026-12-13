import Foundation

/// File overview:
/// Decides how often a focused field's screen context is captured again. Each refresh is a
/// ScreenCaptureKit window enumeration, a screenshot (work in WindowServer and `replayd`, not only
/// Cotabby) and, when the pixels changed, a Vision OCR pass. Without pacing that ran every few
/// seconds for as long as any field kept focus, typing or not, and a host where OCR always fails
/// paid the full price on every tick (measured: about 18 captures a minute while idle, over half of
/// them failed OCR).
///
/// `VisualContextCoordinator` owns one value per session (created at launch, dropped on cancel) and
/// feeds it the field's text and each capture outcome. The value answers two questions:
/// - Is the user still writing here? Screen context only conditions suggestions, and suggestions
///   follow edits, so a field nobody edited for `idleCutoff` stops refreshing until the next edit.
/// - Has capture been failing? Consecutive failures double the wait, up to a cap, so a broken OCR
///   path costs a capture every half minute instead of every tick. One success resets it.
///
/// It is a pure value with an injected clock reading so the rules are unit-testable without timers.
struct VisualContextRefreshPacing: Equatable {
    /// How long a field may go without an edit before its refresh parks.
    static let defaultIdleCutoff: TimeInterval = 15

    /// Upper bound for the failure backoff. Short enough that a screen which starts carrying text
    /// is picked up within half a minute while the user keeps typing.
    static let maximumBackoffNanoseconds: UInt64 = 30_000_000_000

    /// Doublings applied at most; with a 3 s base this reaches the cap after four failures.
    private static let maximumBackoffDoublings = 4

    /// A text change counts as the user writing only when a key was pressed this recently. A
    /// terminal screen field (Ghostty, HerdrM) holds the whole screen, which an agent or a build
    /// redraws by itself every second; without this its refresh never parked (measured: 14 captures
    /// and OCR passes a minute in a Ghostty window nobody typed in).
    static let keystrokeWindow: TimeInterval = 2

    private(set) var lastActivityAt: TimeInterval
    private(set) var consecutiveFailures = 0
    private var lastFieldText: String?

    /// A session's start counts as activity: focusing a field is the moment its context is needed.
    init(startedAt: TimeInterval, fieldText: String?) {
        lastActivityAt = startedAt
        lastFieldText = fieldText
    }

    /// Records the field's current text. Returns true when it differs from the last text seen and
    /// a key was pressed within `keystrokeWindow`, which is what counts as the user writing. Caret
    /// moves, selection changes, focus polls that repeat the same text, and text the host changed
    /// on its own (a terminal's output) do not keep the refresh alive.
    @discardableResult
    mutating func noteFieldText(_ text: String, at time: TimeInterval, secondsSinceKeyDown: TimeInterval) -> Bool {
        guard text != lastFieldText else { return false }
        lastFieldText = text
        guard secondsSinceKeyDown < Self.keystrokeWindow else { return false }
        lastActivityAt = time
        return true
    }

    mutating func recordCaptureSucceeded() {
        consecutiveFailures = 0
    }

    mutating func recordCaptureFailed() {
        consecutiveFailures += 1
    }

    /// The wait before the next refresh: the base interval, doubled per consecutive failure and
    /// capped. Never shorter than the base, so the cap cannot speed up a slow configured interval.
    func refreshDelay(baseNanoseconds: UInt64) -> UInt64 {
        let doublings = min(consecutiveFailures, Self.maximumBackoffDoublings)
        let backedOff = baseNanoseconds.multipliedReportingOverflow(by: UInt64(1) << UInt64(doublings))
        let delay = backedOff.overflow ? UInt64.max : backedOff.partialValue
        return max(baseNanoseconds, min(delay, Self.maximumBackoffNanoseconds))
    }

    /// True once nothing in the field changed for `cutoff` seconds.
    func isIdle(at time: TimeInterval, cutoff: TimeInterval) -> Bool {
        time - lastActivityAt >= cutoff
    }
}
