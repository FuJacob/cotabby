import Foundation

/// File overview:
/// The "Endpoint connection" row as a value: a word or two, the full explanation when something is wrong,
/// and the one button that helps. `EndpointEditor` builds it while drawing; nothing keeps it.
///
/// It exists apart from `OpenAICompatibleConnectionStatus` because that one puts a server's whole error in
/// the status line, and this page keeps the status short with the error in full underneath.
struct EndpointConnectionSummary: Equatable {
    enum Tone: Equatable { case neutral, good, attention }

    enum Action: Equatable {
        case connect, test, retry

        var title: String {
            switch self {
            case .connect: return "Connect"
            case .test: return "Test"
            case .retry: return "Try again"
            }
        }
    }

    struct Input: Equatable {
        /// The address, provider or key on screen is not the one in use.
        var hasChanges = false
        var isApproved = true
        var configurationError: String?
        var state: OpenAICompatibleConnectionState = .idle
        var health: OpenAICompatibleEndpointHealth = .unknown
        var lacksModelList = false
        /// The endpoint writes text although its list failed.
        var worksWithoutList = false
    }

    let word: String
    var tone = Tone.neutral
    var note: String?
    var problem: String?
    /// Nil while a request is running.
    var action: Action?

    static func resolve(_ input: Input) -> Self {
        if input.state == .connecting { return Self(word: "Connecting…") }
        if input.health == .testing { return Self(word: "Testing…") }
        if input.hasChanges {
            return Self(
                word: "Not connected yet",
                note: input.isApproved ? "Still using your saved endpoint" : nil,
                action: .connect
            )
        }
        guard input.isApproved else {
            return Self(word: "Not connected yet", problem: input.configurationError, action: .connect)
        }
        return problem(input) ?? working(input)
    }

    private static func problem(_ input: Input) -> Self? {
        // A server without a model list can still write suggestions, so that alone is not a problem. Nor is
        // a list that failed for another reason once the server is known to write text all the same: "Try
        // again" tests such a server, and its answer has to show here.
        let isListingErrorOver = input.lacksModelList || input.worksWithoutList
        let listingError = isListingErrorOver ? nil : input.state.failureDetail
        if let error = listingError ?? input.health.failure?.message {
            return Self(word: "Not working", tone: .attention, problem: error, action: .retry)
        }
        // The connection is fine; only the model is missing.
        if input.configurationError != nil {
            return Self(word: "Choose a model", tone: .attention, action: .test)
        }
        return nil
    }

    private static func working(_ input: Input) -> Self {
        // Before the state: a suggestion can have worked before anyone asked for the list of models.
        if case .working(_, let milliseconds) = input.health {
            return Self(word: "Working, \(milliseconds) ms", tone: .good, action: .test)
        }
        if input.lacksModelList {
            return Self(word: "Connected", note: "This endpoint doesn't list its models. Type a name below", action: .test)
        }
        if case .ready(let count) = input.state {
            return Self(word: "Connected", note: count == 1 ? "1 model" : "\(count) models", action: .test)
        }
        return Self(word: "Not checked yet", action: .test)
    }
}
