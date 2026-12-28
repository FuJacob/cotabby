import Foundation
import XCTest
@testable import Cotabby

/// Locks the endpoint engine's adapter contract: request knobs reach the wire, endpoint and
/// transport failures are translated into Cotabby's `SuggestionClientError` vocabulary, and the
/// Ollama warmup only ever targets the default local server. A URLProtocol stub stands in for the
/// server so no network or model is involved.
@MainActor
final class OpenAICompatibleSuggestionEngineTests: XCTestCase {

    override func tearDown() {
        EngineStubURLProtocol.handler = nil
        EngineStubURLProtocol.requestedURLs = []
        super.tearDown()
    }

    func test_generation_sendsRequestKnobsAndReturnsRawText() async throws {
        EngineStubURLProtocol.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer key-123")
            let json = try Self.jsonBody(request)
            XCTAssertEqual(json["model"] as? String, "local-model")
            XCTAssertEqual(json["prompt"] as? String, "PROMPT")
            XCTAssertEqual(json["max_tokens"] as? Int, 8)
            XCTAssertEqual(json["temperature"] as? Double, 0.1)
            XCTAssertEqual(json["top_p"] as? Double, 0.7)
            return Self.sse(request, "data: {\"choices\":[{\"text\":\" world\"}]}\n\ndata: [DONE]\n\n")
        }
        let engine = makeEngine(mode: .completions, apiKey: "key-123")

        let result = try await engine.generateSuggestion(
            for: CotabbyTestFixtures.suggestionRequest(generation: 7)
        )

        XCTAssertEqual(result.rawText, " world")
        XCTAssertEqual(result.generation, 7)
    }

    func test_configurationAndModelErrors_surfaceAsUnavailable() async {
        let invalidURLEngine = makeEngine(configuration: { throw OpenAICompatibleEndpointError.invalidBaseURL })
        await assertThrows(
            invalidURLEngine,
            .unavailable(OpenAICompatibleEndpointError.invalidBaseURL.localizedDescription)
        )

        let blankModelEngine = makeEngine(modelName: "  ")
        await assertThrows(
            blankModelEngine,
            .unavailable("Choose or enter a model before generating suggestions.")
        )
    }

    /// The coordinator logs this message, so it must never carry what the server wrote.
    func test_transportAndStreamErrors_surfaceAsGenerationFailedWithoutServerText() async {
        EngineStubURLProtocol.handler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"error":"typed text"}"#.utf8))
        }
        await assertThrows(makeEngine(), .generationFailed("The server rejected the request (HTTP 500)."))

        EngineStubURLProtocol.handler = { request in
            Self.sse(request, "data: {\"error\":{\"message\":\"model missing\"}}\n\n")
        }
        await assertThrows(makeEngine(), .generationFailed("The endpoint reported an error in its stream."))
    }

    func test_prewarm_preloadsOnlyTheDefaultOllamaEndpoint() async {
        EngineStubURLProtocol.handler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"done":true}"#.utf8))
        }

        await makeEngine(baseURL: "https://models.example.com/v1")
            .prewarm(for: CotabbyTestFixtures.suggestionRequest())
        XCTAssertTrue(EngineStubURLProtocol.requestedURLs.isEmpty, "Generic endpoints must never receive /api/generate")

        await makeEngine().prewarm(for: CotabbyTestFixtures.suggestionRequest())
        XCTAssertEqual(EngineStubURLProtocol.requestedURLs, ["http://127.0.0.1:11434/api/generate"])
    }

    func test_generation_reportsOutcomesAndStopsSendingWhilePaused() async {
        let reporter = RecordingHealthReporter()
        EngineStubURLProtocol.handler = { request in
            Self.sse(request, "data: {\"choices\":[{\"text\":\" world\"}]}\n\ndata: [DONE]\n\n")
        }
        let engine = makeEngine(reporter: reporter)

        _ = try? await engine.generateSuggestion(for: CotabbyTestFixtures.suggestionRequest())
        XCTAssertEqual(reporter.successes, ["local-model"])

        EngineStubURLProtocol.handler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }
        _ = try? await engine.generateSuggestion(for: CotabbyTestFixtures.suggestionRequest())
        XCTAssertEqual(reporter.failures, 1)

        reporter.pausedReason = "Paused after the same error 3 times: typed text"
        EngineStubURLProtocol.requestedURLs = []
        // The reason can quote the server, so it stays out of the error the coordinator logs.
        await assertThrows(engine, .unavailable("Endpoint requests are paused after repeated errors."))
        XCTAssertTrue(EngineStubURLProtocol.requestedURLs.isEmpty, "A paused endpoint receives nothing")
    }

    func test_generation_reportsAnAnswerWithoutVisibleTextAsEmpty() async {
        let reporter = RecordingHealthReporter()
        let engine = makeEngine(reporter: reporter)
        // The last reason is not a string: ignored rather than refused as a malformed answer.
        for choice in ["", "{\"text\":\" \\n\"}", "{\"text\":\"\",\"finish_reason\":\"length\"}",
                       "{\"text\":\" \",\"finish_reason\":\"length\"}", "{\"text\":\"\",\"finish_reason\":\"stop\"}",
                       "{\"text\":\"\",\"finish_reason\":\"content_filter\"}", "{\"text\":\"\",\"finish_reason\":2}"] {
            EngineStubURLProtocol.handler = { request in
                Self.sse(request, "data: {\"choices\":[\(choice)]}\n\ndata: [DONE]\n\n")
            }
            _ = try? await engine.generateSuggestion(for: CotabbyTestFixtures.suggestionRequest())
        }
        XCTAssertEqual(reporter.empties, [nil, nil, .tokenLimit, .tokenLimit, .finished, .contentFilter, nil])
        XCTAssertTrue(reporter.successes.isEmpty)
        XCTAssertEqual(reporter.failures, 0)
    }

    func test_generation_reportsTheHealthGenerationItStartedWith() async {
        let reporter = RecordingHealthReporter()
        reporter.healthGeneration = 7
        // The user picks another model while the request is in flight.
        EngineStubURLProtocol.handler = { request in
            DispatchQueue.main.sync { MainActor.assumeIsolated { reporter.healthGeneration = 8 } }
            return Self.sse(request, "data: {\"choices\":[{\"text\":\" world\"}]}\n\ndata: [DONE]\n\n")
        }
        let engine = makeEngine(reporter: reporter)
        _ = try? await engine.generateSuggestion(for: CotabbyTestFixtures.suggestionRequest())
        XCTAssertEqual(reporter.generations, [7])
    }

    // MARK: - Helpers

    private func makeEngine(
        baseURL: String = OpenAICompatibleEndpointConfiguration.defaultBaseURLString,
        modelName: String = "local-model",
        mode: OpenAICompatibleAPIMode = .completions,
        apiKey: String? = nil
    ) -> OpenAICompatibleSuggestionEngine {
        makeEngine(
            configuration: {
                try OpenAICompatibleEndpointConfiguration(
                    baseURLString: baseURL,
                    modelName: modelName,
                    apiMode: mode
                )
            },
            apiKey: apiKey
        )
    }

    private func makeEngine(reporter: OpenAICompatibleHealthReporting) -> OpenAICompatibleSuggestionEngine {
        makeEngine(
            configuration: {
                try OpenAICompatibleEndpointConfiguration(
                    baseURLString: OpenAICompatibleEndpointConfiguration.defaultBaseURLString,
                    modelName: "local-model",
                    apiMode: .completions
                )
            },
            reporter: reporter
        )
    }

    private func makeEngine(
        configuration: @escaping @MainActor () throws -> OpenAICompatibleEndpointConfiguration,
        apiKey: String? = nil,
        reporter: OpenAICompatibleHealthReporting? = nil
    ) -> OpenAICompatibleSuggestionEngine {
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [EngineStubURLProtocol.self]
        let client = OpenAICompatibleAPIClient(session: URLSession(configuration: sessionConfiguration))
        let engine = OpenAICompatibleSuggestionEngine(
            client: client,
            configurationProvider: configuration,
            apiKeyProvider: { apiKey },
            healthReporter: reporter
        )
        if let reporter { TestLifetime.retain(reporter) }
        TestLifetime.retain(client)
        return TestLifetime.retain(engine)
    }

    private func assertThrows(
        _ engine: OpenAICompatibleSuggestionEngine,
        _ expected: SuggestionClientError,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            _ = try await engine.generateSuggestion(for: CotabbyTestFixtures.suggestionRequest())
            XCTFail("Expected \(expected)", file: file, line: line)
        } catch let error as SuggestionClientError {
            switch (error, expected) {
            case let (.unavailable(actual), .unavailable(wanted)),
                 let (.generationFailed(actual), .generationFailed(wanted)):
                XCTAssertEqual(actual, wanted, file: file, line: line)
            default:
                XCTFail("Expected \(expected), got \(error)", file: file, line: line)
            }
        } catch {
            XCTFail("Expected SuggestionClientError, got \(error)", file: file, line: line)
        }
    }

    private static func sse(_ request: URLRequest, _ body: String) -> (HTTPURLResponse, Data) {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": "text/event-stream"]
        )!
        return (response, Data(body.utf8))
    }

    /// URLSession may move a POST body into `httpBodyStream` before the protocol sees it.
    private static func jsonBody(_ request: URLRequest) throws -> [String: Any] {
        var data = request.httpBody
        if data == nil, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var collected = Data()
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                collected.append(buffer, count: count)
            }
            data = collected
        }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(data)) as? [String: Any])
    }
}

private final class EngineStubURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    nonisolated(unsafe) static var requestedURLs: [String] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requestedURLs.append(request.url?.absoluteString ?? "")
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

/// Records what the engine reports, and lets a test pause it.
@MainActor
private final class RecordingHealthReporter: OpenAICompatibleHealthReporting {
    var pausedReason: String?
    var healthGeneration: UInt64 = 0
    private(set) var successes: [String] = []
    private(set) var empties: [OpenAICompatibleStopReason?] = []
    private(set) var failures = 0
    private(set) var generations: [UInt64] = []

    deinit {}

    func recordGenerationSuccess(model: String, latency: TimeInterval, generation: UInt64) {
        successes.append(model)
        generations.append(generation)
    }
    func recordEmptyGeneration(model: String, stopReason: OpenAICompatibleStopReason?, generation: UInt64) {
        empties.append(stopReason)
        generations.append(generation)
    }
    func recordGenerationFailure(_ error: Error, generation: UInt64) {
        failures += 1
        generations.append(generation)
    }
}
