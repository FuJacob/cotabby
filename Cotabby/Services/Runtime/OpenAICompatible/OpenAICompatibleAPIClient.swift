import Foundation
import Logging

/// Sampling values shared by the completions and chat-completions request shapes.
nonisolated struct OpenAICompatibleGenerationOptions: Equatable, Sendable {
    let maxPredictionTokens: Int
    let temperature: Double
    let topP: Double
}

/// One finished answer: its raw text, and why the server says it ended.
nonisolated struct OpenAICompatibleCompletion: Equatable, Sendable {
    let text: String
    /// Nil when the server gave no reason.
    let stopReason: OpenAICompatibleStopReason?
}

/// Why an answer ended, reduced from `finish_reason` to what connection health needs to judge an empty
/// one. The server's own string goes no further than this.
nonisolated enum OpenAICompatibleStopReason: Equatable, Sendable {
    /// "length": the token budget cut the model off.
    case tokenLimit
    /// "content_filter": the provider withheld the text, so the model did not choose to write nothing.
    case contentFilter
    /// "stop" or anything else: the model ended on its own.
    case finished

    init(finishReason: String) {
        switch finishReason {
        case "length": self = .tokenLimit
        case "content_filter": self = .contentFilter
        default: self = .finished
        }
    }
}

enum OpenAICompatibleClientError: LocalizedError, Equatable {
    case invalidResponse
    /// A non-success status, carrying what the server said about it (see `OpenAICompatibleServerError`).
    case server(OpenAICompatibleServerError)
    case malformedResponse
    case streamError(String)
    /// A redirect to another server was refused, so URLSession delivered the 3xx response itself.
    case redirectRefused(statusCode: Int)

    var errorDescription: String? {
        switch self {
        case .invalidResponse: return "The endpoint returned an invalid HTTP response."
        case .server(let error): return error.userFacingDescription
        case .malformedResponse: return "The endpoint returned an invalid OpenAI-compatible response."
        case .streamError(let message): return "The endpoint reported an error: \(message)"
        case .redirectRefused(let code):
            return "The endpoint redirected to a different server (HTTP \(code)). Cotabby does not follow " +
                "redirects to other servers; enter the final address as the endpoint address."
        }
    }

    /// What an always-on log may say about `error`. Console entries are public, and a server can echo
    /// the request (the user's text, or a key) in its message, so only the kind and status are kept.
    /// `errorDescription` still carries the server's words for the UI.
    static func logDescription(for error: Error) -> String {
        switch error as? OpenAICompatibleClientError {
        case .server(let error): return "The server rejected the request (HTTP \(error.statusCode))."
        case .streamError: return "The endpoint reported an error in its stream."
        case .invalidResponse, .malformedResponse, .redirectRefused, nil: return error.localizedDescription
        }
    }
}

/// A success reply to a request for the models that holds no list Cotabby can read.
///
/// `OpenAICompatibleConnectionModel` compares what `body` says with the next reply, since a server can report every
/// problem this way and only its words tell an expired key from a list it never had. The body may repeat the
/// key, so it stays in memory and out of `errorDescription`, which logs and Settings show.
struct OpenAICompatibleUnreadableListError: LocalizedError {
    let body: Data
    let underlying: Error

    var errorDescription: String? { underlying.localizedDescription }
}

/// Stateless HTTP boundary for OpenAI-compatible local servers.
///
/// `URLSession` owns socket work off the main actor. This object stays main-actor isolated so the
/// cumulative partial callback can feed Cotabby's UI-facing generation pipeline directly. Byte-level
/// stream parsing runs off the main actor; only whole lines cross back.
@MainActor
final class OpenAICompatibleAPIClient {
    private let session: URLSession
    private let partialUpdateInterval: TimeInterval
    /// Passed as the task delegate of every request, so the same-server redirect rule holds even
    /// for a session that was not built by `makeDefaultSession()`.
    private let redirectGuard = OpenAICompatibleRedirectGuard()
    /// The request format each server and model accepted after correcting Cotabby once, so later
    /// requests skip the failed first attempt. Lives as long as this client (the app's lifetime).
    private let dialectMemory = OpenAICompatibleDialectMemory()
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    /// `partialUpdateInterval` paces `onPartialRawText` (see `OpenAICompatiblePartialThrottle`);
    /// tests pass zero to observe every chunk.
    init(
        session: URLSession = OpenAICompatibleAPIClient.makeDefaultSession(),
        partialUpdateInterval: TimeInterval = OpenAICompatiblePartialThrottle.defaultInterval
    ) {
        self.session = session
        self.partialUpdateInterval = partialUpdateInterval
    }

    /// A session of the endpoint's own instead of `URLSession.shared`, which keeps cookies, a disk
    /// cache, and stored credentials that any other part of the process may also use. Nothing about
    /// one endpoint request should persist into, or be read back by, another.
    nonisolated static func makeSessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        // The per-request `timeoutInterval` is an idle timeout; this bounds a request's total time,
        // so a server that drips one byte at a time cannot keep it open indefinitely.
        configuration.timeoutIntervalForResource = OpenAICompatibleStreamLimits.maximumDuration
        return configuration
    }

    nonisolated static func makeDefaultSession() -> URLSession {
        URLSession(
            configuration: makeSessionConfiguration(),
            delegate: OpenAICompatibleRedirectGuard(),
            delegateQueue: nil
        )
    }

    func fetchModels(
        configuration: OpenAICompatibleEndpointConfiguration,
        apiKey: String?
    ) async throws -> [OpenAICompatibleModelOption] {
        var request = URLRequest(url: configuration.apiURL(path: "models"), timeoutInterval: 10)
        applyHeaders(to: &request, apiKey: apiKey)
        let (data, response) = try await session.data(for: request, delegate: redirectGuard)
        try Self.validate(response, body: data)
        let payload: ModelListResponse
        do {
            payload = try decoder.decode(ModelListResponse.self, from: data)
        } catch {
            throw OpenAICompatibleUnreadableListError(body: data, underlying: error)
        }
        return payload.data.sorted { $0.id.localizedCaseInsensitiveCompare($1.id) == .orderedAscending }
    }

    /// Loads the selected model through Ollama's native API without tying that cold start to a
    /// cancellable autocomplete request. Returning `false` means the configured endpoint is not
    /// Cotabby's known local Ollama default, so callers can treat warmup as an intentional no-op.
    func preloadDefaultOllamaModel(
        configuration: OpenAICompatibleEndpointConfiguration,
        apiKey: String?
    ) async throws -> Bool {
        guard !configuration.modelName.isEmpty else {
            throw OpenAICompatibleEndpointError.emptyModelName
        }
        guard let url = configuration.defaultOllamaGenerateURL else { return false }

        var request = URLRequest(url: url, timeoutInterval: 120)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyHeaders(to: &request, apiKey: apiKey)
        request.httpBody = try encoder.encode(OllamaPreloadRequest(model: configuration.modelName))

        let (data, response) = try await session.data(for: request, delegate: redirectGuard)
        try Self.validate(response, body: data)
        return true
    }

    /// `complete` for callers that only need the text.
    func generate(
        configuration: OpenAICompatibleEndpointConfiguration,
        apiKey: String?,
        prompt: String,
        options: OpenAICompatibleGenerationOptions,
        onPartialRawText: (@MainActor (String) -> Void)?
    ) async throws -> String {
        try await complete(
            configuration: configuration,
            apiKey: apiKey,
            prompt: prompt,
            options: options,
            onPartialRawText: onPartialRawText
        ).text
    }

    /// Streams one completion. The request starts in the format this server and model are known to
    /// accept; when the server refuses one of the optional fields by name (a 400 or 422 before any
    /// text), the request is sent again with that field renamed or dropped, never twice in the
    /// same format. The format that worked is remembered so later requests go right the first time.
    func complete(
        configuration: OpenAICompatibleEndpointConfiguration,
        apiKey: String?,
        prompt: String,
        options: OpenAICompatibleGenerationOptions,
        onPartialRawText: (@MainActor (String) -> Void)?
    ) async throws -> OpenAICompatibleCompletion {
        guard !configuration.modelName.isEmpty else {
            throw OpenAICompatibleEndpointError.emptyModelName
        }

        var dialect = dialectMemory.dialect(for: configuration) ?? .initial(for: configuration)
        // Guards against a server that refuses both names of the cap, which would otherwise swap
        // them back and forth until the attempts run out.
        var triedDialects: Set<OpenAICompatibleRequestDialect> = [dialect]
        var attempt = 0
        while true {
            attempt += 1
            do {
                let request = try makeGenerationRequest(
                    configuration: configuration,
                    apiKey: apiKey,
                    prompt: prompt,
                    options: options,
                    dialect: dialect
                )
                let output = try await streamCompletion(
                    request,
                    mode: configuration.apiMode,
                    maxPredictionTokens: options.maxPredictionTokens,
                    onPartialRawText: onPartialRawText
                )
                if attempt > 1 { dialectMemory.remember(dialect, for: configuration) }
                return output
            } catch OpenAICompatibleClientError.server(let rejection) {
                guard attempt < Self.maximumAttempts,
                      let adjusted = dialect.adjusted(
                          after: rejection,
                          userFields: configuration.extraParameters.fieldNames
                      ),
                      triedDialects.insert(adjusted).inserted else {
                    // The backend behind this address may have changed since the format was learned,
                    // and may refuse it in words Cotabby does not recognize. Starting the next
                    // request from the initial format keeps that from failing until relaunch.
                    if [400, 422].contains(rejection.statusCode) { dialectMemory.forget(configuration) }
                    throw OpenAICompatibleClientError.server(rejection)
                }
                // Only the status and Cotabby's own field names reach the log: anything the server
                // wrote, `param` included, can echo request content.
                CotabbyLogger.runtime.info(
                    "Endpoint refused a request field; retrying with an adjusted request",
                    metadata: [
                        "status": .stringConvertible(rejection.statusCode),
                        "token_field": .string(adjusted.tokenLimitField.rawValue),
                        "sends_sampling": .stringConvertible(adjusted.sendsSampling),
                        "sends_reasoning_effort": .stringConvertible(adjusted.sendsReasoningEffort)
                    ]
                )
                dialect = adjusted
            }
        }
    }

    /// One request plus its corrections: the first attempt and one retry for each thing a server can
    /// refuse in turn (the cap's name, sampling, and reasoning).
    private static let maximumAttempts = 4

    private func makeGenerationRequest(
        configuration: OpenAICompatibleEndpointConfiguration,
        apiKey: String?,
        prompt: String,
        options: OpenAICompatibleGenerationOptions,
        dialect: OpenAICompatibleRequestDialect
    ) throws -> URLRequest {
        var request = URLRequest(
            url: configuration.apiURL(path: configuration.apiMode.route),
            timeoutInterval: 120
        )
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        applyHeaders(to: &request, apiKey: apiKey)
        let body = try requestBody(
            mode: configuration.apiMode,
            model: configuration.modelName,
            prompt: prompt,
            options: options,
            dialect: dialect
        )
        request.httpBody = try configuration.extraParameters.merged(into: body)
        return request
    }

    private func streamCompletion(
        _ request: URLRequest,
        mode: OpenAICompatibleAPIMode,
        maxPredictionTokens: Int,
        onPartialRawText: (@MainActor (String) -> Void)?
    ) async throws -> OpenAICompatibleCompletion {
        let limits = OpenAICompatibleStreamLimits.forRequest(maxPredictionTokens: maxPredictionTokens)
        let startedAt = ProcessInfo.processInfo.systemUptime
        let (bytes, response) = try await session.bytes(for: request, delegate: redirectGuard)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let body = await Self.errorBody(of: bytes)
            // `errorBody` keeps a partial body whatever ended the read. If that was this task being
            // cancelled, report the cancellation rather than a server failure.
            try Task.checkCancellation()
            try Self.validate(response, body: body)
        }
        try Self.validate(response, body: Data())

        var budget = OpenAICompatibleStreamBudget(limits: limits)
        var throttle = OpenAICompatiblePartialThrottle(minimumInterval: partialUpdateInterval)
        var accumulated = ""
        var finishReason: String?
        var completion: OpenAICompatibleCompletion {
            OpenAICompatibleCompletion(text: accumulated, stopReason: finishReason.map(OpenAICompatibleStopReason.init))
        }
        var sawEvent = false
        for try await line in Self.lines(of: bytes, limits: limits) {
            try Task.checkCancellation()
            try budget.checkElapsed(ProcessInfo.processInfo.systemUptime - startedAt)
            switch try OpenAICompatibleSSEDecoder.decode(line, mode: mode) {
            case .ignore:
                continue
            case .done:
                sawEvent = true
                return completion
            case .finished(let reason):
                // A blocked answer can be this one event and then the end, without "[DONE]".
                sawEvent = true
                finishReason = reason
            case .text(let text, let reason):
                sawEvent = true
                finishReason = reason ?? finishReason
                try budget.spend(text)
                accumulated += text
                // Every callback makes the engine normalize the whole answer on the main actor, so
                // pace them; the returned text below is always complete.
                if throttle.shouldEmit(at: ProcessInfo.processInfo.systemUptime) {
                    onPartialRawText?(accumulated)
                }
            case .error(let message):
                throw OpenAICompatibleClientError.streamError(message)
            }
        }

        // The line stream finishes quietly, not with an error, when this task is cancelled.
        try Task.checkCancellation()
        guard sawEvent else { throw OpenAICompatibleClientError.malformedResponse }
        return completion
    }

    /// Reads at most `maximumErrorBodyBytes` of a failed streaming response, so the server's
    /// explanation reaches the user without letting an error page grow without bound.
    nonisolated private static func errorBody(of bytes: URLSession.AsyncBytes) async -> Data {
        var body = Data()
        do {
            for try await byte in bytes {
                body.append(byte)
                if body.count >= maximumErrorBodyBytes { break }
            }
        } catch {
            // A body that fails mid-read still says something; keep what arrived.
        }
        return body
    }

    nonisolated private static let maximumErrorBodyBytes = 16 * 1_024

    /// Reads the body byte by byte on a detached task and yields whole SSE lines. Iterating bytes on
    /// the main actor would hop executors per byte; this keeps the per-line cost `bytes.lines` had
    /// while adding the line and response caps it lacked. Ending or abandoning the stream (a
    /// returned answer, a thrown limit, a cancelled request) cancels the reader, which cancels the
    /// URLSession task.
    nonisolated private static func lines(
        of bytes: URLSession.AsyncBytes,
        limits: OpenAICompatibleStreamLimits
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let reader = Task.detached {
                var splitter = OpenAICompatibleSSELineSplitter(
                    maxLineBytes: limits.maxLineBytes,
                    maxResponseBytes: limits.maxResponseBytes
                )
                do {
                    for try await byte in bytes {
                        if let line = try splitter.append(byte) {
                            continuation.yield(line)
                        }
                    }
                    if let line = splitter.finish() {
                        continuation.yield(line)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in reader.cancel() }
        }
    }

    private func applyHeaders(to request: inout URLRequest, apiKey: String?) {
        let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
    }

    private func requestBody(
        mode: OpenAICompatibleAPIMode,
        model: String,
        prompt: String,
        options: OpenAICompatibleGenerationOptions,
        dialect: OpenAICompatibleRequestDialect
    ) throws -> Data {
        switch mode {
        case .completions:
            return try encoder.encode(
                CompletionRequest(model: model, prompt: prompt, options: options, dialect: dialect)
            )
        case .chatCompletions:
            return try encoder.encode(
                ChatCompletionRequest(model: model, prompt: prompt, options: options, dialect: dialect)
            )
        }
    }

    /// `body` is the response body for a failed request (or empty when there is none to read), so
    /// the thrown error carries what the server said rather than only its status code.
    private static func validate(_ response: URLResponse, body: Data) throws {
        guard let http = response as? HTTPURLResponse else {
            throw OpenAICompatibleClientError.invalidResponse
        }
        // Same-server redirects are followed before this point, so a 3xx here is one the redirect
        // guard refused.
        if (300..<400).contains(http.statusCode) {
            throw OpenAICompatibleClientError.redirectRefused(statusCode: http.statusCode)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw OpenAICompatibleClientError.server(
                OpenAICompatibleServerError(statusCode: http.statusCode, body: body)
            )
        }
    }
}

/// Refuses any redirect that would carry an endpoint request to a different server.
///
/// It is both the default session's delegate and the task delegate of every request the client
/// sends, so the rule applies to the streaming call regardless of which session runs it. URLSession
/// calls it on its delegate queue; it holds no state, so it is safe from any thread.
nonisolated final class OpenAICompatibleRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        // Compare with the original request, not the current one, so a chain of hops can never
        // drift away from the configured server one step at a time.
        let allowed = OpenAICompatibleRedirectPolicy.allowsRedirect(
            from: task.originalRequest?.url,
            to: request.url
        )
        // nil tells URLSession to deliver the 3xx response instead of following it.
        completionHandler(allowed ? request : nil)
    }
}

nonisolated enum OpenAICompatibleSSEEvent: Equatable {
    case ignore
    case done
    /// Servers usually send the reason in a chunk of its own, but may attach it to the last text.
    case text(String, finishReason: String? = nil)
    case finished(reason: String)
    case error(String)
}

/// Pure line decoder for OpenAI's data-only SSE streams.
nonisolated enum OpenAICompatibleSSEDecoder {
    static func decode(
        _ line: String,
        mode: OpenAICompatibleAPIMode,
        decoder: JSONDecoder = JSONDecoder()
    ) throws -> OpenAICompatibleSSEEvent {
        var payload = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !payload.isEmpty else { return .ignore }
        if isMetadataLine(payload) {
            return .ignore
        }
        if payload.hasPrefix("data:") {
            payload.removeFirst("data:".count)
            payload = payload.trimmingCharacters(in: .whitespaces)
        }
        if payload == "[DONE]" { return .done }
        guard let data = payload.data(using: .utf8) else {
            throw OpenAICompatibleClientError.malformedResponse
        }
        return event(from: try streamChunk(from: data, decoder: decoder), mode: mode)
    }

    private static func streamChunk(from data: Data, decoder: JSONDecoder) throws -> StreamChunk {
        do {
            return try decoder.decode(StreamChunk.self, from: data)
        } catch {
            throw OpenAICompatibleClientError.malformedResponse
        }
    }

    private static func event(
        from chunk: StreamChunk,
        mode: OpenAICompatibleAPIMode
    ) -> OpenAICompatibleSSEEvent {
        if let message = chunk.error?.message, !message.isEmpty { return .error(message) }
        guard let choice = chunk.choices?.first else { return .ignore }
        let text: String? = switch mode {
        case .completions: choice.text
        case .chatCompletions: choice.delta?.content ?? choice.message?.content
        }
        let finishReason = choice.finishReason?.value
        guard let text, !text.isEmpty else {
            return finishReason.map { .finished(reason: $0) } ?? .ignore
        }
        return .text(text, finishReason: finishReason)
    }

    private static func isMetadataLine(_ payload: String) -> Bool {
        [":", "event:", "id:", "retry:"].contains { payload.hasPrefix($0) }
    }
}

private nonisolated struct ModelListResponse: Decodable {
    let data: [OpenAICompatibleModelOption]
}

/// Ollama treats an empty, non-streaming generate request as a model load. `keep_alive = -1`
/// keeps the weights resident until Ollama is stopped or explicitly asked to unload them.
private nonisolated struct OllamaPreloadRequest: Encodable {
    let model: String
    let prompt = ""
    let stream = false
    let keepAlive = -1

    private enum CodingKeys: String, CodingKey {
        case model, prompt, stream
        case keepAlive = "keep_alive"
    }
}

/// A JSON key chosen at run time. The request dialect decides some field names (`max_tokens` or
/// `max_completion_tokens`) and whether others are sent at all, which fixed `CodingKeys` cannot express.
private nonisolated struct DynamicCodingKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(_ stringValue: String) { self.stringValue = stringValue }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

/// The optional fields both request shapes share, written as the dialect says.
private nonisolated func encodeDialectFields(
    into container: inout KeyedEncodingContainer<DynamicCodingKey>,
    options: OpenAICompatibleGenerationOptions,
    dialect: OpenAICompatibleRequestDialect
) throws {
    try container.encode(options.maxPredictionTokens, forKey: DynamicCodingKey(dialect.tokenLimitField.rawValue))
    if dialect.sendsSampling {
        try container.encode(options.temperature, forKey: DynamicCodingKey("temperature"))
        try container.encode(options.topP, forKey: DynamicCodingKey("top_p"))
    }
}

private nonisolated struct CompletionRequest: Encodable {
    let model: String
    let prompt: String
    let options: OpenAICompatibleGenerationOptions
    let dialect: OpenAICompatibleRequestDialect

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: DynamicCodingKey.self)
        try container.encode(model, forKey: DynamicCodingKey("model"))
        try container.encode(prompt, forKey: DynamicCodingKey("prompt"))
        try container.encode(true, forKey: DynamicCodingKey("stream"))
        try encodeDialectFields(into: &container, options: options, dialect: dialect)
    }
}

private nonisolated struct ChatCompletionRequest: Encodable {
    struct Message: Encodable {
        let role: String
        let content: String
    }

    let model: String
    let messages: [Message]
    let options: OpenAICompatibleGenerationOptions
    let dialect: OpenAICompatibleRequestDialect

    init(
        model: String,
        prompt: String,
        options: OpenAICompatibleGenerationOptions,
        dialect: OpenAICompatibleRequestDialect
    ) {
        self.model = model
        // The shared prompt is shaped as a base-model continuation and intentionally ends at the
        // caret. Chat models otherwise tend to answer by repeating that final line, which Cotabby
        // correctly normalizes away and makes the user wait for a suggestion that never appears.
        // A short instruction in the same user message preserves the single-message wire contract
        // while making the expected output explicit for instruction-tuned endpoint models.
        messages = [Message(
            role: "user",
            content: "Continue the text at the end of the context. Reply with only new continuation " +
                "text; do not repeat or quote existing text.\n\n" + prompt
        )]
        self.options = options
        self.dialect = dialect
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: DynamicCodingKey.self)
        try container.encode(model, forKey: DynamicCodingKey("model"))
        try container.encode(messages, forKey: DynamicCodingKey("messages"))
        try container.encode(true, forKey: DynamicCodingKey("stream"))
        try encodeDialectFields(into: &container, options: options, dialect: dialect)
        // Autocomplete needs visible continuation tokens immediately. Reasoning-capable models can
        // otherwise spend Cotabby's entire short token budget on an invisible thinking channel.
        // Servers that refuse "none" say so, and the dialect then stops sending it.
        if dialect.sendsReasoningEffort {
            try container.encode("none", forKey: DynamicCodingKey("reasoning_effort"))
        }
    }
}

/// Remembers the request format a server and model accepted after correcting Cotabby, keyed by
/// server origin, base path, model, route, and the user's extra fields, so any different request starts
/// fresh. The path counts because one gateway host can put different backends behind `/openai/v1` and
/// `/ollama/v1`. The extra fields count because they change what a model accepts: one may refuse
/// `temperature` only while the user's `reasoning_effort` is on.
///
/// Owned by `OpenAICompatibleAPIClient` for the app's lifetime and only touched on the main actor.
/// It is deliberately in memory: a server upgrade can change what it accepts, and relearning costs
/// one failed request per launch.
@MainActor
final class OpenAICompatibleDialectMemory {
    private struct Key: Hashable {
        let origin: String
        let basePath: String
        let model: String
        let mode: OpenAICompatibleAPIMode
        let extraParameters: OpenAICompatibleExtraParameters
    }

    private var dialects: [Key: OpenAICompatibleRequestDialect] = [:]
    /// Bounds the table for a user who tries many models; relearning is cheap.
    private let capacity = 64

    func dialect(for configuration: OpenAICompatibleEndpointConfiguration) -> OpenAICompatibleRequestDialect? {
        key(for: configuration).flatMap { dialects[$0] }
    }

    func remember(_ dialect: OpenAICompatibleRequestDialect, for configuration: OpenAICompatibleEndpointConfiguration) {
        guard let key = key(for: configuration) else { return }
        if dialects.count >= capacity, dialects[key] == nil { dialects.removeAll() }
        dialects[key] = dialect
    }

    func forget(_ configuration: OpenAICompatibleEndpointConfiguration) {
        guard let key = key(for: configuration) else { return }
        dialects[key] = nil
    }

    private func key(for configuration: OpenAICompatibleEndpointConfiguration) -> Key? {
        guard let origin = OpenAICompatibleEndpointOrigin(url: configuration.baseURL) else { return nil }
        // The configuration already strips trailing slashes, so one address has one path.
        return Key(
            origin: origin.serialized,
            basePath: configuration.baseURL.path,
            model: configuration.modelName,
            mode: configuration.apiMode,
            extraParameters: configuration.extraParameters
        )
    }
}

private nonisolated struct StreamChunk: Decodable {
    struct ErrorPayload: Decodable { let message: String }

    let choices: [StreamChoice]?
    let error: ErrorPayload?
}

private nonisolated struct StreamChoice: Decodable {
    let text: String?
    let delta: StreamContent?
    let message: StreamContent?
    let finishReason: StreamFinishReason?

    private enum CodingKeys: String, CodingKey {
        case text, delta, message
        case finishReason = "finish_reason"
    }
}

private nonisolated struct StreamContent: Decodable {
    let content: String?
}

/// Only informative, so a server that sends something other than a string there must not have its
/// whole answer refused as malformed. An empty string is no reason either.
private nonisolated struct StreamFinishReason: Decodable {
    let value: String?

    init(from decoder: Decoder) throws {
        let reason = try? decoder.singleValueContainer().decode(String.self)
        value = reason?.isEmpty == false ? reason : nil
    }
}
