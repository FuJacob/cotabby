import Foundation

/// Decides when Cotabby stops sending autocomplete requests to an endpoint that keeps refusing them.
///
/// Why this exists: autocomplete asks for a suggestion on nearly every pause in typing. When an
/// endpoint refuses every request the same way (a revoked key, a model that does not exist, a field
/// the dialect cannot fix), each keystroke sends another doomed request: noise in the server's logs,
/// possibly billed, and pointless. After `pauseThreshold` identical refusals the streak pauses
/// automatic requests until something that could fix them happens (Connect, a test, a changed model
/// or key), which the owner signals with `reset()`.
///
/// Only refusals count: a timeout, a rate limit, or a server error may clear up on its own, so those
/// break the streak instead of extending it. A plain value owned by `OpenAICompatibleConnectionModel`.
nonisolated struct OpenAICompatibleFailureStreak: Equatable, Sendable {
    static let pauseThreshold = 3

    private(set) var signature: String?
    private(set) var count = 0

    var isPaused: Bool { count >= Self.pauseThreshold }

    /// Records one failed request. `signature` identifies the refusal (status and message), so two
    /// different refusals do not add up; nil means the failure was not a refusal.
    mutating func recordFailure(signature newSignature: String?) {
        guard let newSignature else {
            reset()
            return
        }
        if newSignature == signature {
            count += 1
        } else {
            signature = newSignature
            count = 1
        }
    }

    mutating func reset() {
        signature = nil
        count = 0
    }

    /// The refusal signature for an error, or nil when the error is not one that repeating will
    /// never fix. 408 (timeout) and 429 (rate limit) are excluded: they pass by themselves.
    static func refusalSignature(for error: Error) -> String? {
        guard case OpenAICompatibleClientError.server(let rejection) = error,
              (400..<500).contains(rejection.statusCode),
              rejection.statusCode != 408,
              rejection.statusCode != 429 else {
            return nil
        }
        return "\(rejection.statusCode) \(rejection.message)"
    }
}
