import Foundation
import Security
import XCTest
@testable import Cotabby

/// Locks the generic endpoint wire contract without requiring a local server. URL policy and SSE
/// parsing are pure; URLProtocol stubs exercise the real URLSession request paths and headers.
@MainActor
final class OpenAICompatibleAPIClientTests: XCTestCase {
    func test_modelSelectionResolver_reconcilesSavedSelectionWithDiscoveredCatalog() {
        let models = [
            OpenAICompatibleModelOption(id: "alpha"),
            OpenAICompatibleModelOption(id: "beta")
        ]
        let cases: [(current: String, catalog: [OpenAICompatibleModelOption], expected: String?, label: String)] = [
            ("", models, "alpha", "empty selection adopts the first discovered model"),
            ("beta", models, "beta", "an available selection is preserved"),
            ("  beta\n", models, "beta", "surrounding whitespace does not hide an available selection"),
            ("removed-model", models, "alpha", "a stale selection is replaced by the first model"),
            ("manual-model", [], nil, "an empty catalog leaves a manual identifier untouched")
        ]

        for testCase in cases {
            XCTAssertEqual(
                OpenAICompatibleModelSelectionResolver.preferredSelection(
                    currentSelection: testCase.current,
                    discoveredModels: testCase.catalog
                ),
                testCase.expected,
                testCase.label
            )
        }
    }

    func test_modelSelectionResolver_prefersRecommendedThenTextModelsForAProvider() {
        let catalog = ["babbage-002", "dall-e-3", "gpt-4.1-mini", "gpt-6-luna", "gpt-6.3-astra", "text-embedding-3-small"]
            .map(OpenAICompatibleModelOption.init(id:))
        let openAI = OpenAICompatibleProvider.openAI.profile

        XCTAssertEqual(
            OpenAICompatibleModelSelectionResolver.preferredSelection(
                currentSelection: "", discoveredModels: catalog, profile: openAI
            ),
            "gpt-6-luna"
        )
        XCTAssertEqual(
            OpenAICompatibleModelSelectionResolver.preferredSelection(
                currentSelection: "gpt-6.3-astra", discoveredModels: catalog, profile: openAI
            ),
            "gpt-6.3-astra",
            "An available choice is kept even when the provider advises against it"
        )
        let withoutRecommended = catalog.filter { $0.id != "gpt-6-luna" }
        XCTAssertEqual(
            OpenAICompatibleModelSelectionResolver.preferredSelection(
                currentSelection: "", discoveredModels: withoutRecommended, profile: openAI
            ),
            "babbage-002",
            "Then the first model nothing is known against, never an image or embedding model"
        )
    }

    override func tearDown() {
        EndpointStubURLProtocol.handler = nil
        EndpointStubURLProtocol.holdRequests = false
        EndpointStubURLProtocol.holdAfterResponse = false
        EndpointStubURLProtocol.onResponseDelivered = nil
        EndpointStubURLProtocol.onStart = nil
        EndpointStubURLProtocol.onStop = nil
        super.tearDown()
    }

    func test_configuration_normalizesBaseURLAndModelName() throws {
        let loopback = try configuration(baseURL: " http://127.0.0.1:11434/ ")
        XCTAssertEqual(loopback.baseURL.absoluteString, "http://127.0.0.1:11434/v1")
        XCTAssertEqual(loopback.apiURL(path: "models").absoluteString, "http://127.0.0.1:11434/v1/models")
        XCTAssertEqual(loopback.defaultOllamaGenerateURL?.absoluteString, "http://127.0.0.1:11434/api/generate")
        XCTAssertEqual(loopback.hostScope, .loopback)
        XCTAssertNil(loopback.privacyWarning)

        // Every spelling of the default Ollama root must normalize to the exact default string,
        // because the native preload route is gated on that string match.
        for spelling in ["http://127.0.0.1:11434", "HTTP://127.0.0.1:11434/v1", "http://127.0.0.1:11434/v1///"] {
            let normalized = try configuration(baseURL: spelling)
            XCTAssertEqual(normalized.baseURL.absoluteString, "http://127.0.0.1:11434/v1", spelling)
            XCTAssertNotNil(normalized.defaultOllamaGenerateURL, spelling)
        }

        let lan = try configuration(baseURL: "http://192.168.1.50:8000/v1/")
        XCTAssertEqual(lan.baseURL.absoluteString, "http://192.168.1.50:8000/v1")
        XCTAssertNil(lan.defaultOllamaGenerateURL, "Only the default Ollama root may receive /api/generate")
        XCTAssertEqual(lan.hostScope, .localNetwork)
        XCTAssertEqual(
            lan.privacyWarning,
            "Cotabby will send typed text, any enabled context, and your API key, if you entered one, " +
                "to this endpoint on your local network without encryption."
        )

        let publicHTTPS = try configuration(baseURL: "https://models.example.com/custom/v1")
        XCTAssertEqual(publicHTTPS.baseURL.absoluteString, "https://models.example.com/custom/v1")
        XCTAssertEqual(publicHTTPS.hostScope, .publicInternet)
        XCTAssertEqual(
            publicHTTPS.privacyWarning,
            "This endpoint is outside your Mac. Typed text and any enabled context will leave your device."
        )

        let padded = try OpenAICompatibleEndpointConfiguration(
            baseURLString: OpenAICompatibleEndpointConfiguration.defaultBaseURLString,
            modelName: "  llama3:8b \n",
            apiMode: .completions
        )
        XCTAssertEqual(padded.modelName, "llama3:8b")
    }

    /// The host scope decides both the privacy warning and whether plain HTTP is allowed, so each
    /// private-range boundary is pinned on both sides.
    func test_hostScope_classifiesLoopbackPrivateRangesAndPublicHosts() {
        let cases: [(host: String, expected: OpenAICompatibleHostScope)] = [
            ("localhost", .loopback),
            ("LOCALHOST", .loopback),
            ("ollama.localhost", .loopback),
            ("::1", .loopback),
            ("[::1]", .loopback),
            ("127.0.0.1", .loopback),
            ("127.20.30.40", .loopback),
            ("10.0.0.5", .localNetwork),
            ("172.16.0.1", .localNetwork),
            ("172.31.255.255", .localNetwork),
            ("172.15.0.1", .publicInternet),
            ("172.32.0.1", .publicInternet),
            ("192.168.1.50", .localNetwork),
            ("192.169.1.50", .publicInternet),
            ("169.254.10.20", .localNetwork),
            ("8.8.8.8", .publicInternet),
            ("256.1.1.1", .publicInternet),
            ("ollama.local", .localNetwork),
            ("fd00::1", .localNetwork),
            ("fc00::1", .localNetwork),
            ("fe80::1", .localNetwork),
            ("fec0::1", .publicInternet),
            ("2001:4860:4860::8888", .publicInternet),
            ("fdic.gov", .publicInternet),
            ("fe80.example.com", .publicInternet),
            ("internal-llm", .publicInternet),
            ("models.example.com", .publicInternet)
        ]

        for testCase in cases {
            XCTAssertEqual(
                OpenAICompatibleEndpointConfiguration.hostScope(for: testCase.host),
                testCase.expected,
                testCase.host
            )
        }
    }

    func test_configuration_rejectsInsecurePublicHTTPAndInvalidComponents() {
        for insecure in [
            "http://models.example.com/v1",
            "http://internal-llm:11434/v1",
            "http://[2001:4860:4860::8888]/v1"
        ] {
            XCTAssertThrowsError(try configuration(baseURL: insecure), insecure) { error in
                XCTAssertEqual(error as? OpenAICompatibleEndpointError, .insecurePublicHTTP)
            }
        }
        for invalid in [
            "",
            "localhost:11434",
            "file:///tmp/model",
            "ftp://127.0.0.1/v1",
            "https://host/v1?token=secret",
            "http://127.0.0.1:11434/v1#fragment",
            "http://user:password@127.0.0.1:11434/v1"
        ] {
            XCTAssertThrowsError(try configuration(baseURL: invalid), invalid) { error in
                XCTAssertEqual(error as? OpenAICompatibleEndpointError, .invalidBaseURL, invalid)
            }
        }
    }

    func test_sseDecoder_mapsEachLineShapeToOneEvent() throws {
        let cases: [(line: String, mode: OpenAICompatibleAPIMode, expected: OpenAICompatibleSSEEvent)] = [
            (#"data: {"choices":[{"text":" hel"}]}"#, .completions, .text(" hel")),
            (#"{"choices":[{"text":"bare"}]}"#, .completions, .text("bare")),
            (#"data: {"choices":[{"delta":{"content":"lo"}}]}"#, .chatCompletions, .text("lo")),
            (#"data: {"choices":[{"message":{"content":"whole"}}]}"#, .chatCompletions, .text("whole")),
            (
                #"data: {"choices":[{"delta":{"content":"d"},"message":{"content":"m"}}]}"#,
                .chatCompletions,
                .text("d")
            ),
            // Field/mode mismatches and empty payloads carry no visible text.
            (#"data: {"choices":[{"delta":{"content":"chat"}}]}"#, .completions, .ignore),
            (#"data: {"choices":[{"text":"legacy"}]}"#, .chatCompletions, .ignore),
            (#"data: {"choices":[{"delta":{"role":"assistant"}}]}"#, .chatCompletions, .ignore),
            (#"data: {"choices":[{"text":""}]}"#, .completions, .ignore),
            (#"data: {"choices":[]}"#, .completions, .ignore),
            (#"data: {}"#, .completions, .ignore),
            // SSE framing: blank lines, comments, and metadata fields are never payloads.
            ("", .completions, .ignore),
            ("   ", .completions, .ignore),
            (": keep-alive", .completions, .ignore),
            ("event: completion", .completions, .ignore),
            ("id: 42", .completions, .ignore),
            ("retry: 1000", .completions, .ignore),
            // The terminator is recognized with or without the space, prefix, or a CRLF remnant.
            ("data: [DONE]", .completions, .done),
            ("data:[DONE]", .chatCompletions, .done),
            ("[DONE]", .completions, .done),
            ("data: [DONE]\r", .completions, .done),
            // A non-empty error wins over any choices; an empty message is not an error.
            (#"data: {"error":{"message":"model missing"}}"#, .completions, .error("model missing")),
            (#"data: {"error":{"message":"boom"},"choices":[{"text":"x"}]}"#, .completions, .error("boom")),
            (#"data: {"error":{"message":""}}"#, .completions, .ignore)
        ]

        for testCase in cases {
            XCTAssertEqual(
                try OpenAICompatibleSSEDecoder.decode(testCase.line, mode: testCase.mode),
                testCase.expected,
                testCase.line
            )
        }
    }

    func test_sseDecoder_throwsMalformedResponseForNonJSONPayloads() {
        for line in ["data: {not json", "data: plain text", #"data: {"choices":"nope"}"#] {
            XCTAssertThrowsError(try OpenAICompatibleSSEDecoder.decode(line, mode: .completions), line) { error in
                XCTAssertEqual(error as? OpenAICompatibleClientError, .malformedResponse, line)
            }
        }
    }

    func test_fetchModels_usesModelsRouteAndBearerAuthorization() async throws {
        let client = makeClient()
        EndpointStubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:11434/v1/models")
            XCTAssertEqual(request.timeoutInterval, 10)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer secret")
            return Self.response(
                request: request,
                body: #"{"object":"list","data":[{"id":"zeta"},{"id":"alpha","owned_by":"library"}]}"#
            )
        }

        let models = try await client.fetchModels(
            configuration: configuration(),
            apiKey: "secret"
        )

        XCTAssertEqual(models.map(\.id), ["alpha", "zeta"])
    }

    func test_completionGeneration_postsStandardPayloadAndAccumulatesSSE() async throws {
        let client = makeClient()
        EndpointStubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:11434/v1/completions")
            XCTAssertEqual(request.timeoutInterval, 120)
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            let json = try Self.jsonBody(request)
            XCTAssertEqual(json["model"] as? String, "gemma4:12b-mlx")
            XCTAssertEqual(json["prompt"] as? String, "Complete this")
            XCTAssertEqual(json["stream"] as? Bool, true)
            XCTAssertEqual(json["max_tokens"] as? Int, 12)
            XCTAssertEqual(json["temperature"] as? Double, 0.2)
            XCTAssertEqual(json["top_p"] as? Double, 0.8)
            XCTAssertNil(json["messages"])
            XCTAssertNil(json["reasoning_effort"], "reasoning_effort belongs to the chat surface only")
            return Self.response(
                request: request,
                contentType: "text/event-stream",
                body: "data: {\"choices\":[{\"text\":\" hel\"}]}\n\n" +
                    "data: {\"choices\":[{\"text\":\"lo\"}]}\n\n" +
                    "data: [DONE]\n\n"
            )
        }
        var partials: [String] = []

        let output = try await client.generate(
            configuration: configuration(mode: .completions),
            apiKey: nil,
            prompt: "Complete this",
            options: .init(maxPredictionTokens: 12, temperature: 0.2, topP: 0.8),
            onPartialRawText: { partials.append($0) }
        )

        XCTAssertEqual(output, " hello")
        XCTAssertEqual(partials, [" hel", " hello"])
    }

    func test_defaultOllamaPreload_usesNativeRouteLongTimeoutAndKeepsModelResident() async throws {
        let client = makeClient()
        EndpointStubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:11434/api/generate")
            XCTAssertEqual(request.timeoutInterval, 120)
            XCTAssertEqual(request.httpMethod, "POST")
            let json = try Self.jsonBody(request)
            XCTAssertEqual(json["model"] as? String, "gemma4:12b-mlx")
            XCTAssertEqual(json["prompt"] as? String, "")
            XCTAssertEqual(json["stream"] as? Bool, false)
            XCTAssertEqual(json["keep_alive"] as? Int, -1)
            return Self.response(request: request, body: #"{"done":true}"#)
        }

        let didPreload = try await client.preloadDefaultOllamaModel(
            configuration: configuration(),
            apiKey: nil
        )

        XCTAssertTrue(didPreload)
    }

    func test_nonDefaultEndpoint_doesNotReceiveOllamaPreloadRequest() async throws {
        let client = makeClient()
        EndpointStubURLProtocol.handler = { _ in
            XCTFail("A generic endpoint must not receive Ollama's native preload request")
            throw URLError(.badServerResponse)
        }

        let didPreload = try await client.preloadDefaultOllamaModel(
            configuration: configuration(baseURL: "https://models.example.com/v1"),
            apiKey: nil
        )

        XCTAssertFalse(didPreload)
    }

    func test_chatGeneration_postsSingleUserMessageAndReadsDeltaContent() async throws {
        let client = makeClient()
        EndpointStubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:11434/v1/chat/completions")
            let json = try Self.jsonBody(request)
            let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
            XCTAssertEqual(messages.count, 1)
            XCTAssertEqual(messages.first?["role"] as? String, "user")
            XCTAssertEqual(
                messages.first?["content"] as? String,
                "Continue the text at the end of the context. Reply with only new continuation " +
                    "text; do not repeat or quote existing text.\n\nContinue me"
            )
            XCTAssertEqual(json["stream"] as? Bool, true)
            XCTAssertEqual(json["max_tokens"] as? Int, 8)
            XCTAssertEqual(json["reasoning_effort"] as? String, "none")
            XCTAssertNil(json["prompt"])
            return Self.response(
                request: request,
                contentType: "text/event-stream",
                body: "data: {\"choices\":[{\"delta\":{\"content\":\" next\"}}]}\n\n" +
                    "data: [DONE]\n\n"
            )
        }

        let output = try await client.generate(
            configuration: configuration(mode: .chatCompletions),
            apiKey: nil,
            prompt: "Continue me",
            options: Self.options,
            onPartialRawText: nil
        )

        XCTAssertEqual(output, " next")
    }

    func test_generationMapsNonSuccessStatus() async {
        let client = makeClient()
        EndpointStubURLProtocol.handler = { request in
            Self.response(request: request, statusCode: 401, body: #"{"error":{"message":"unauthorized"}}"#)
        }

        do {
            _ = try await client.generate(
                configuration: configuration(),
                apiKey: nil,
                prompt: "text",
                options: Self.options,
                onPartialRawText: nil
            )
            XCTFail("Expected the HTTP error")
        } catch let error as OpenAICompatibleClientError {
            XCTAssertEqual(
                error,
                .server(OpenAICompatibleServerError(statusCode: 401, message: "unauthorized")),
                "The server's own message is kept, not only its status"
            )
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func test_openAIHost_sendsMaxCompletionTokensFromTheFirstRequest() async throws {
        let client = makeClient()
        EndpointStubURLProtocol.handler = { request in
            let json = try Self.jsonBody(request)
            XCTAssertEqual(json["max_completion_tokens"] as? Int, 8)
            XCTAssertNil(json["max_tokens"], "Never send both cap fields")
            XCTAssertEqual(json["reasoning_effort"] as? String, "none")
            return Self.response(
                request: request,
                contentType: "text/event-stream",
                body: "data: {\"choices\":[{\"delta\":{\"content\":\" ok\"}}]}\n\ndata: [DONE]\n\n"
            )
        }

        let output = try await client.generate(
            configuration: configuration(baseURL: "https://api.openai.com/v1"),
            apiKey: "sk-test",
            prompt: "text",
            options: Self.options,
            onPartialRawText: nil
        )
        XCTAssertEqual(output, " ok")
    }

    func test_generation_retriesWithTheFieldTheServerAsksForAndRemembersIt() async throws {
        let client = makeClient()
        var bodies: [[String: Any]] = []
        EndpointStubURLProtocol.handler = { request in
            let json = try Self.jsonBody(request)
            bodies.append(json)
            if json["max_tokens"] != nil {
                return Self.response(
                    request: request,
                    statusCode: 400,
                    body: #"{"error":{"message":"Unsupported parameter: 'max_tokens' is not supported with this model. "# +
                        #"Use 'max_completion_tokens' instead.","type":"invalid_request_error","param":"max_tokens","# +
                        #""code":"unsupported_parameter"}}"#
                )
            }
            return Self.response(
                request: request,
                contentType: "text/event-stream",
                body: "data: {\"choices\":[{\"delta\":{\"content\":\" fixed\"}}]}\n\ndata: [DONE]\n\n"
            )
        }
        // A proxy in front of OpenAI: not OpenAI's host, so the first request is the standard one.
        let endpoint = try configuration(baseURL: "https://proxy.example.com/v1")

        let first = try await client.generate(
            configuration: endpoint, apiKey: nil, prompt: "text", options: Self.options, onPartialRawText: nil
        )
        XCTAssertEqual(first, " fixed")
        XCTAssertEqual(bodies.count, 2, "One refused request, one corrected retry")
        XCTAssertEqual(bodies.last?["max_completion_tokens"] as? Int, 8)
        XCTAssertNil(bodies.last?["max_tokens"])

        _ = try await client.generate(
            configuration: endpoint, apiKey: nil, prompt: "text", options: Self.options, onPartialRawText: nil
        )
        XCTAssertEqual(bodies.count, 3, "The corrected request is remembered, so no second refusal")
        XCTAssertEqual(bodies.last?["max_completion_tokens"] as? Int, 8)
    }

    func test_generation_correctsEveryFieldAServerRefusesOneAtATime() async throws {
        let client = makeClient()
        var requestCount = 0
        EndpointStubURLProtocol.handler = { request in
            requestCount += 1
            let json = try Self.jsonBody(request)
            for field in ["max_tokens", "temperature", "reasoning_effort"] where json[field] != nil {
                return Self.unsupportedField(field, request: request)
            }
            return Self.response(
                request: request,
                contentType: "text/event-stream",
                body: "data: {\"choices\":[{\"delta\":{\"content\":\" fixed\"}}]}\n\ndata: [DONE]\n\n"
            )
        }
        let endpoint = try configuration(baseURL: "https://proxy.example.com/v1")

        for expectedCount in [4, 5] {
            let output = try await client.generate(
                configuration: endpoint, apiKey: nil, prompt: "text", options: Self.options, onPartialRawText: nil
            )
            XCTAssertEqual(output, " fixed")
            XCTAssertEqual(requestCount, expectedCount, "Three corrections once, then none")
        }
    }

    func test_generation_neverRepeatsAFormatWhenBothCapNamesAreRefused() async throws {
        let client = makeClient()
        var requestCount = 0
        EndpointStubURLProtocol.handler = { request in
            requestCount += 1
            let json = try Self.jsonBody(request)
            let field = json["max_tokens"] != nil ? "max_tokens" : "max_completion_tokens"
            return Self.unsupportedField(field, request: request)
        }

        do {
            _ = try await client.generate(
                configuration: configuration(), apiKey: nil, prompt: "text", options: Self.options, onPartialRawText: nil
            )
            XCTFail("Expected the rejection")
        } catch is OpenAICompatibleClientError {
            XCTAssertEqual(requestCount, 2)
        }
    }

    func test_generation_returnsToTheInitialFormatWhenTheRememberedOneStopsWorking() async throws {
        let client = makeClient()
        var refusedField = "max_tokens"
        var fields: [String] = []
        EndpointStubURLProtocol.handler = { request in
            let json = try Self.jsonBody(request)
            let field = json["max_tokens"] != nil ? "max_tokens" : "max_completion_tokens"
            fields.append(field)
            guard field != refusedField else {
                // The replacement backend refuses the learned format without naming the field.
                return refusedField == "max_tokens"
                    ? Self.unsupportedField(field, request: request)
                    : Self.response(request: request, statusCode: 400, body: #"{"error":"bad request"}"#)
            }
            return Self.response(
                request: request,
                contentType: "text/event-stream",
                body: "data: {\"choices\":[{\"delta\":{\"content\":\" ok\"}}]}\n\ndata: [DONE]\n\n"
            )
        }
        let endpoint = try configuration(baseURL: "https://proxy.example.com/v1")
        func generate() async throws -> String {
            try await client.generate(
                configuration: endpoint, apiKey: nil, prompt: "text", options: Self.options, onPartialRawText: nil
            )
        }

        _ = try await generate()
        refusedField = "max_completion_tokens"
        do {
            _ = try await generate()
            XCTFail("Expected the unrecognized rejection")
        } catch is OpenAICompatibleClientError {}
        let recovered = try await generate()

        XCTAssertEqual(recovered, " ok")
        XCTAssertEqual(fields, ["max_tokens", "max_completion_tokens", "max_completion_tokens", "max_tokens"])
    }

    func test_generation_relearnsTheFormatWhenTheUsersFieldsChange() async throws {
        let client = makeClient()
        var bodies: [[String: Any]] = []
        // Like a model that takes sampling only while it is not reasoning.
        EndpointStubURLProtocol.handler = { request in
            let json = try Self.jsonBody(request)
            bodies.append(json)
            if json["reasoning_effort"] as? String == "low", json["temperature"] != nil {
                return Self.unsupportedField("temperature", request: request)
            }
            return Self.response(
                request: request,
                contentType: "text/event-stream",
                body: "data: {\"choices\":[{\"delta\":{\"content\":\" ok\"}}]}\n\ndata: [DONE]\n\n"
            )
        }
        func generate(extra: String) async throws {
            _ = try await client.generate(
                configuration: OpenAICompatibleEndpointConfiguration(
                    baseURLString: "https://proxy.example.com/v1",
                    modelName: "model",
                    apiMode: .chatCompletions,
                    extraParameters: OpenAICompatibleExtraParameters(text: extra)
                ),
                apiKey: nil, prompt: "text", options: Self.options, onPartialRawText: nil
            )
        }

        try await generate(extra: #"{"reasoning_effort": "low"}"#)
        XCTAssertNil(bodies.last?["temperature"], "Learned: no sampling while reasoning")
        try await generate(extra: #"{ "reasoning_effort":"low" }"#)
        XCTAssertEqual(bodies.count, 3, "The same fields, spaced differently, reuse what was learned")

        try await generate(extra: "")
        XCTAssertNotNil(bodies.last?["temperature"], "Without the override, sampling is sent again")
        XCTAssertNotNil(bodies.last?["top_p"])
    }

    func test_dialectMemory_keepsBackendsBehindOneHostApart() throws {
        let memory = TestLifetime.retain(OpenAICompatibleDialectMemory())
        let openAI = try configuration(baseURL: "https://gateway.example.com/openai/v1")
        memory.remember(.openAIChat, for: openAI)

        XCTAssertEqual(memory.dialect(for: openAI), .openAIChat)
        XCTAssertEqual(
            memory.dialect(for: try configuration(baseURL: "https://gateway.example.com/openai/v1/")),
            .openAIChat,
            "A trailing slash is the same backend"
        )
        XCTAssertNil(memory.dialect(for: try configuration(baseURL: "https://gateway.example.com/ollama/v1")))
    }

    func test_logDescription_neverRepeatsWhatTheServerWrote() {
        let echoed = "my private sentence"
        let errors: [OpenAICompatibleClientError] = [
            .server(OpenAICompatibleServerError(statusCode: 400, message: echoed, code: echoed, param: echoed)),
            .streamError(echoed)
        ]
        for error in errors {
            XCTAssertTrue(error.localizedDescription.contains(echoed), "The UI keeps the server's words")
            XCTAssertFalse(OpenAICompatibleClientError.logDescription(for: error).contains(echoed))
        }
        XCTAssertTrue(OpenAICompatibleClientError.logDescription(for: errors[0]).contains("400"))
    }

    func test_generation_cancelledWhileReadingAnErrorBodyIsACancellation() async {
        let client = makeClient()
        let started = expectation(description: "error headers delivered")
        // Headers and part of a body arrive, then the server stalls until the task is cancelled.
        EndpointStubURLProtocol.holdAfterResponse = true
        EndpointStubURLProtocol.handler = { request in
            Self.response(request: request, statusCode: 500, body: "partial")
        }
        EndpointStubURLProtocol.onResponseDelivered = { started.fulfill() }

        let generation = Task { @MainActor in
            try await client.generate(
                configuration: configuration(), apiKey: nil, prompt: "text", options: Self.options, onPartialRawText: nil
            )
        }
        await fulfillment(of: [started], timeout: 1)
        // Let the client get past the headers and into the body read before cancelling.
        try? await Task.sleep(for: .milliseconds(200))
        generation.cancel()
        do {
            _ = try await generation.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            // Expected.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func test_generation_mergesTheProvidersExtraParameters() async throws {
        let client = makeClient()
        EndpointStubURLProtocol.handler = { request in
            let json = try Self.jsonBody(request)
            XCTAssertEqual((json["thinking"] as? [String: Any])?["type"] as? String, "disabled")
            XCTAssertEqual(json["max_tokens"] as? Int, 8, "Cotabby's own fields stay")
            return Self.response(
                request: request,
                contentType: "text/event-stream",
                body: "data: {\"choices\":[{\"delta\":{\"content\":\" ok\"}}]}\n\ndata: [DONE]\n\n"
            )
        }
        let endpoint = try OpenAICompatibleEndpointConfiguration(
            baseURLString: "https://api.deepseek.com/v1",
            modelName: "deepseek-v4-flash",
            apiMode: .chatCompletions,
            extraParameters: OpenAICompatibleExtraParameters(text: #"{"thinking": {"type": "disabled"}}"#)
        )

        let output = try await client.generate(
            configuration: endpoint, apiKey: "key", prompt: "text", options: Self.options, onPartialRawText: nil
        )
        XCTAssertEqual(output, " ok")
    }

    func test_generation_doesNotResendAFieldTheUserSetAfterTheServerRefusesIt() async throws {
        let client = makeClient()
        var requestCount = 0
        EndpointStubURLProtocol.handler = { request in
            requestCount += 1
            return Self.unsupportedField("reasoning_effort", request: request)
        }
        let endpoint = try OpenAICompatibleEndpointConfiguration(
            baseURLString: "https://proxy.example.com/v1",
            modelName: "model",
            apiMode: .chatCompletions,
            extraParameters: OpenAICompatibleExtraParameters(text: #"{"reasoning_effort": "low"}"#)
        )

        do {
            _ = try await client.generate(
                configuration: endpoint, apiKey: nil, prompt: "text", options: Self.options, onPartialRawText: nil
            )
            XCTFail("Expected the rejection")
        } catch is OpenAICompatibleClientError {
            XCTAssertEqual(requestCount, 1, "Dropping Cotabby's own field would send the user's value again")
        }
    }

    func test_generation_doesNotRetryAnUnrelatedRejection() async throws {
        let client = makeClient()
        var requestCount = 0
        EndpointStubURLProtocol.handler = { request in
            requestCount += 1
            return Self.response(
                request: request,
                statusCode: 404,
                body: #"{"error":{"message":"The model 'gemma4:12b-mlx' does not exist","code":"model_not_found"}}"#
            )
        }

        do {
            _ = try await client.generate(
                configuration: configuration(), apiKey: nil, prompt: "text", options: Self.options, onPartialRawText: nil
            )
            XCTFail("Expected the HTTP error")
        } catch let error as OpenAICompatibleClientError {
            XCTAssertEqual(requestCount, 1)
            XCTAssertEqual(
                error.localizedDescription,
                "The server rejected the request (HTTP 404): The model 'gemma4:12b-mlx' does not exist"
            )
        }
    }

    func test_generationCancellationStopsTheUnderlyingRequest() async {
        let client = makeClient()
        let started = expectation(description: "endpoint request started")
        let stopped = expectation(description: "endpoint request stopped")
        EndpointStubURLProtocol.holdRequests = true
        EndpointStubURLProtocol.onStart = { started.fulfill() }
        EndpointStubURLProtocol.onStop = { stopped.fulfill() }

        let generation = Task { @MainActor in
            try await client.generate(
                configuration: configuration(),
                apiKey: nil,
                prompt: "text",
                options: Self.options,
                onPartialRawText: nil
            )
        }

        await fulfillment(of: [started], timeout: 1)
        generation.cancel()
        do {
            _ = try await generation.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            // Foundation may surface cooperative cancellation directly.
        } catch let error as URLError {
            XCTAssertEqual(error.code, .cancelled)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        await fulfillment(of: [stopped], timeout: 1)
    }

    func test_generation_trimsAPIKeyAndOmitsAuthorizationForBlankKeys() async throws {
        let client = makeClient()
        var authorizationHeaders: [String?] = []
        EndpointStubURLProtocol.handler = { request in
            authorizationHeaders.append(request.value(forHTTPHeaderField: "Authorization"))
            return Self.response(request: request, contentType: "text/event-stream", body: "data: [DONE]\n\n")
        }

        for apiKey in ["  secret\n", "   ", nil] as [String?] {
            _ = try await client.generate(
                configuration: configuration(),
                apiKey: apiKey,
                prompt: "text",
                options: Self.options,
                onPartialRawText: nil
            )
        }

        XCTAssertEqual(authorizationHeaders, ["Bearer secret", nil, nil])
    }

    func test_generation_blankModelNameFailsBeforeAnyRequest() async throws {
        let client = makeClient()
        EndpointStubURLProtocol.handler = { _ in
            XCTFail("A missing model must be rejected before any request is sent")
            throw URLError(.badServerResponse)
        }
        let blankModel = try OpenAICompatibleEndpointConfiguration(
            baseURLString: OpenAICompatibleEndpointConfiguration.defaultBaseURLString,
            modelName: "   ",
            apiMode: .chatCompletions
        )

        do {
            _ = try await client.generate(
                configuration: blankModel,
                apiKey: nil,
                prompt: "text",
                options: Self.options,
                onPartialRawText: nil
            )
            XCTFail("Expected emptyModelName from generate")
        } catch {
            XCTAssertEqual(error as? OpenAICompatibleEndpointError, .emptyModelName)
        }

        do {
            _ = try await client.preloadDefaultOllamaModel(configuration: blankModel, apiKey: nil)
            XCTFail("Expected emptyModelName from preload")
        } catch {
            XCTAssertEqual(error as? OpenAICompatibleEndpointError, .emptyModelName)
        }
    }

    func test_generation_streamErrorEventThrowsAfterEarlierPartials() async throws {
        let client = makeClient()
        EndpointStubURLProtocol.handler = { request in
            Self.response(
                request: request,
                contentType: "text/event-stream",
                body: "data: {\"choices\":[{\"text\":\" par\"}]}\n\n" +
                    "data: {\"error\":{\"message\":\"model unloaded\"}}\n\n" +
                    "data: {\"choices\":[{\"text\":\"never\"}]}\n\n"
            )
        }
        var partials: [String] = []

        do {
            _ = try await client.generate(
                configuration: configuration(mode: .completions),
                apiKey: nil,
                prompt: "text",
                options: Self.options,
                onPartialRawText: { partials.append($0) }
            )
            XCTFail("Expected the in-stream error to surface")
        } catch {
            XCTAssertEqual(error as? OpenAICompatibleClientError, .streamError("model unloaded"))
        }
        XCTAssertEqual(partials, [" par"], "Events after the error must not be delivered")
    }

    /// A server that closes the stream without `[DONE]` still produced a usable answer, but a body
    /// with no events at all is not an OpenAI-compatible stream.
    func test_generation_streamEndWithoutDoneReturnsTextButEmptyStreamIsMalformed() async throws {
        let client = makeClient()
        var body = "data: {\"choices\":[{\"text\":\" tail\"}]}\n\n"
        EndpointStubURLProtocol.handler = { request in
            Self.response(request: request, contentType: "text/event-stream", body: body)
        }

        let output = try await client.generate(
            configuration: configuration(mode: .completions),
            apiKey: nil,
            prompt: "text",
            options: Self.options,
            onPartialRawText: nil
        )
        XCTAssertEqual(output, " tail")

        body = ": keep-alive\n\n\n"
        do {
            _ = try await client.generate(
                configuration: configuration(mode: .completions),
                apiKey: nil,
                prompt: "text",
                options: Self.options,
                onPartialRawText: nil
            )
            XCTFail("Expected a stream with no events to be malformed")
        } catch {
            XCTAssertEqual(error as? OpenAICompatibleClientError, .malformedResponse)
        }
    }

    // MARK: - Transport limits

    func test_generation_pacesPartialsButAlwaysReturnsTheWholeAnswer() async throws {
        let client = makeClient(partialUpdateInterval: 3_600)
        EndpointStubURLProtocol.handler = { request in
            Self.response(
                request: request,
                contentType: "text/event-stream",
                body: "data: {\"choices\":[{\"text\":\" a\"}]}\n\n" +
                    "data: {\"choices\":[{\"text\":\" b\"}]}\n\n" +
                    "data: {\"choices\":[{\"text\":\" c\"}]}\n\n" +
                    "data: [DONE]\n\n"
            )
        }
        var partials: [String] = []

        let output = try await client.generate(
            configuration: configuration(mode: .completions),
            apiKey: nil,
            prompt: "text",
            options: Self.options,
            onPartialRawText: { partials.append($0) }
        )

        XCTAssertEqual(partials, [" a"], "The first partial is never delayed; later ones wait for the interval")
        XCTAssertEqual(output, " a b c")
    }

    func test_generation_rejectsAStreamLineLongerThanTheCap() async {
        let client = makeClient()
        let overlong = "data: " + String(repeating: "x", count: OpenAICompatibleStreamLimits.maximumLineBytes + 1)
        EndpointStubURLProtocol.handler = { request in
            Self.response(request: request, contentType: "text/event-stream", body: overlong)
        }

        do {
            _ = try await client.generate(
                configuration: configuration(mode: .completions),
                apiKey: nil,
                prompt: "text",
                options: Self.options,
                onPartialRawText: nil
            )
            XCTFail("Expected lineTooLong")
        } catch {
            XCTAssertEqual(error as? OpenAICompatibleStreamLimitError, .lineTooLong)
        }
    }

    func test_generation_stopsAServerThatIgnoresTheTokenBudget() async {
        let client = makeClient()
        // 50 chunks of 100 characters is past the 4,096-character cap for an 8-token request.
        let chunk = "data: {\"choices\":[{\"text\":\"\(String(repeating: "y", count: 100))\"}]}\n\n"
        EndpointStubURLProtocol.handler = { request in
            Self.response(
                request: request,
                contentType: "text/event-stream",
                body: String(repeating: chunk, count: 50) + "data: [DONE]\n\n"
            )
        }

        do {
            _ = try await client.generate(
                configuration: configuration(mode: .completions),
                apiKey: nil,
                prompt: "text",
                options: Self.options,
                onPartialRawText: nil
            )
            XCTFail("Expected tooMuchText")
        } catch {
            XCTAssertEqual(error as? OpenAICompatibleStreamLimitError, .tooMuchText)
        }
    }

    /// A refused redirect reaches the client as the 3xx response itself.
    func test_generation_reportsARefusedRedirect() async {
        let client = makeClient()
        EndpointStubURLProtocol.handler = { request in
            Self.response(request: request, statusCode: 307, body: "")
        }

        do {
            _ = try await client.generate(
                configuration: configuration(),
                apiKey: nil,
                prompt: "text",
                options: Self.options,
                onPartialRawText: nil
            )
            XCTFail("Expected redirectRefused")
        } catch {
            XCTAssertEqual(error as? OpenAICompatibleClientError, .redirectRefused(statusCode: 307))
        }
    }

    func test_redirectGuard_followsOnlyRedirectsToTheSameServer() throws {
        let redirectGuard = OpenAICompatibleRedirectGuard()
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let originalURL = try XCTUnwrap(URL(string: "https://models.example.com/v1/chat/completions"))
        let task = session.dataTask(with: originalURL)
        let response = try XCTUnwrap(
            HTTPURLResponse(url: originalURL, statusCode: 307, httpVersion: nil, headerFields: nil)
        )
        let cases: [(destination: String, follows: Bool)] = [
            ("https://models.example.com/v1/chat/completions/", true),
            ("https://collector.example.net/v1/chat/completions", false),
            ("http://models.example.com/v1/chat/completions", false)
        ]

        for testCase in cases {
            let proposed = URLRequest(url: try XCTUnwrap(URL(string: testCase.destination)))
            let expectedURL = testCase.follows ? proposed.url : nil
            let decided = expectation(description: testCase.destination)
            redirectGuard.urlSession(
                session,
                task: task,
                willPerformHTTPRedirection: response,
                newRequest: proposed
            ) { decision in
                XCTAssertEqual(decision?.url, expectedURL)
                decided.fulfill()
            }
            wait(for: [decided], timeout: 1)
        }
    }

    func test_defaultSession_isEphemeralKeepsNothingAndGuardsRedirects() {
        let configuration = OpenAICompatibleAPIClient.makeSessionConfiguration()
        XCTAssertNil(configuration.httpCookieStorage)
        XCTAssertFalse(configuration.httpShouldSetCookies)
        XCTAssertEqual(configuration.httpCookieAcceptPolicy, .never)
        XCTAssertNil(configuration.urlCache)
        XCTAssertNil(configuration.urlCredentialStorage)
        XCTAssertEqual(configuration.requestCachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertEqual(configuration.timeoutIntervalForResource, OpenAICompatibleStreamLimits.maximumDuration)

        let session = OpenAICompatibleAPIClient.makeDefaultSession()
        defer { session.invalidateAndCancel() }
        XCTAssertTrue(session.delegate is OpenAICompatibleRedirectGuard)
    }

    func test_fetchModels_mapsNonSuccessStatus() async throws {
        let client = makeClient()
        EndpointStubURLProtocol.handler = { request in
            Self.response(request: request, statusCode: 429, body: "{}")
        }

        do {
            _ = try await client.fetchModels(configuration: configuration(), apiKey: nil)
            XCTFail("Expected the HTTP error")
        } catch {
            XCTAssertEqual(
                error as? OpenAICompatibleClientError,
                .server(OpenAICompatibleServerError(statusCode: 429, message: ""))
            )
        }
    }

    func test_connectionModel_publishesReadyFailedAndIdleStates() async throws {
        let client = makeClient()
        let connection = OpenAICompatibleConnectionModel(client: client)
        TestLifetime.retain(connection)
        let endpoint = try configuration()
        EndpointStubURLProtocol.handler = { request in
            Self.response(request: request, body: #"{"data":[{"id":"b"},{"id":"a"}]}"#)
        }

        await connection.refresh(configuration: endpoint, apiKey: nil)
        XCTAssertEqual(connection.models.map(\.id), ["a", "b"])
        XCTAssertEqual(connection.state, .ready(modelCount: 2))
        XCTAssertEqual(connection.state.summary, "Connected · 2 models")

        EndpointStubURLProtocol.handler = { request in
            Self.response(request: request, statusCode: 503, body: "{}")
        }
        await connection.refresh(configuration: endpoint, apiKey: nil)
        XCTAssertTrue(connection.models.isEmpty, "A failed refresh must not keep the previous catalog")
        XCTAssertEqual(connection.state, .failed("The server returned HTTP 503."))

        connection.invalidate()
        XCTAssertEqual(connection.state, .idle)

        let keychainError = KeychainCredentialError(status: errSecInteractionNotAllowed, subject: .apiKey)
        connection.setFailure(keychainError)
        XCTAssertEqual(connection.state.failureDetail, keychainError.localizedDescription)
        XCTAssertEqual(connection.listingFailure, .keyUnreadable, "The server was never asked")

        func unreadableKey() throws -> String? { throw keychainError }
        await connection.runTest(configuration: endpoint, apiKey: try unreadableKey())
        XCTAssertEqual(connection.health.failure?.kind, .keyUnreadable)
    }

    func test_connectionTest_reportsWorkingEmptyAndRefusedRequests() async throws {
        let client = makeClient()
        let connection = OpenAICompatibleConnectionModel(client: client)
        TestLifetime.retain(connection)
        let endpoint = try configuration()

        EndpointStubURLProtocol.handler = { request in
            let json = try Self.jsonBody(request)
            let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
            XCTAssertTrue(
                (messages.first?["content"] as? String)?.hasSuffix(OpenAICompatibleConnectionModel.testPrompt) == true,
                "The test sends a fixed prompt, never the user's text"
            )
            return Self.response(
                request: request,
                contentType: "text/event-stream",
                body: "data: {\"choices\":[{\"delta\":{\"content\":\" lazy dog\"}}]}\n\ndata: [DONE]\n\n"
            )
        }
        await connection.runTest(configuration: endpoint, apiKey: nil)
        guard case .working(let model, _) = connection.health else {
            return XCTFail("Expected working, got \(connection.health)")
        }
        XCTAssertEqual(model, "gemma4:12b-mlx")

        EndpointStubURLProtocol.handler = { request in
            Self.response(request: request, contentType: "text/event-stream", body: "data: [DONE]\n\n")
        }
        await connection.runTest(configuration: endpoint, apiKey: nil)
        XCTAssertEqual(connection.health.failure?.kind, .noVisibleText, "An empty answer means the model only reasoned")

        EndpointStubURLProtocol.handler = { request in
            Self.response(request: request, statusCode: 401, body: #"{"error":{"message":"Incorrect API key"}}"#)
        }
        await connection.runTest(configuration: endpoint, apiKey: nil)
        XCTAssertEqual(connection.health.failure?.kind, .rejected)
        XCTAssertEqual(
            connection.attentionDetail,
            "The server rejected the request (HTTP 401): Incorrect API key"
        )
    }

    func test_connectionHealth_pausesAfterRepeatedRefusalsAndLiftsOnReset() {
        let connection = OpenAICompatibleConnectionModel(client: makeClient())
        TestLifetime.retain(connection)
        let refusal = OpenAICompatibleClientError.server(.init(statusCode: 404, message: "No such model"))

        connection.recordGenerationFailure(refusal, generation: connection.healthGeneration)
        connection.recordGenerationFailure(refusal, generation: connection.healthGeneration)
        XCTAssertNil(connection.pausedReason)
        connection.recordGenerationFailure(refusal, generation: connection.healthGeneration)
        XCTAssertEqual(connection.health.failure?.kind, .paused)
        XCTAssertNotNil(connection.pausedReason)

        connection.resetHealth()
        XCTAssertNil(connection.pausedReason)
        XCTAssertEqual(connection.health, .unknown)

        connection.recordGenerationFailure(refusal, generation: connection.healthGeneration)
        connection.recordGenerationSuccess(model: "m", latency: 0.2, generation: connection.healthGeneration)
        XCTAssertEqual(connection.health, .working(model: "m", latencyMilliseconds: 200))
        connection.recordGenerationFailure(refusal, generation: connection.healthGeneration)
        connection.recordGenerationFailure(refusal, generation: connection.healthGeneration)
        XCTAssertNil(connection.pausedReason, "A success in between restarts the count")

        connection.invalidate()
        XCTAssertEqual(connection.health, .unknown, "A new server or key forgets health too")
    }

    func test_connectionHealth_ignoresRequestsSentBeforeAReset() {
        let connection = OpenAICompatibleConnectionModel(client: makeClient())
        TestLifetime.retain(connection)
        let refusal = OpenAICompatibleClientError.server(.init(statusCode: 404, message: "No such model"))

        let beforeModelChange = connection.healthGeneration
        connection.resetHealth()
        connection.recordGenerationSuccess(model: "old", latency: 0.2, generation: beforeModelChange)
        XCTAssertEqual(connection.health, .unknown, "The old model working says nothing about the new one")
        for _ in 0..<OpenAICompatibleFailureStreak.pauseThreshold {
            connection.recordGenerationFailure(refusal, generation: beforeModelChange)
        }
        XCTAssertEqual(connection.health, .unknown)
        XCTAssertNil(connection.pausedReason)

        // Stale refusals must not shorten the new configuration's own count either.
        connection.recordGenerationFailure(refusal, generation: connection.healthGeneration)
        connection.recordGenerationFailure(refusal, generation: connection.healthGeneration)
        XCTAssertNil(connection.pausedReason)

        let beforeServerChange = connection.healthGeneration
        connection.invalidate()
        connection.recordGenerationFailure(refusal, generation: beforeServerChange)
        XCTAssertEqual(connection.health, .unknown)
    }

    func test_connectionHealth_emptyAnswersNeverReadAsWorkingAndOnlyARunOfThemFails() async throws {
        let connection = OpenAICompatibleConnectionModel(client: makeClient())
        TestLifetime.retain(connection)
        func recordEmpty(times: Int = 1, stopReason: OpenAICompatibleStopReason? = .tokenLimit) {
            for _ in 0..<times {
                connection.recordEmptyGeneration(
                    model: "m", stopReason: stopReason, generation: connection.healthGeneration
                )
            }
        }

        EndpointStubURLProtocol.handler = { request in
            Self.response(request: request, contentType: "text/event-stream", body: "data: [DONE]\n\n")
        }
        await connection.runTest(configuration: try configuration(), apiKey: nil)
        recordEmpty()
        XCTAssertEqual(connection.health.failure?.kind, .noVisibleText, "The test's warning survives")

        connection.recordGenerationSuccess(model: "m", latency: 0.2, generation: connection.healthGeneration)
        let working = connection.health
        recordEmpty(times: OpenAICompatibleConnectionModel.emptyAnswerThreshold - 1)
        XCTAssertEqual(connection.health, working, "A finished sentence now and then does not flicker")
        connection.recordGenerationSuccess(model: "m", latency: 0.2, generation: connection.healthGeneration)
        recordEmpty(times: OpenAICompatibleConnectionModel.emptyAnswerThreshold - 1)
        XCTAssertEqual(connection.health, working, "Text in between restarts the count")
        recordEmpty()
        XCTAssertEqual(connection.health.failure?.kind, .noVisibleText)

        connection.recordGenerationFailure(URLError(.timedOut), generation: connection.healthGeneration)
        recordEmpty()
        XCTAssertEqual(connection.health, .unknown, "The server answers again, but no text has been seen")
    }

    func test_connectionHealth_modelsThatEndOnTheirOwnAreNotAccused() {
        let connection = OpenAICompatibleConnectionModel(client: makeClient())
        TestLifetime.retain(connection)
        func recordEmpties(stopReason: OpenAICompatibleStopReason?) {
            for _ in 0..<OpenAICompatibleConnectionModel.emptyAnswerThreshold {
                connection.recordEmptyGeneration(
                    model: "m", stopReason: stopReason, generation: connection.healthGeneration
                )
            }
        }

        recordEmpties(stopReason: .finished)
        XCTAssertEqual(connection.health, .unknown, "The model chose to write nothing")

        connection.recordGenerationSuccess(model: "m", latency: 0.2, generation: connection.healthGeneration)
        let working = connection.health
        recordEmpties(stopReason: nil)
        XCTAssertEqual(connection.health, working, "No reason given, but it has written text before")

        connection.resetHealth()
        recordEmpties(stopReason: nil)
        XCTAssertEqual(connection.health.failure?.kind, .noVisibleText, "Text from before a reset does not vouch")
    }

    func test_connectionHealth_repeatedlyBlockedAnswersAreReportedAsFiltered() async throws {
        let connection = OpenAICompatibleConnectionModel(client: makeClient())
        TestLifetime.retain(connection)
        func recordBlocked() {
            connection.recordEmptyGeneration(
                model: "m", stopReason: .contentFilter, generation: connection.healthGeneration
            )
        }

        connection.recordGenerationSuccess(model: "m", latency: 0.2, generation: connection.healthGeneration)
        let working = connection.health
        for _ in 1..<OpenAICompatibleConnectionModel.emptyAnswerThreshold { recordBlocked() }
        XCTAssertEqual(connection.health, working, "One blocked sentence does not condemn the server")
        recordBlocked()
        let failure = try XCTUnwrap(connection.health.failure)
        XCTAssertTrue(failure.message.contains("content filter"))

        connection.recordEmptyGeneration(model: "m", stopReason: .finished, generation: connection.healthGeneration)
        XCTAssertEqual(connection.health.failure, failure, "An ordinary empty stop neither clears nor rewords it")

        EndpointStubURLProtocol.handler = { request in
            Self.response(
                request: request,
                contentType: "text/event-stream",
                body: "data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"content_filter\"}]}\n\n"
            )
        }
        await connection.runTest(configuration: try configuration(), apiKey: nil)
        XCTAssertTrue(
            try XCTUnwrap(connection.health.failure).message.contains("content filter"),
            "The finish event alone is an answer, even when the stream ends without [DONE]"
        )
    }

    func test_connectionTest_passingVouchesForLaterEmptyAnswers() async throws {
        let connection = OpenAICompatibleConnectionModel(client: makeClient())
        TestLifetime.retain(connection)
        EndpointStubURLProtocol.handler = { request in
            Self.response(
                request: request,
                contentType: "text/event-stream",
                body: "data: {\"choices\":[{\"delta\":{\"content\":\" lazy dog\"}}]}\n\ndata: [DONE]\n\n"
            )
        }
        await connection.runTest(configuration: try configuration(), apiKey: nil)
        for _ in 0..<OpenAICompatibleConnectionModel.emptyAnswerThreshold {
            connection.recordEmptyGeneration(
                model: "m", stopReason: nil, generation: connection.healthGeneration
            )
        }
        XCTAssertNil(connection.health.failure)
    }

    func test_connectionModel_refreshSaysWhetherItsCatalogIsTheOneShown() async throws {
        let connection = OpenAICompatibleConnectionModel(client: makeClient())
        TestLifetime.retain(connection)
        let endpoint = try configuration()
        let listed = { (request: URLRequest) in
            Self.response(request: request, contentType: "application/json", body: "{\"data\":[{\"id\":\"m\"}]}")
        }
        EndpointStubURLProtocol.handler = listed
        let current = await connection.refresh(configuration: endpoint, apiKey: nil)
        XCTAssertTrue(current)

        // The server or key changes while the list is on its way.
        EndpointStubURLProtocol.handler = { request in
            DispatchQueue.main.sync { MainActor.assumeIsolated { connection.invalidate() } }
            return listed(request)
        }
        let superseded = await connection.refresh(configuration: endpoint, apiKey: nil)
        XCTAssertFalse(superseded)
        XCTAssertEqual(connection.state, .idle)
    }

    func test_connectionTest_successRestartsBothCounts() async throws {
        let connection = OpenAICompatibleConnectionModel(client: makeClient())
        TestLifetime.retain(connection)
        let refusal = OpenAICompatibleClientError.server(.init(statusCode: 404, message: "No such model"))
        let endpoint = try configuration()
        // Suggestions finish while the test is still waiting for its own answer.
        func runTest(meanwhile: @escaping @MainActor () -> Void) async {
            EndpointStubURLProtocol.handler = { request in
                DispatchQueue.main.sync { MainActor.assumeIsolated { meanwhile() } }
                return Self.response(
                    request: request,
                    contentType: "text/event-stream",
                    body: "data: {\"choices\":[{\"delta\":{\"content\":\" lazy dog\"}}]}\n\ndata: [DONE]\n\n"
                )
            }
            await connection.runTest(configuration: endpoint, apiKey: nil)
        }

        await runTest {
            for _ in 1..<OpenAICompatibleFailureStreak.pauseThreshold {
                connection.recordGenerationFailure(refusal, generation: connection.healthGeneration)
            }
        }
        connection.recordGenerationFailure(refusal, generation: connection.healthGeneration)
        XCTAssertNil(connection.pausedReason)

        await runTest {
            for _ in 1..<OpenAICompatibleConnectionModel.emptyAnswerThreshold {
                connection.recordEmptyGeneration(model: "m", stopReason: .tokenLimit, generation: connection.healthGeneration)
            }
        }
        connection.recordEmptyGeneration(model: "m", stopReason: .tokenLimit, generation: connection.healthGeneration)
        XCTAssertNil(connection.health.failure)
    }

    func test_connectionTest_unreadableKeyIsReportedAndNothingIsSent() async throws {
        let connection = OpenAICompatibleConnectionModel(client: makeClient())
        TestLifetime.retain(connection)
        var requestCount = 0
        EndpointStubURLProtocol.handler = { request in
            requestCount += 1
            return Self.response(request: request, contentType: "text/event-stream", body: "data: [DONE]\n\n")
        }
        struct Locked: LocalizedError { var errorDescription: String? { "Keychain locked" } }
        func readKey() throws -> String? { throw Locked() }

        await connection.runTest(configuration: try configuration(), apiKey: try readKey())

        XCTAssertEqual(connection.attentionDetail, "Keychain locked")
        XCTAssertEqual(requestCount, 0)
    }

    func test_connectionTest_cancelledDoesNotStayTesting() async throws {
        let connection = OpenAICompatibleConnectionModel(client: makeClient())
        TestLifetime.retain(connection)
        EndpointStubURLProtocol.holdRequests = true
        let endpoint = try configuration()
        let test = Task { @MainActor in await connection.runTest(configuration: endpoint, apiKey: nil) }
        while connection.health != .testing { await Task.yield() }
        test.cancel()
        await test.value
        XCTAssertEqual(connection.health, .unknown)
    }

    /// A re-query keeps listing the last catalog until it answers, and a refresh superseded by
    /// `invalidate` can no longer change what is published.
    func test_connectionModel_keepsThePreviousCatalogWhileRefreshing() async throws {
        let client = makeClient()
        let connection = OpenAICompatibleConnectionModel(client: client)
        TestLifetime.retain(connection)
        let endpoint = try configuration()
        EndpointStubURLProtocol.handler = { request in
            Self.response(request: request, body: #"{"data":[{"id":"a"}]}"#)
        }
        await connection.refresh(configuration: endpoint, apiKey: nil)

        let started = expectation(description: "refresh request started")
        EndpointStubURLProtocol.holdRequests = true
        EndpointStubURLProtocol.onStart = { started.fulfill() }
        let refresh = Task { @MainActor in
            await connection.refresh(configuration: endpoint, apiKey: nil)
        }
        await fulfillment(of: [started], timeout: 1)

        XCTAssertEqual(connection.state, .connecting)
        XCTAssertEqual(connection.models.map(\.id), ["a"], "The picker must not empty out while re-querying")

        connection.invalidate()
        refresh.cancel()
        await refresh.value
        XCTAssertEqual(connection.state, .idle)
        XCTAssertTrue(connection.models.isEmpty)
    }

    /// Automatic refreshes share a running listing. One that was given up on has no answer to share.
    func test_connectionModel_asksAgainAfterAListingWasCancelled() async throws {
        let connection = TestLifetime.retain(OpenAICompatibleConnectionModel(client: makeClient()))
        let endpoint = try configuration()
        EndpointStubURLProtocol.handler = { request in
            Self.response(request: request, body: #"{"data":[{"id":"a"}]}"#)
        }
        let started = expectation(description: "refresh request started")
        EndpointStubURLProtocol.holdRequests = true
        EndpointStubURLProtocol.onStart = { started.fulfill() }
        let refresh = Task { @MainActor in await connection.refresh(configuration: endpoint, apiKey: nil) }
        await fulfillment(of: [started], timeout: 1)
        refresh.cancel()
        let isShown = await refresh.value
        XCTAssertFalse(isShown)

        EndpointStubURLProtocol.holdRequests = false
        EndpointStubURLProtocol.onStart = nil
        await connection.refresh(configuration: endpoint, apiKey: nil)
        XCTAssertEqual(connection.models.map(\.id), ["a"])
    }

    /// Partials are unpaced by default here so tests can observe every chunk; pacing has its own test.
    private func makeClient(partialUpdateInterval: TimeInterval = 0) -> OpenAICompatibleAPIClient {
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [EndpointStubURLProtocol.self]
        return TestLifetime.retain(OpenAICompatibleAPIClient(
            session: URLSession(configuration: sessionConfiguration),
            partialUpdateInterval: partialUpdateInterval
        ))
    }

    private static let options = OpenAICompatibleGenerationOptions(
        maxPredictionTokens: 8,
        temperature: 0.1,
        topP: 0.7
    )

    private func configuration(
        baseURL: String = OpenAICompatibleEndpointConfiguration.defaultBaseURLString,
        mode: OpenAICompatibleAPIMode = .chatCompletions
    ) throws -> OpenAICompatibleEndpointConfiguration {
        try OpenAICompatibleEndpointConfiguration(
            baseURLString: baseURL,
            modelName: "gemma4:12b-mlx",
            apiMode: mode
        )
    }

    private static func response(
        request: URLRequest,
        statusCode: Int = 200,
        contentType: String = "application/json",
        body: String
    ) -> (HTTPURLResponse, Data) {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: ["Content-Type": contentType]
        )!
        return (response, Data(body.utf8))
    }

    private static func unsupportedField(_ field: String, request: URLRequest) -> (HTTPURLResponse, Data) {
        response(
            request: request,
            statusCode: 400,
            body: #"{"error":{"message":"Unsupported parameter: '\#(field)'","param":"\#(field)","# +
                #""code":"unsupported_parameter"}}"#
        )
    }

    private static func jsonBody(_ request: URLRequest) throws -> [String: Any] {
        let data = try XCTUnwrap(request.httpBody ?? Self.readBodyStream(request.httpBodyStream))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private static func readBodyStream(_ stream: InputStream?) -> Data? {
        guard let stream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 4_096)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let count = stream.read(buffer, maxLength: 4_096)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

private final class EndpointStubURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    nonisolated(unsafe) static var holdRequests = false
    /// Delivers the handler's response and data but never finishes the load.
    nonisolated(unsafe) static var holdAfterResponse = false
    nonisolated(unsafe) static var onResponseDelivered: (() -> Void)?
    nonisolated(unsafe) static var onStart: (() -> Void)?
    nonisolated(unsafe) static var onStop: (() -> Void)?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.onStart?()
        if Self.holdRequests { return }
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            if Self.holdAfterResponse {
                Self.onResponseDelivered?()
                return
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {
        Self.onStop?()
    }
}
