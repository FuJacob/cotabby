import Foundation

/// File overview:
/// Decides when a terminal's cursor may be captured and when its text may be believed.
///
/// Two facts about Ghostty set the times:
/// - It answers Accessibility from a copy of its text that it keeps for half a second
///   (`cachedScreenContents`, 500 ms). A read shortly after a key can therefore return the line as it
///   was before that key. Text is only read once every copy made before the last key has expired.
/// - Its cursor blinks, and a key starts the blink over with the cursor showing. Captures are placed
///   in the middle of the showing halves, counted from the last key. The blink's length is not
///   something Cotabby can read; where it differs, the capture finds no cursor and there is no caret.
///
/// So a pause in typing gets one capture, and a second one when the first did not lead to a caret.
/// Nothing else starts one: not focus, not a poll, not output appearing while nobody types.
///
/// The cost bound is `minimumCaptureInterval`, kept across fields and tabs: at most 55 captures in any
/// minute, however the user types. Each is one window enumeration and one screenshot of the pane.
///
/// A pure value so these rules are tested without a clock; `TerminalCursorTracker` owns the one
/// instance and does the waiting. Times are seconds of system uptime.
nonisolated struct TerminalCursorSchedule: Equatable, Sendable {
    /// The pause after a key that counts as having stopped typing, and the middle of the first half
    /// of the blink in which the cursor shows.
    static let quietBeforeCapture: TimeInterval = 0.3
    static let blinkPeriod: TimeInterval = 1.2
    /// A little under `blinkPeriod`, so a capture that started a moment late does not push the next
    /// one a whole blink further.
    static let minimumCaptureInterval: TimeInterval = 1.1
    static let capturesPerPause = 2
    /// How long Ghostty may answer from an old copy of its text.
    static let textCacheLifetime: TimeInterval = 0.5
    /// The copy is dropped by a timer that can fire late, so reads wait a little longer than its life.
    static let textCacheMargin: TimeInterval = 0.15

    private(set) var lastInputAt: TimeInterval?
    private var lastCaptureAt: TimeInterval?
    private var capturesThisPause = 0
    private var owesCapture = false

    /// The user typed, clicked, or accepted. Whatever was measured before is out of date; a new
    /// capture is owed only when there is enough typed text to confirm one against.
    mutating func noteInput(at now: TimeInterval, owesCapture: Bool) {
        lastInputAt = now
        capturesThisPause = 0
        self.owesCapture = owesCapture
    }

    /// Drops the capture still owed, because what it was for is gone (another tab, a password prompt).
    /// The time of the last capture stays: the cost bound holds across fields.
    mutating func cancel() {
        owesCapture = false
    }

    mutating func noteCapture(at now: TimeInterval) {
        lastCaptureAt = now
        capturesThisPause += 1
    }

    /// When the next capture may start, or nil when none is due before the user types again.
    var nextCaptureAt: TimeInterval? {
        guard owesCapture, capturesThisPause < Self.capturesPerPause, let lastInputAt else { return nil }
        let first = lastInputAt + Self.quietBeforeCapture
        guard let lastCaptureAt else { return first }
        let earliest = max(first, lastCaptureAt + Self.minimumCaptureInterval)
        // Whole blinks after the first, because a capture between them would find the cursor hidden.
        let blinks = ((earliest - first) / Self.blinkPeriod).rounded(.up)
        return first + max(0, blinks) * Self.blinkPeriod
    }

    /// From when a read of the terminal's text can no longer return a copy older than the last key.
    var textIsCurrentFrom: TimeInterval? {
        lastInputAt.map { $0 + Self.textCacheLifetime + Self.textCacheMargin }
    }
}
