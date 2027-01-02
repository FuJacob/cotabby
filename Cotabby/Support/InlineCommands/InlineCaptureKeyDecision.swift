import CoreGraphics

/// File overview:
/// The hand-off between the two event taps for one inline-command key. The listen-only observer
/// runs the trigger machine but cannot swallow the event; the active tap can swallow it but must
/// answer at once. macOS decides which of them gets a key first, so neither may wait for the other.

/// What was decided about one key: swallow it, or let the focused app have it.
struct InlineCaptureKeyDecision: Equatable {
    let keyCode: CGKeyCode
    let consume: Bool

    /// The verdict for `keyEvent`, or `nil` when this decision was recorded for a different key.
    /// The key-code match keeps a stale verdict from being applied to a later key.
    func tapDecision(for keyEvent: InputMonitorKeyEvent) -> InputMonitorAcceptTapDecision? {
        guard keyCode == keyEvent.keyCode else {
            return nil
        }
        return consume ? .consume : .passThrough
    }
}

/// Keeps the two taps at one verdict per key press, whichever of them sees the key first.
///
/// - Observer first: its verdict waits here until the active tap asks.
/// - Active tap first (the order on macOS 26): it gets a forecast of what the observer will decide.
///   By the time the observer sees the key, the app has received it or never will, so the observer
///   has to go by that answer. Without the forecast the accept key reached the field before the
///   commit, and the commit's Backspaces deleted it in place of the `/` (issue #990).
///
/// Each controller holds its own and resets it when its capture ends. It stays a plain value, apart
/// from both trigger machines, because the rule is the same for the emoji picker and for macros.
struct InlineCaptureKeyHandoff: Equatable {
    /// Decided by the observer, not yet asked for by the active tap.
    private var observed: InlineCaptureKeyDecision?
    /// Given to the active tap, not yet seen by the observer.
    private var answered: InlineCaptureKeyDecision?

    /// The active tap's verdict for `keyEvent`. `forecast` says whether the open capture would
    /// consume the key, or `nil` when no capture is open; it is only asked when the observer has not
    /// seen the key, and it must not change the capture, because the observer still will.
    mutating func answerActiveTap(
        for keyEvent: InputMonitorKeyEvent,
        forecast: () -> Bool?
    ) -> InputMonitorAcceptTapDecision {
        if let verdict = observed?.tapDecision(for: keyEvent) {
            observed = nil
            return verdict
        }
        guard let consume = forecast() else {
            return .notHandled
        }
        answered = InlineCaptureKeyDecision(keyCode: keyEvent.keyCode, consume: consume)
        return consume ? .consume : .passThrough
    }

    /// Whether the active tap already consumed the key the observer sees now, or `nil` when it has
    /// not been asked about it yet.
    mutating func takeAnswer(for keyCode: CGKeyCode) -> Bool? {
        guard let answered, answered.keyCode == keyCode else {
            return nil
        }
        self.answered = nil
        return answered.consume
    }

    /// Leaves the observer's verdict for the active tap. Pass `nil` when the tap has answered already
    /// or no capture was involved: a verdict nobody collects would swallow the next press of the key.
    mutating func record(_ decision: InlineCaptureKeyDecision?) {
        observed = decision
    }

    mutating func reset() {
        self = InlineCaptureKeyHandoff()
    }
}
