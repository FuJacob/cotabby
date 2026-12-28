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
/// feeds it each reading of the field and each capture outcome. The value answers two questions:
/// - Is the user still writing here? Screen context only conditions suggestions, and suggestions
///   follow edits, so a field nobody edited for `idleCutoff` stops refreshing until the next edit.
/// - Has capture been failing? Consecutive failures double the wait, up to a cap, so a broken OCR
///   path costs a capture every half minute instead of every tick. One success resets it.
///
/// It is a pure value with an injected clock reading so the rules are unit-testable without timers.
struct VisualContextRefreshPacing: Equatable {
    /// How long a field may go without an edit before its refresh parks. Parking has a visible
    /// cost: the excerpt expires a few seconds later, and `SuggestionCoordinator` then takes down
    /// the suggestion built on it, because nothing checks any more that the screen is still the same.
    /// A minute keeps a suggestion up while the user stops to read or think; a field that is really
    /// left alone still parks.
    nonisolated static let defaultIdleCutoff: TimeInterval = 60

    /// Upper bound for the failure backoff. Short enough that a screen which starts carrying text
    /// is picked up within half a minute while the user keeps typing.
    static let maximumBackoffNanoseconds: UInt64 = 30_000_000_000

    /// Doublings applied at most; with a 3 s base this reaches the cap after four failures.
    private static let maximumBackoffDoublings = 4

    /// A text change this soon after a key press is the user writing, whatever it looks like.
    static let keystrokeWindow: TimeInterval = 2

    private(set) var lastActivityAt: TimeInterval
    private(set) var consecutiveFailures = 0
    private var lastField: FocusedInputSnapshot

    /// A session's start counts as activity: focusing a field is the moment its context is needed.
    init(startedAt: TimeInterval, field: FocusedInputSnapshot) {
        lastActivityAt = startedAt
        lastField = field
    }

    /// Records the field as the latest focus publish read it. Returns true when its text changed
    /// because the user wrote, which renews the activity. A change counts when a key was pressed
    /// within `keystrokeWindow`, or when it has the shape of an edit at the caret (see
    /// `isEditAtCaret`). Focus polls that repeat the same text never count.
    @discardableResult
    mutating func noteField(_ field: FocusedInputSnapshot, at time: TimeInterval, secondsSinceKeyDown: TimeInterval) -> Bool {
        let previous = lastField
        lastField = field
        guard field.precedingText + field.trailingText != previous.precedingText + previous.trailingText,
              secondsSinceKeyDown < Self.keystrokeWindow || Self.isEditAtCaret(from: previous, to: field) else {
            return false
        }
        lastActivityAt = time
        return true
    }

    /// Whether a text change without a key press is still the user's: a paste from the mouse menu or
    /// dictation. Those change the text before the caret and leave the text after it alone.
    ///
    /// The snapshot's text is not the whole field: it leaves the selected text out and keeps a window
    /// around the caret. Selecting, deselecting, or moving the caret in a long document therefore
    /// changes it too, but each of those involves a selection or changes the text after the caret.
    /// (A paste over a mouse selection looks like deselecting, so it waits for the next edit.) Where
    /// the host cannot say what follows the caret, a caret move looks the same as an edit, so only a
    /// key press counts there.
    ///
    /// When in doubt the rule prefers an extra capture over missing context: another person typing
    /// above the caret in a shared document counts. A terminal is the exception, because its field
    /// holds the screen, which an agent or a build redraws every second, and it would never park
    /// (measured: 14 captures and OCR passes a minute in a Ghostty window nobody typed in).
    private static func isEditAtCaret(from previous: FocusedInputSnapshot, to field: FocusedInputSnapshot) -> Bool {
        guard !field.isIntegratedTerminal,
              !TerminalAppDetector.isTerminalScreenField(bundleIdentifier: field.bundleIdentifier) else {
            return false
        }
        return previous.selection.length == 0 && field.selection.length == 0
            && !previous.trailingTextUnavailable && !field.trailingTextUnavailable
            && field.trailingText == previous.trailingText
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

    /// True once the user has not written in the field for `cutoff` seconds.
    func isIdle(at time: TimeInterval, cutoff: TimeInterval) -> Bool {
        time - lastActivityAt >= cutoff
    }
}
