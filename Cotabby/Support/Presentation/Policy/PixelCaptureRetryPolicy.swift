import Foundation

/// File overview:
/// Decides whether `HostPixelCapture` may try a screen capture again after captures have been
/// failing. The overlay asks for a capture on nearly every keystroke (a baseline strip, a caret
/// read), so a capture that cannot succeed (the display it was aimed at is gone, ScreenCaptureKit
/// refuses to start a stream) used to be attempted again on every key press, each time paying a
/// ScreenCaptureKit round trip into `replayd` for nothing. Measured 2026-12-01: after a display
/// change, every calibration failed, about one a keystroke (113 in two minutes of typing), until
/// the app quit.
///
/// The rule: the first failure lets the next keystroke try once more after `firstBackoff`, and
/// each further failure in a row doubles the wait up to `maximumBackoff`. One success resets it.
/// The cap is short because one capture source serves every field: a region that cannot be
/// captured in one field (scrolled off screen) must not keep another field unmeasured for long.
///
/// `HostPixelCapture` owns one value for its lifetime and feeds it the clock. A pure value, so the
/// schedule is unit-tested without ScreenCaptureKit.
nonisolated struct PixelCaptureRetryPolicy: Equatable {
    static let firstBackoff: TimeInterval = 0.5
    static let maximumBackoff: TimeInterval = 8

    private(set) var consecutiveFailures = 0
    private var lastFailureAt: TimeInterval?

    /// Whether a capture may start at `now`.
    func allowsCapture(at now: TimeInterval) -> Bool {
        guard let lastFailureAt else { return true }
        return now - lastFailureAt >= backoff
    }

    mutating func noteSuccess() {
        consecutiveFailures = 0
        lastFailureAt = nil
    }

    mutating func noteFailure(at now: TimeInterval) {
        consecutiveFailures += 1
        lastFailureAt = now
    }

    /// The wait after the latest failure before the next capture may start.
    var backoff: TimeInterval {
        guard consecutiveFailures > 0 else { return 0 }
        // Capped exponent: past 2^5 the wait is already at the cap, and an unbounded count must
        // not overflow `pow`.
        let doublings = Double(min(consecutiveFailures - 1, 8))
        return min(Self.firstBackoff * pow(2, doublings), Self.maximumBackoff)
    }
}
