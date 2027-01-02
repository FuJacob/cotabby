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

/// What the open capture would do with a key, asked before the observer has seen it.
enum InlineCaptureKeyForecast {
    /// The app gets the key.
    case pass
    /// The capture takes the key and stays open, as the emoji picker does with an arrow.
    case consume
    /// The capture takes the key and closes: the accept key or Escape.
    case consumeAndClose
}

/// Keeps the two taps at one verdict per key press, whichever of them sees the key first.
///
/// - Observer first: its verdict waits here until the active tap asks.
/// - Active tap first (the order on macOS 26): it gets a forecast of what the observer will decide.
///   By the time the observer sees the key, the app has received it or never will, so the observer
///   has to go by that answer. Without the forecast the accept key reached the field before the
///   commit, and the commit's Backspaces deleted it in place of the `/` (issue #990).
///
/// The active tap can also get several keys ahead when they come quickly, so every answer is kept until
/// the observer reaches that key. While it is behind, the capture it would forecast from is out of date,
/// and the rule is to leave the field alone: a key goes to the app rather than being swallowed for
/// nothing, and a commit is called off once the app has a later key (`appIsAhead`).
///
/// Each controller holds its own and resets it when its capture ends. It stays a plain value, apart
/// from both trigger machines, because the rule is the same for the emoji picker and for macros.
struct InlineCaptureKeyHandoff: Equatable {
    private struct Answer: Equatable {
        let keyCode: CGKeyCode
        let forecast: InlineCaptureKeyForecast
    }

    /// Decided by the observer, not yet asked for by the active tap.
    private var observed: InlineCaptureKeyDecision?
    /// Given to the active tap, not yet seen by the observer, oldest first.
    private var answered: [Answer] = []

    /// Whether the app already has a key the observer has not seen. The field then holds more than the
    /// capture knows of, so Backspaces counted from the capture would delete the wrong characters.
    var appIsAhead: Bool {
        answered.contains { $0.forecast == .pass }
    }

    /// The active tap's verdict for `keyEvent`. `forecast` says what the open capture would do with the
    /// key, or `nil` when no capture is open; it is only asked when the observer has not seen the key,
    /// and it must not change the capture, because the observer still will.
    mutating func answerActiveTap(
        for keyEvent: InputMonitorKeyEvent,
        forecast: () -> InlineCaptureKeyForecast?
    ) -> InputMonitorAcceptTapDecision {
        if let verdict = observed?.tapDecision(for: keyEvent) {
            observed = nil
            return verdict
        }
        guard var answer = forecast() else {
            return .notHandled
        }
        // An earlier key the observer still has to see may change the query or close the capture. Only
        // after keys that do neither is the forecast sound.
        if answered.contains(where: { $0.forecast != .consume }) {
            answer = .pass
        }
        answered.append(Answer(keyCode: keyEvent.keyCode, forecast: answer))
        return answer == .pass ? .passThrough : .consume
    }

    /// Whether the active tap already consumed the key the observer sees now, or `nil` when it has
    /// not been asked about it yet. Keys come in order, so older answers belong to keys the observer
    /// missed and go too.
    mutating func takeAnswer(for keyCode: CGKeyCode) -> Bool? {
        guard let index = answered.firstIndex(where: { $0.keyCode == keyCode }) else {
            return nil
        }
        let wasConsumed = answered[index].forecast != .pass
        answered.removeFirst(index + 1)
        return wasConsumed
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
