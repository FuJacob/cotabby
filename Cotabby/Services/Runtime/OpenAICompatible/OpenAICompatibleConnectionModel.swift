import Combine
import Foundation

/// What the generation engine tells the connection about each real request, and asks before one.
///
/// A narrow protocol so `OpenAICompatibleSuggestionEngine` depends on behavior, not on the
/// observable object Settings renders, and tests can pass nothing at all.
@MainActor
protocol OpenAICompatibleHealthReporting: AnyObject {
    /// Non-nil while automatic requests are paused after repeated refusals; the text says why.
    var pausedReason: String? { get }
    /// Identifies the configuration health currently describes. The engine reads it together with the
    /// configuration, before sending, and hands it back with the outcome: an answer to a request sent
    /// before the model, route, server, or key changed says nothing about the new choice.
    var healthGeneration: UInt64 { get }
    func recordGenerationSuccess(model: String, latency: TimeInterval, generation: UInt64)
    /// The server answered, but with nothing except whitespace.
    func recordEmptyGeneration(model: String, generation: UInt64)
    func recordGenerationFailure(_ error: Error, generation: UInt64)
}

/// The endpoint's connection as Settings and the Home card show it: the model catalog from
/// `GET /models`, and whether suggestions actually work (`health`).
///
/// One app-lifetime instance, built by `CotabbyAppEnvironment` and shared by Settings, Home, and
/// the endpoint engine. The catalog and health are separate on purpose: listing models proves the
/// server is reachable, not that it accepts Cotabby's requests. Health comes from the test request
/// Connect sends (`runTest`) and from every real generation the engine reports.
///
/// A refresh generation prevents a slow response for an old URL from replacing a newer catalog, and
/// `healthGeneration` does the same for health, for tests and real requests alike.
@MainActor
final class OpenAICompatibleConnectionModel: ObservableObject, OpenAICompatibleHealthReporting {
    /// The catalog lives inside the phase that produced it, so a published model list can never
    /// disagree with the connection state's model count or outlive a failure.
    private enum Phase {
        case idle
        /// A refresh keeps listing the previous catalog until its answer arrives, so the model
        /// picker does not empty out while the endpoint is re-queried.
        case connecting(retained: [OpenAICompatibleModelOption])
        case ready([OpenAICompatibleModelOption])
        case failed(String)
    }

    @Published private var phase: Phase = .idle
    @Published private(set) var health: OpenAICompatibleEndpointHealth = .unknown

    var models: [OpenAICompatibleModelOption] {
        switch phase {
        case .connecting(let models), .ready(let models):
            return models
        case .idle, .failed:
            return []
        }
    }

    var state: OpenAICompatibleConnectionState {
        switch phase {
        case .idle:
            return .idle
        case .connecting:
            return .connecting
        case .ready(let models):
            return .ready(modelCount: models.count)
        case .failed(let message):
            return .failed(message)
        }
    }

    /// The problem worth an attention dot and a callout: a failed connection first, then failing
    /// suggestions. Nil when nothing is known to be wrong.
    var attentionDetail: String? {
        state.failureDetail ?? health.failure?.message
    }

    private let client: OpenAICompatibleAPIClient
    private var refreshGeneration: UInt64 = 0
    private(set) var healthGeneration: UInt64 = 0
    private var failureStreak = OpenAICompatibleFailureStreak()
    private var consecutiveEmptyAnswers = 0
    /// How many answers in a row may be empty before that counts as a problem (`recordEmptyGeneration`).
    static let emptyAnswerThreshold = 5

    init(client: OpenAICompatibleAPIClient) {
        self.client = client
    }

    /// The server or credentials changed: forget the catalog and everything known about health.
    func invalidate() {
        refreshGeneration &+= 1
        phase = .idle
        resetHealth()
    }

    /// The model or route changed: the catalog still holds, but health described another request.
    func resetHealth() {
        beginHealthGeneration()
        health = .unknown
    }

    /// Starts counting afresh, so nothing still in flight can speak for what comes next.
    private func beginHealthGeneration() {
        healthGeneration &+= 1
        failureStreak.reset()
        consecutiveEmptyAnswers = 0
    }

    func setFailure(_ message: String) {
        refreshGeneration &+= 1
        phase = .failed(message)
    }

    func refresh(
        configuration: OpenAICompatibleEndpointConfiguration,
        apiKey: String?
    ) async {
        refreshGeneration &+= 1
        let generation = refreshGeneration
        phase = .connecting(retained: models)
        do {
            let fetched = try await client.fetchModels(configuration: configuration, apiKey: apiKey)
            guard refreshGeneration == generation else { return }
            phase = .ready(fetched)
        } catch is CancellationError {
            return
        } catch {
            guard refreshGeneration == generation else { return }
            phase = .failed(error.localizedDescription)
        }
    }

    // MARK: - Test request

    /// A fixed, harmless prompt: it contains none of the user's text, so testing a cloud server
    /// sends nothing private, and its obvious continuation makes an empty answer meaningful.
    static let testPrompt = "The quick brown fox jumps over the"
    static let testOptions = OpenAICompatibleGenerationOptions(maxPredictionTokens: 8, temperature: 0.1, topP: 0.7)

    /// Sends one tiny generation through the same client and request format suggestions use, so
    /// "Working" means suggestions will work. It also teaches the client's dialect memory which
    /// request format this server accepts, before the user types anything.
    ///
    /// `apiKey` is evaluated here (`@autoclosure`) so that a key which cannot be read is reported as the
    /// failure it is. Passing nil instead would send a request without the key and blame the server.
    func runTest(
        configuration: OpenAICompatibleEndpointConfiguration,
        apiKey: @autoclosure () throws -> String?
    ) async {
        beginHealthGeneration()
        let generation = healthGeneration
        guard !configuration.modelName.isEmpty else {
            health = .failing(.init(
                kind: .rejected,
                message: OpenAICompatibleEndpointError.emptyModelName.localizedDescription
            ))
            return
        }

        health = .testing
        let startedAt = ProcessInfo.processInfo.systemUptime
        do {
            let output = try await client.generate(
                configuration: configuration,
                apiKey: try apiKey(),
                prompt: Self.testPrompt,
                options: Self.testOptions,
                onPartialRawText: nil
            )
            guard healthGeneration == generation else { return }
            // Suggestions sent while the test ran count too, but the server just accepted a request.
            failureStreak.reset()
            if output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                health = .failing(Self.noVisibleTextFailure(model: configuration.modelName))
            } else {
                consecutiveEmptyAnswers = 0
                health = .working(
                    model: configuration.modelName,
                    latencyMilliseconds: Self.milliseconds(ProcessInfo.processInfo.systemUptime - startedAt)
                )
            }
        } catch is CancellationError {
            abandonTest(generation: generation)
        } catch let error as URLError where error.code == .cancelled {
            abandonTest(generation: generation)
        } catch {
            guard healthGeneration == generation else { return }
            health = .failing(Self.failure(for: error))
        }
    }

    /// A cancelled test proves nothing; without this the status would read "Testing…" indefinitely.
    private func abandonTest(generation: UInt64) {
        guard healthGeneration == generation, health == .testing else { return }
        health = .unknown
    }

    // MARK: - OpenAICompatibleHealthReporting

    var pausedReason: String? {
        guard failureStreak.isPaused, case .failing(let failure) = health else { return nil }
        return failure.message
    }

    func recordGenerationSuccess(model: String, latency: TimeInterval, generation: UInt64) {
        guard generation == healthGeneration else { return }
        failureStreak.reset()
        consecutiveEmptyAnswers = 0
        let next = OpenAICompatibleEndpointHealth.working(
            model: model,
            latencyMilliseconds: Self.milliseconds(latency)
        )
        // Suggestions arrive on most pauses in typing; publish only real changes so an open
        // Settings window does not redraw for a few milliseconds of jitter.
        if case .working(let currentModel, let currentLatency) = health,
           currentModel == model,
           abs(currentLatency - Self.milliseconds(latency)) < 25 {
            return
        }
        health = next
    }

    /// One empty answer is ambiguous: a good model writes nothing when the text is already complete,
    /// and a reasoning model writes nothing because it used up the budget thinking. So it never counts
    /// as working, and only a run of them, or the test's fixed prompt, counts as failing. Until then
    /// the status stays as it was, except that a server which answers is no longer refusing or down.
    func recordEmptyGeneration(model: String, generation: UInt64) {
        guard generation == healthGeneration else { return }
        failureStreak.reset()
        consecutiveEmptyAnswers += 1
        if consecutiveEmptyAnswers >= Self.emptyAnswerThreshold {
            let next = OpenAICompatibleEndpointHealth.failing(Self.noVisibleTextFailure(model: model))
            if health != next { health = next }
        } else if let failure = health.failure, failure.kind != .noVisibleText {
            health = .unknown
        }
    }

    func recordGenerationFailure(_ error: Error, generation: UInt64) {
        guard generation == healthGeneration else { return }
        consecutiveEmptyAnswers = 0
        failureStreak.recordFailure(signature: OpenAICompatibleFailureStreak.refusalSignature(for: error))
        var failure = Self.failure(for: error)
        if failureStreak.isPaused {
            failure = .init(
                kind: .paused,
                message: "Paused after the same error \(OpenAICompatibleFailureStreak.pauseThreshold) times: " +
                    "\(failure.message) Connect again or change the model to retry."
            )
        }
        if health != .failing(failure) {
            health = .failing(failure)
        }
    }

    private static func noVisibleTextFailure(model: String) -> OpenAICompatibleEndpointFailure {
        .init(
            kind: .noVisibleText,
            message: "\(model) answered with no text. It's probably spending its budget on reasoning; " +
                "choose a model that can turn reasoning off."
        )
    }

    private static func failure(for error: Error) -> OpenAICompatibleEndpointFailure {
        let kind: OpenAICompatibleEndpointFailure.Kind =
            OpenAICompatibleFailureStreak.refusalSignature(for: error) == nil ? .unavailable : .rejected
        return .init(kind: kind, message: error.localizedDescription)
    }

    private static func milliseconds(_ interval: TimeInterval) -> Int {
        // Ten-millisecond steps: finer precision is noise for a network round trip.
        Int((interval * 100).rounded()) * 10
    }
}
