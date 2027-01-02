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
    /// The server answered, but with nothing except whitespace. `stopReason` is
    /// nil when it did not say why the answer ended.
    func recordEmptyGeneration(model: String, stopReason: OpenAICompatibleStopReason?, generation: UInt64)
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
        /// picker does not empty out while the endpoint is re-queried. `wasUsable` says whether nothing was
        /// wrong with the endpoint when it was asked again, which stays the best answer until this one is in.
        case connecting(retained: [OpenAICompatibleModelOption], wasUsable: Bool)
        case ready([OpenAICompatibleModelOption])
        /// `answer` is what the server answered instead of a list, or nil when it gave no answer.
        case failed(String, kind: OpenAICompatibleEndpointFailure.Kind, answer: FailedListingAnswer?)
    }

    /// An answer that was no model list, as far as it tells whether the next one is the same.
    private enum FailedListingAnswer: Equatable {
        case status(Int)
        /// The server reported success, but what it sent is not a list as Cotabby knows it. Only the same words
        /// again are the same answer: others may be about an expired key, or a network's sign-in page.
        case unreadable(Data)

        init?(_ error: Error) {
            if case .server(let answer) = error as? OpenAICompatibleClientError {
                self = .status(answer.statusCode)
            } else if let error = error as? OpenAICompatibleUnreadableListError {
                self = .unreadable(Self.words(of: error.body))
            } else {
                return nil
            }
        }

        /// Fields that are new in every reply, in lowercase and without separators.
        private static let numbering: Set = ["id", "requestid", "traceid", "correlationid", "timestamp", "time", "created", "date"]

        /// The reply without what numbers or dates it. All the rest counts, because servers put the reason in
        /// different fields, and a reply that is not JSON counts as it is.
        private static func words(of body: Data) -> Data {
            guard let reply = try? JSONSerialization.jsonObject(with: body, options: .fragmentsAllowed),
                  let words = try? JSONSerialization.data(
                    withJSONObject: withoutNumbering(reply), options: [.sortedKeys, .fragmentsAllowed]
                  ) else { return body }
            return words
        }

        private static func withoutNumbering(_ value: Any) -> Any {
            if let object = value as? [String: Any] {
                return object
                    .filter { !numbering.contains($0.key.lowercased().filter(\.isLetter)) }
                    .mapValues { withoutNumbering($0) }
            }
            return (value as? [Any])?.map { withoutNumbering($0) } ?? value
        }
    }

    @Published private var phase: Phase = .idle
    @Published private(set) var health: OpenAICompatibleEndpointHealth = .unknown

    var models: [OpenAICompatibleModelOption] {
        switch phase {
        case .connecting(let models, _), .ready(let models):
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
        case .failed(let message, _, _):
            return .failed(message)
        }
    }

    /// Why listing models failed. A server that answered was reached, so the menu must not say
    /// otherwise. Nil unless `state` is `.failed`.
    var listingFailure: OpenAICompatibleEndpointFailure.Kind? {
        if case .failed(_, let kind, _) = phase { return kind }
        return nil
    }

    /// Whether listing failed only because the server offers no model list. It may still write suggestions,
    /// so nothing is known to be wrong until one fails.
    private(set) var lacksModelList = false

    /// The problem worth an attention dot and a callout: a failed connection first, then failing
    /// suggestions. Nil when nothing is known to be wrong.
    var attentionDetail: String? {
        listingProblem ?? health.failure?.message
    }

    /// Why the latest listing failed, unless the endpoint writes text all the same.
    var listingProblem: String? { worksWithoutList ? nil : state.failureDetail }

    /// Whether the endpoint is known to write text although the latest listing failed, so that failure is no
    /// problem. Home, the menu, the Engine page, the sidebar's dot and setup's Continue all go by this.
    ///
    /// While the models are listed again it keeps what was known before, or going Back in setup right after
    /// Continue would block Continue until a slow server answers. Callers check `health` as well, which starts
    /// over with another model, so this never vouches for one that has not written text.
    var worksWithoutList: Bool {
        if case .connecting(_, true) = phase { return true }
        return hasWorkedSinceListing || hasFailedAsBefore
    }

    /// Whether the latest listing got the same answer as the one before it, which the model in use wrote
    /// text in spite of. The app lists the models each time the endpoint becomes the engine in use, as Continue
    /// in setup makes it, and the same answer again is no news. Another answer is, and so is none at all: the
    /// server may have gone down.
    private var hasFailedAsBefore = false

    /// Whether the endpoint wrote text since the latest listing began, so a failure of that listing is no
    /// problem. `health` alone cannot say: a listing leaves it as it was, so it can still read "working" from
    /// before the server went down. Choosing another model keeps this, because the list is the same for all.
    @Published private(set) var hasWorkedSinceListing = false

    private let client: OpenAICompatibleAPIClient
    private var refreshGeneration: UInt64 = 0
    /// The refresh generation Connect last started, so an automatic refresh can tell it is running.
    private var connectGeneration: UInt64?
    /// The latest listing, for an automatic refresh that comes while it runs to share its answer.
    private var listing: Task<Bool, Never>?
    private(set) var healthGeneration: UInt64 = 0
    private var failureStreak = OpenAICompatibleFailureStreak()
    /// Suspicious empty answers since the last visible text (`recordEmptyGeneration` decides which).
    private var suspectEmptyAnswers = 0
    /// Whether this health generation has produced visible text, in a suggestion or the test.
    private var hasSeenVisibleText = false
    /// How many suspicious empty answers count as a problem.
    static let emptyAnswerThreshold = 5

    init(client: OpenAICompatibleAPIClient) {
        self.client = client
    }

    /// The server or credentials changed: forget the catalog and everything known about health.
    func invalidate() {
        abandonListing()
        lacksModelList = false
        noteWorkedSinceListing(false)
        phase = .idle
        resetHealth()
    }

    /// The model or route changed: the catalog still holds, but health described another request.
    func resetHealth() {
        beginHealthGeneration()
        hasFailedAsBefore = false
        health = .unknown
    }

    /// Starts counting afresh, so nothing still in flight can speak for what comes next.
    private func beginHealthGeneration() {
        healthGeneration &+= 1
        failureStreak.reset()
        suspectEmptyAnswers = 0
        hasSeenVisibleText = false
    }

    /// Publishes only a change, because suggestions succeed on most pauses in typing.
    private func noteWorkedSinceListing(_ hasWorked: Bool) {
        if hasWorkedSinceListing != hasWorked { hasWorkedSinceListing = hasWorked }
    }

    /// Nothing could be sent, for a reason on this Mac. A request sent before that may still succeed, which
    /// says nothing about the next one, so health starts over too.
    func setFailure(_ error: Error) {
        abandonListing()
        resetHealth()
        let failure = Self.failure(for: error)
        lacksModelList = false
        noteWorkedSinceListing(false)
        phase = .failed(failure.message, kind: failure.kind, answer: nil)
    }

    /// Whatever the latest listing answers no longer counts, so it is stopped instead of left to time out.
    private func abandonListing() {
        refreshGeneration &+= 1
        listing?.cancel()
        listing = nil
    }

    /// Returns whether this call's own catalog is now the one shown. False when listing failed or
    /// something newer replaced it; the caller must then not go on to choose a model or run the test,
    /// because the connection now belongs to that newer request.
    ///
    /// `isConnect` marks the listing the user asked for. Automatic ones (the pane appeared, the engine
    /// changed) do nothing while it runs: it already lists the same server, since any server change
    /// invalidates first, and superseding it would make Connect skip choosing a model and the test.
    /// While another automatic one runs they wait for its answer. Choosing the endpoint in Settings
    /// starts two, one from the app and one from the page, and the server is asked once for both.
    @discardableResult
    func refresh(
        configuration: OpenAICompatibleEndpointConfiguration,
        apiKey: String?,
        isConnect: Bool = false
    ) async -> Bool {
        if !isConnect, state == .connecting {
            if connectGeneration == refreshGeneration { return false }
            if let listing {
                let generation = refreshGeneration
                let isShown = await listing.value
                return isShown && refreshGeneration == generation
            }
        }
        abandonListing()
        let generation = refreshGeneration
        if isConnect { connectGeneration = generation }
        var harmlessAnswer: FailedListingAnswer?
        if worksWithoutList, case .failed(_, _, let answer) = phase { harmlessAnswer = answer }
        // A list that failed and was not made up for by text is a problem, and asking again does not end it.
        let wasUsable = if case .ready = phase { true } else { worksWithoutList }
        phase = .connecting(retained: models, wasUsable: wasUsable)
        lacksModelList = false
        hasFailedAsBefore = false
        noteWorkedSinceListing(false)
        let listing = Task {
            await listModels(
                configuration: configuration, apiKey: apiKey, generation: generation, harmlessAnswer: harmlessAnswer
            )
        }
        self.listing = listing
        // A task of its own does not hear about the caller being cancelled.
        let isShown = await withTaskCancellationHandler { await listing.value } onCancel: { listing.cancel() }
        // Checked again, because something newer may have begun between the answer and this line.
        guard refreshGeneration == generation else { return false }
        // Over, so it cannot answer for a later refresh, which has to ask again.
        self.listing = nil
        return isShown
    }

    /// `harmlessAnswer` is what the previous listing got instead of a list, if the endpoint wrote text all the same.
    private func listModels(
        configuration: OpenAICompatibleEndpointConfiguration,
        apiKey: String?,
        generation: UInt64,
        harmlessAnswer: FailedListingAnswer?
    ) async -> Bool {
        do {
            let fetched = try await client.fetchModels(configuration: configuration, apiKey: apiKey)
            guard refreshGeneration == generation else { return false }
            phase = .ready(fetched)
            return true
        } catch is CancellationError {
            return false
        } catch {
            guard refreshGeneration == generation else { return false }
            let answer = FailedListingAnswer(error)
            if case .status(let code) = answer { lacksModelList = [404, 405, 501].contains(code) }
            // Read now rather than when the listing began: another model may have been chosen, or a suggestion
            // may have failed, while it ran.
            if let answer, answer == harmlessAnswer, case .working = health { hasFailedAsBefore = true }
            phase = .failed(error.localizedDescription, kind: Self.failure(for: error).kind, answer: answer)
            return false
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
            let completion = try await client.complete(
                configuration: configuration,
                apiKey: try apiKey(),
                prompt: Self.testPrompt,
                options: Self.testOptions,
                onPartialRawText: nil
            )
            guard healthGeneration == generation else { return }
            // A suggestion was refused the key while the test ran. The test already had its key, so its
            // answer says nothing about whether the next suggestion can read one.
            if health.failure?.kind == .keyUnreadable { return }
            // Suggestions sent while the test ran count too, but the server just accepted a request.
            failureStreak.reset()
            if completion.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                health = .failing(Self.noVisibleTextFailure(
                    model: configuration.modelName,
                    stopReason: completion.stopReason
                ))
            } else {
                suspectEmptyAnswers = 0
                hasSeenVisibleText = true
                noteWorkedSinceListing(true)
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
            // As above: without a readable key no suggestion is sent, so that is the problem to show first.
            if health.failure?.kind == .keyUnreadable { return }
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
        suspectEmptyAnswers = 0
        hasSeenVisibleText = true
        noteWorkedSinceListing(true)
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

    /// An empty answer is ambiguous: a good model writes nothing when the text is already complete,
    /// and a reasoning model writes nothing because it used up the budget thinking. The server's reason
    /// for ending tells them apart, so only answers cut off by the budget or withheld by the provider's
    /// content filter are suspicious. Without a reason, a model that has already written
    /// visible text gets the benefit of the doubt.
    ///
    /// Empty never counts as working, and only several suspicious answers with no visible text between
    /// them, or the test's fixed prompt, count as failing. Otherwise the status stays as it was, except
    /// that a server which answers is no longer refusing or down.
    func recordEmptyGeneration(model: String, stopReason: OpenAICompatibleStopReason?, generation: UInt64) {
        guard generation == healthGeneration else { return }
        failureStreak.reset()
        let isSuspicious = switch stopReason {
        case .tokenLimit, .contentFilter: true
        case .finished: false
        case nil: !hasSeenVisibleText
        }
        if isSuspicious { suspectEmptyAnswers += 1 }
        if isSuspicious, suspectEmptyAnswers >= Self.emptyAnswerThreshold {
            let next = OpenAICompatibleEndpointHealth.failing(Self.noVisibleTextFailure(model: model, stopReason: stopReason))
            if health != next { health = next }
        } else if let failure = health.failure, failure.kind != .noVisibleText {
            health = .unknown
        }
    }

    func recordGenerationFailure(_ error: Error, generation: UInt64) {
        guard generation == healthGeneration else { return }
        suspectEmptyAnswers = 0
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

    private static func noVisibleTextFailure(
        model: String,
        stopReason: OpenAICompatibleStopReason?
    ) -> OpenAICompatibleEndpointFailure {
        if stopReason == .contentFilter {
            return .init(
                kind: .noVisibleText,
                message: "\(model) answered with no text because the provider's content filter blocked it. " +
                    "Choose another model or check the provider's filter settings."
            )
        }
        return .init(
            kind: .noVisibleText,
            message: "\(model) answered with no text. It's probably spending its budget on reasoning; " +
                "choose a model that can turn reasoning off."
        )
    }

    private static func failure(for error: Error) -> OpenAICompatibleEndpointFailure {
        let kind: OpenAICompatibleEndpointFailure.Kind
        if error is KeychainCredentialError {
            kind = .keyUnreadable
        } else if OpenAICompatibleFailureStreak.refusalSignature(for: error) != nil {
            kind = .rejected
        } else if error is OpenAICompatibleClientError || error is OpenAICompatibleUnreadableListError {
            // Both describe a reply, so there was one.
            kind = .errored
        } else {
            kind = .unavailable
        }
        return .init(kind: kind, message: error.localizedDescription)
    }

    private static func milliseconds(_ interval: TimeInterval) -> Int {
        // Ten-millisecond steps: finer precision is noise for a network round trip.
        Int((interval * 100).rounded()) * 10
    }
}
