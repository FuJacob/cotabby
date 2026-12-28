import Foundation

/// File overview:
/// Decides when `TerminalCursorTracker` may capture a terminal's text area again to find its
/// cursor. Each measurement is a ScreenCaptureKit window enumeration plus up to four full-resolution
/// screenshots of the pane (work in WindowServer and `replayd` too) and a pixel scan. A first
/// tracker without this policy measured on every text change (at most every 0.25 s) and again every
/// second even when nothing changed, and retried on the very next focus poll when it found no
/// cursor. A terminal running an agent redraws constantly and hides its cursor while it works, so a
/// focused Ghostty window was captured several times a second for as long as it stayed in front,
/// typing or not (measured 2026-12-01: up to 74 enumerations and about twice as many screenshots a
/// minute, the main process at 100% of a core).
///
/// The cursor only matters while the user types: that is when a suggestion is placed at it. So:
/// - A text area gets one measurement as soon as it is focused, so the first keystroke already has
///   a caret.
/// - After that it is measured again only while the user is typing (a key pressed within
///   `typingWindow`), when its text changed or the fix grew older than `refreshAge` (an arrow key
///   moves the cursor without changing text).
/// - A measurement that finds no cursor (blinked off, hidden by a running program) backs off,
///   doubling from `firstFailureBackoff` up to `maximumFailureBackoff`, instead of retrying on the
///   next poll. One success resets it. A key pressed during that wait is still owed a measurement
///   when the wait ends, however long ago it was by then.
/// - Once the user stops typing nothing is measured again, so a fix is only trusted for the text it
///   was measured with (`trustsFix`): output that arrives later moves the cursor.
///
/// The tracker owns one value per text area (reset when focus moves to another one) and feeds it the
/// clock, the text length and the time since the last key press. A pure value so these rules are
/// unit-tested without screen capture.
nonisolated struct TerminalCursorCapturePacing: Equatable {
    /// Captures run no more often than this while text keeps changing (a spinner redraws often).
    static let minimumInterval: TimeInterval = 0.25
    /// While typing, a fix older than this is re-measured even with unchanged text.
    static let refreshAge: TimeInterval = 1.0
    /// A key pressed this recently counts as typing.
    static let typingWindow: TimeInterval = 2.0
    static let firstFailureBackoff: TimeInterval = 0.5
    static let maximumFailureBackoff: TimeInterval = 8.0

    private(set) var consecutiveFailures = 0
    private var lastCaptureStart: TimeInterval?
    private var lastFixAt: TimeInterval?
    /// The text length when the last capture started, to tell a changed terminal from a repeat poll.
    private var capturedTextLength: Int?
    /// The text length the latest fix was measured with.
    private var fixTextLength: Int?

    /// Whether a poll at `now` should start a measurement.
    func shouldCapture(at now: TimeInterval, textLength: Int, secondsSinceKeyDown: TimeInterval) -> Bool {
        guard let lastCaptureStart else { return true }
        guard now - lastCaptureStart >= restInterval else { return false }
        // The failure wait can outlast the typing window: without the second clause the last key of a
        // burst would be refused first for being too early and then for being too old.
        let lastKeyDown = now - secondsSinceKeyDown
        let pressedDuringBackoff = consecutiveFailures > 0
            && lastKeyDown > lastCaptureStart && lastKeyDown < lastCaptureStart + restInterval
        guard secondsSinceKeyDown < Self.typingWindow || pressedDuringBackoff else { return false }
        let changed = textLength != capturedTextLength
        let stale = lastFixAt.map { now - $0 > Self.refreshAge } ?? true
        return changed || stale
    }

    mutating func noteCaptureStarted(at now: TimeInterval, textLength: Int) {
        lastCaptureStart = now
        capturedTextLength = textLength
    }

    mutating func noteCaptureSucceeded(at now: TimeInterval) {
        consecutiveFailures = 0
        lastFixAt = now
        fixTextLength = capturedTextLength
    }

    mutating func noteCaptureFailed() {
        consecutiveFailures += 1
    }

    /// Whether the latest fix may still be used for a text of `textLength`. While the user types, a
    /// changed text has a new measurement coming within a moment. Otherwise none is coming (an agent
    /// printed output, the user returned to a tab that moved on, the last captures failed), and an
    /// old row and column would name some other place in the new text: no caret is the honest answer.
    func trustsFix(textLength: Int, secondsSinceKeyDown: TimeInterval) -> Bool {
        secondsSinceKeyDown < Self.typingWindow || textLength == fixTextLength
    }

    /// The wait after a capture starts before the next may: the minimum interval, or the failure
    /// backoff while measurements keep finding no cursor.
    var restInterval: TimeInterval {
        guard consecutiveFailures > 0 else { return Self.minimumInterval }
        let doublings = Double(min(consecutiveFailures - 1, 8))
        return min(Self.firstFailureBackoff * pow(2, doublings), Self.maximumFailureBackoff)
    }
}
