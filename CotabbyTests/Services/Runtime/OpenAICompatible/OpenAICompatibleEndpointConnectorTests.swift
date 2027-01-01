import Foundation
import Security
import XCTest
@testable import Cotabby

/// Locks the Connect sequence Settings and onboarding share: nothing is sent before Connect, then
/// the server is approved, the key is saved under its provider, a model is chosen with the
/// provider's guidance, and a test generation reports whether suggestions work. A URLProtocol stub
/// stands in for the server so the real client and request paths run.
@MainActor
final class OpenAICompatibleEndpointConnectorTests: XCTestCase {
    override func tearDown() {
        ConnectorStubURLProtocol.reset()
        super.tearDown()
    }

    private func makeRig(
        credentials customCredentials: OpenAICompatibleCredentialStoring? = nil
    ) -> (SuggestionSettingsModel, OpenAICompatibleConnectionModel, OpenAICompatibleCredentialStoring) {
        let credentials = customCredentials ?? InMemoryOpenAICompatibleCredentialStore()
        let settings = SuggestionSettingsModel(
            configuration: .standard,
            userDefaults: IsolatedUserDefaults.make(),
            endpointCredentialStore: credentials
        )
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [ConnectorStubURLProtocol.self]
        let client = OpenAICompatibleAPIClient(session: URLSession(configuration: sessionConfiguration))
        let connection = OpenAICompatibleConnectionModel(client: client)
        TestLifetime.retain((settings, connection, client, credentials))
        return (settings, connection, credentials)
    }

    /// A stand-in OpenAI: lists a catalog that sorts an embedding model first, and answers the test
    /// generation with a short continuation.
    private func stubOpenAI() {
        ConnectorStubURLProtocol.handler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/models") {
                return Self.response(
                    request,
                    body: #"{"data":[{"id":"text-embedding-3-small"},{"id":"gpt-6.3-astra"},{"id":"gpt-6-luna"}]}"#
                )
            }
            return Self.response(
                request,
                contentType: "text/event-stream",
                body: "data: {\"choices\":[{\"delta\":{\"content\":\" lazy dog\"}}]}\n\ndata: [DONE]\n\n"
            )
        }
    }

    func test_connect_approvesSavesTheKeyPicksTheRecommendedModelAndTests() async throws {
        let (settings, connection, credentials) = makeRig()
        stubOpenAI()
        XCTAssertTrue(ConnectorStubURLProtocol.requests.isEmpty, "Building the rig sends nothing")

        var committedBeforeAnyRequest = false
        try await OpenAICompatibleEndpointConnector(settings: settings, connection: connection).connect(
            baseURLString: "https://api.openai.com/v1",
            provider: .openAI,
            typedAPIKey: "sk-test"
        ) {
            committedBeforeAnyRequest = ConnectorStubURLProtocol.requests.isEmpty
                && settings.openAICompatibleProvider == .openAI
        }

        XCTAssertTrue(committedBeforeAnyRequest, "The provider is committed before the first request")
        XCTAssertNil(settings.openAICompatibleConfigurationError, "The server is approved with a model chosen")
        XCTAssertEqual(try credentials.readAPIKey(for: .openAI)?.key, "sk-test", "Saved under its provider")
        XCTAssertEqual(try settings.openAICompatibleAPIKey(), "sk-test", "And for the server that was approved")
        XCTAssertEqual(
            settings.openAICompatibleModelName,
            "gpt-6-luna",
            "The profile's recommendation wins over the embedding and reasoning-only models"
        )
        guard case .working(let model, _) = connection.health else {
            return XCTFail("Expected the test generation to report working, got \(connection.health)")
        }
        XCTAssertEqual(model, "gpt-6-luna")

        let paths = ConnectorStubURLProtocol.requests.compactMap { $0.url?.path }
        XCTAssertEqual(paths, ["/v1/models", "/v1/chat/completions"])
        XCTAssertTrue(
            ConnectorStubURLProtocol.requests.allSatisfy {
                $0.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test"
            },
            "Every request carries the key saved for this provider"
        )
    }

    func test_connect_withAnInvalidAddressChangesNothingAndSendsNothing() async {
        let (settings, connection, _) = makeRig()
        stubOpenAI()
        let savedURL = settings.openAICompatibleBaseURL
        let savedProvider = settings.openAICompatibleProvider

        do {
            try await OpenAICompatibleEndpointConnector(settings: settings, connection: connection).connect(
                baseURLString: "http://api.openai.com/v1",
                provider: .openAI,
                typedAPIKey: "sk-test"
            )
            XCTFail("A public HTTP address must be refused")
        } catch {
            XCTAssertEqual(error as? OpenAICompatibleEndpointError, .insecurePublicHTTP)
        }

        XCTAssertTrue(ConnectorStubURLProtocol.requests.isEmpty)
        XCTAssertEqual(settings.openAICompatibleBaseURL, savedURL)
        XCTAssertEqual(settings.openAICompatibleProvider, savedProvider)
        XCTAssertEqual(connection.state, .idle, "The previous endpoint is still in use, so its status stands")
    }

    func test_connect_neverSendsAKeySavedForAnotherServer() async throws {
        let (settings, connection, _) = makeRig()
        stubOpenAI()
        let connector = OpenAICompatibleEndpointConnector(settings: settings, connection: connection)
        try await connector.connect(baseURLString: "https://one.example.com/v1", provider: .custom, typedAPIKey: "sk-one")
        ConnectorStubURLProtocol.clearRequests()

        try await connector.connect(baseURLString: "https://two.example.com/v1", provider: .custom, typedAPIKey: nil)

        XCTAssertFalse(ConnectorStubURLProtocol.requests.isEmpty)
        XCTAssertTrue(ConnectorStubURLProtocol.requests.allSatisfy {
            $0.url?.host == "two.example.com" && $0.value(forHTTPHeaderField: "Authorization") == nil
        })
    }

    func test_refreshApproved_sendsNothingToAServerNobodyApproved() async {
        let (settings, connection, _) = makeRig()
        stubOpenAI()

        await OpenAICompatibleEndpointConnector(settings: settings, connection: connection).refreshApproved()

        XCTAssertTrue(ConnectorStubURLProtocol.requests.isEmpty)
        XCTAssertNotNil(connection.state.failureDetail, "The user is asked to press Connect instead")
    }

    /// A model the user typed can work without being listed, so nothing automatic, and no repeated
    /// test, may swap it for a listed one.
    func test_aChosenModelTheServerDoesNotListSurvivesRefreshAndConnect() async throws {
        let (settings, connection, _) = makeRig()
        stubOpenAI()
        let connector = OpenAICompatibleEndpointConnector(settings: settings, connection: connection)
        try await connector.connect(
            baseURLString: "https://one.example.com/v1",
            provider: .custom,
            typedAPIKey: nil,
            choice: OpenAICompatibleConnectChoice(modelName: "my-finetune")
        )
        XCTAssertEqual(settings.openAICompatibleModelName, "my-finetune")
        XCTAssertTrue(connection.health.provesTextGeneration(by: "my-finetune"), "\(connection.health)")

        await connector.refreshApproved()
        XCTAssertEqual(settings.openAICompatibleModelName, "my-finetune")

        settings.setOpenAICompatibleModelName("")
        await connector.refreshApproved()
        XCTAssertFalse(settings.openAICompatibleModelName.isEmpty, "A missing model is still filled in")
    }

    func test_connect_refusedAddressKeepsTheModelAndFormatOfTheServerInUse() async {
        let (settings, connection, _) = makeRig()
        settings.setOpenAICompatibleModelName("qwen3.5:2b")
        do {
            try await OpenAICompatibleEndpointConnector(settings: settings, connection: connection).connect(
                baseURLString: "http://api.openai.com/v1",
                provider: .openAI,
                typedAPIKey: nil,
                choice: OpenAICompatibleConnectChoice(modelName: "gpt-6-luna", apiMode: .completions)
            )
            XCTFail("A public HTTP address must be refused")
        } catch {
            XCTAssertEqual(settings.openAICompatibleModelName, "qwen3.5:2b")
            XCTAssertEqual(settings.openAICompatibleAPIMode, .chatCompletions)
        }
    }

    func test_connect_toAProviderWithoutTextCompletionsTestsWithChat() async throws {
        let (settings, connection, _) = makeRig()
        stubOpenAI()
        settings.setOpenAICompatibleAPIMode(.completions)

        try await OpenAICompatibleEndpointConnector(settings: settings, connection: connection).connect(
            baseURLString: "https://api.deepseek.com/v1",
            provider: .deepSeek,
            typedAPIKey: "sk-test"
        )

        XCTAssertEqual(settings.openAICompatibleAPIMode, .chatCompletions)
        XCTAssertEqual(ConnectorStubURLProtocol.requests.last?.url?.path, "/v1/chat/completions")
    }

    /// Holds every `/models` answer until the returned closure is called, which releases enough of them
    /// that a regression fails its assertions instead of hanging.
    private func stubOpenAIHoldingModels() throws -> () -> Void {
        stubOpenAI()
        let answer = try XCTUnwrap(ConnectorStubURLProtocol.handler)
        let mayAnswer = DispatchSemaphore(value: 0)
        ConnectorStubURLProtocol.handler = { request in
            if request.url?.path.hasSuffix("/models") == true { _ = mayAnswer.wait(timeout: .now() + 10) }
            return try answer(request)
        }
        return { for _ in 0..<4 { mayAnswer.signal() } }
    }

    /// Switching the engine away and back while Connect lists models starts an automatic refresh. It
    /// must not take over, or Connect would skip choosing a model and the test.
    func test_automaticRefreshDuringConnectDoesNotTakeOver() async throws {
        let (settings, connection, _) = makeRig()
        let release = try stubOpenAIHoldingModels()
        let connector = OpenAICompatibleEndpointConnector(settings: settings, connection: connection)
        let connect = Task {
            try await connector.connect(
                baseURLString: "https://api.openai.com/v1", provider: .openAI, typedAPIKey: "sk-test"
            )
        }
        while connection.state != .connecting { await Task.yield() }

        let refresh = Task { await connector.refreshApproved() }
        await Task.yield()
        release()
        await refresh.value
        try await connect.value

        XCTAssertEqual(ConnectorStubURLProtocol.requests.compactMap { $0.url?.path }, ["/v1/models", "/v1/chat/completions"])
        XCTAssertEqual(settings.openAICompatibleModelName, "gpt-6-luna")
        XCTAssertTrue(connection.health.provesTextGeneration(by: "gpt-6-luna"), "\(connection.health)")
    }

    /// Choosing the endpoint in Settings starts two: the app lists the models of an engine that was just
    /// selected, and the page lists what it shows. Both need the answer, for the one that picks a model.
    func test_automaticRefreshesAtTheSameTimeAskTheServerOnce() async throws {
        let (settings, connection, _) = makeRig()
        stubOpenAI()
        try settings.approveOpenAICompatibleEndpoint(baseURLString: "https://api.openai.com/v1", provider: .openAI)
        let release = try stubOpenAIHoldingModels()
        let configuration = try settings.openAICompatibleApprovedConfiguration
        let fromTheApp = Task { await connection.refresh(configuration: configuration, apiKey: nil) }
        while connection.state != .connecting { await Task.yield() }

        let connector = OpenAICompatibleEndpointConnector(settings: settings, connection: connection)
        // Nothing between the flag and joining the first request suspends, so once it is set they share it.
        var hasJoined = false
        let fromThePage = Task {
            hasJoined = true
            await connector.refreshApproved()
        }
        while !hasJoined { await Task.yield() }
        release()
        await fromThePage.value
        let isShown = await fromTheApp.value

        XCTAssertTrue(isShown)
        XCTAssertEqual(ConnectorStubURLProtocol.requests.compactMap { $0.url?.path }, ["/v1/models"])
        XCTAssertEqual(settings.openAICompatibleModelName, "gpt-6-luna")
    }

    /// The app forgets what it knows about health when the model changes, also when Cotabby fills in the
    /// first one. The test still has to follow.
    func test_retry_testsTheModelItJustFilledIn() async throws {
        let (settings, connection, _) = makeRig()
        stubOpenAI()
        try settings.approveOpenAICompatibleEndpoint(baseURLString: "https://api.openai.com/v1", provider: .openAI)
        let modelChanges = settings.$openAICompatibleModelName.dropFirst().removeDuplicates()
            .sink { _ in connection.resetHealth() }
        XCTAssertEqual(settings.openAICompatibleModelName, "")

        await OpenAICompatibleEndpointConnector(settings: settings, connection: connection).retry()

        XCTAssertEqual(settings.openAICompatibleModelName, "gpt-6-luna")
        XCTAssertTrue(connection.health.provesTextGeneration(by: "gpt-6-luna"), "\(connection.health)")
        modelChanges.cancel()
    }

    /// Filling in the first model makes the app forget the refused key, and the status would say "Connected".
    func test_retry_fillsInNoModelWhileTheKeyIsRefused() async throws {
        let (settings, connection, _) = makeRig()
        let release = try stubOpenAIHoldingModels()
        try settings.approveOpenAICompatibleEndpoint(baseURLString: "https://api.openai.com/v1", provider: .openAI)
        let modelChanges = settings.$openAICompatibleModelName.dropFirst().removeDuplicates()
            .sink { _ in connection.resetHealth() }

        let retry = Task { await OpenAICompatibleEndpointConnector(settings: settings, connection: connection).retry() }
        while connection.state != .connecting { await Task.yield() }
        connection.recordGenerationFailure(
            KeychainCredentialError(status: errSecUserCanceled, subject: .apiKey),
            generation: connection.healthGeneration
        )
        release()
        await retry.value

        XCTAssertEqual(connection.health.failure?.kind, .keyUnreadable)
        XCTAssertEqual(settings.openAICompatibleModelName, "")
        XCTAssertFalse(ConnectorStubURLProtocol.requests.contains { $0.url?.path.hasSuffix("/chat/completions") == true })
        modelChanges.cancel()
    }

    func test_retry_testsTheSavedModelEvenWhenTheServerWillNotListModels() async throws {
        let (settings, connection, _) = makeRig()
        stubOpenAI()
        let answer = try XCTUnwrap(ConnectorStubURLProtocol.handler)
        let connector = OpenAICompatibleEndpointConnector(settings: settings, connection: connection)
        try await connector.connect(
            baseURLString: "https://one.example.com/v1", provider: .custom, typedAPIKey: nil,
            choice: OpenAICompatibleConnectChoice(modelName: "my-finetune")
        )
        ConnectorStubURLProtocol.handler = { request in
            guard request.url?.path.hasSuffix("/models") == true else { return try answer(request) }
            return (HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }

        await connector.retry()

        XCTAssertEqual(connection.listingFailure, .rejected)
        XCTAssertTrue(connection.lacksModelList, "Not a problem to report before a suggestion fails")
        XCTAssertTrue(connection.health.provesTextGeneration(by: "my-finetune"), "\(connection.health)")

        connection.setFailure(URLError(.notConnectedToInternet))
        XCTAssertFalse(connection.lacksModelList, "Describes only the latest listing")
    }

    func test_retry_testsTheSavedModelEvenWhenListingModelsTimesOut() async throws {
        let (settings, connection, _) = makeRig()
        stubOpenAI()
        let answer = try XCTUnwrap(ConnectorStubURLProtocol.handler)
        let connector = OpenAICompatibleEndpointConnector(settings: settings, connection: connection)
        try await connector.connect(baseURLString: "https://api.openai.com/v1", provider: .openAI, typedAPIKey: "sk-test")
        ConnectorStubURLProtocol.handler = { request in
            guard request.url?.path.hasSuffix("/models") == true else { return try answer(request) }
            throw URLError(.timedOut)
        }

        await connector.retry()

        XCTAssertEqual(connection.listingFailure, .unavailable)
        XCTAssertTrue(connection.health.provesTextGeneration(by: "gpt-6-luna"), "\(connection.health)")
    }

    /// "Allow", unlike "Always Allow", covers one read, so a second one would ask again.
    func test_retry_readsAnAllowedKeyOnlyOnce() async throws {
        let store = FlakyCredentialStore()
        let (settings, connection, _) = makeRig(credentials: store)
        stubOpenAI()
        let connector = OpenAICompatibleEndpointConnector(settings: settings, connection: connection)
        try await connector.connect(baseURLString: "https://api.openai.com/v1", provider: .openAI, typedAPIKey: "sk-test")
        ConnectorStubURLProtocol.clearRequests()
        let readsBefore = store.keyReadCount

        await connector.retry()

        XCTAssertEqual(store.keyReadCount - readsBefore, 1)
        let requests = ConnectorStubURLProtocol.requests
        XCTAssertGreaterThanOrEqual(requests.count, 2, "Lists the models, then tests one")
        for request in requests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test")
        }
    }

    func test_retry_asksForAnUnreadableKeyOnlyOnce() async throws {
        let store = FlakyCredentialStore()
        let (settings, connection, _) = makeRig(credentials: store)
        stubOpenAI()
        let connector = OpenAICompatibleEndpointConnector(settings: settings, connection: connection)
        try await connector.connect(baseURLString: "https://api.openai.com/v1", provider: .openAI, typedAPIKey: "sk-test")
        store.error = KeychainCredentialError(status: errSecUserCanceled, subject: .apiKey)
        store.failing = [.readKey]
        ConnectorStubURLProtocol.clearRequests()
        let readsBefore = store.keyReadCount

        await connector.retry()

        XCTAssertEqual(store.keyReadCount - readsBefore, 1, "Each read can bring up a Keychain prompt")
        XCTAssertEqual(connection.listingFailure, .keyUnreadable)
        XCTAssertTrue(ConnectorStubURLProtocol.requests.isEmpty)
    }

    func test_refresh_usesTheKeySettingsHasJustReadInsteadOfAskingAgain() async throws {
        let store = FlakyCredentialStore()
        let (settings, connection, _) = makeRig(credentials: store)
        stubOpenAI()
        let connector = OpenAICompatibleEndpointConnector(settings: settings, connection: connection)
        try await connector.connect(baseURLString: "https://api.openai.com/v1", provider: .openAI, typedAPIKey: "sk-test")
        ConnectorStubURLProtocol.clearRequests()
        let readsBefore = store.keyReadCount

        await connector.refreshApproved(
            justRead: JustReadAPIKey(owner: settings.openAICompatibleServerOwner, key: "sk-test")
        )

        XCTAssertEqual(store.keyReadCount, readsBefore)
        XCTAssertEqual(ConnectorStubURLProtocol.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test")
    }

    /// Try again reads the key first and asks a moment later, when another Connect may have switched servers.
    func test_aKeyReadForAnotherServerIsNeverSent() async throws {
        let (settings, connection, _) = makeRig()
        stubOpenAI()
        let connector = OpenAICompatibleEndpointConnector(settings: settings, connection: connection)
        try await connector.connect(baseURLString: "https://api.openai.com/v1", provider: .openAI, typedAPIKey: "sk-test")
        let other = SuggestionSettingsModel.apiKeyOwner(provider: .openAI, baseURLString: "https://old.example.com/v1")
        let stale = JustReadAPIKey(owner: other, key: "sk-old")
        ConnectorStubURLProtocol.clearRequests()

        await connector.refreshApproved(justRead: stale)
        await connector.retry(justRead: stale)

        let keys = ConnectorStubURLProtocol.requests.map { $0.value(forHTTPHeaderField: "Authorization") }
        XCTAssertGreaterThanOrEqual(keys.count, 3)
        XCTAssertEqual(Set(keys), ["Bearer sk-test"])
    }

    /// The answer arrives, and the server changes before the caller hears about it.
    func test_aListingReplacedAtTheLastMomentIsNotShown() async throws {
        let (settings, connection, _) = makeRig()
        try settings.approveOpenAICompatibleEndpoint(baseURLString: "http://localhost:1234/v1", provider: .custom)
        let configuration = try settings.openAICompatibleApprovedConfiguration
        let release = try stubOpenAIHoldingModels()
        let first = Task { await connection.refresh(configuration: configuration, apiKey: nil) }
        while connection.state != .connecting { await Task.yield() }
        // Nothing between the flag and joining the first request suspends, so once it is set they share it.
        var hasJoined = false
        let second = Task {
            hasJoined = true
            return await connection.refresh(configuration: configuration, apiKey: nil)
        }
        while !hasJoined { await Task.yield() }
        var isReplaced = false
        let answers = connection.objectWillChange.sink {
            guard !isReplaced else { return }
            isReplaced = true
            connection.invalidate()
        }
        release()

        for refresh in [first, second] {
            let isShown = await refresh.value
            XCTAssertFalse(isShown)
        }
        XCTAssertTrue(isReplaced)
        answers.cancel()
    }

    func test_retry_leavesAServerChosenMeanwhileAlone() async throws {
        let (settings, connection, _) = makeRig()
        stubOpenAI()
        let connector = OpenAICompatibleEndpointConnector(settings: settings, connection: connection)
        try await connector.connect(baseURLString: "https://api.openai.com/v1", provider: .openAI, typedAPIKey: "sk-test")
        let release = try stubOpenAIHoldingModels()
        ConnectorStubURLProtocol.clearRequests()

        let retry = Task { await connector.retry() }
        while connection.state != .connecting { await Task.yield() }
        // What the app does when the server or key changes.
        connection.invalidate()
        release()
        await retry.value

        XCTAssertFalse(ConnectorStubURLProtocol.requests.contains { $0.url?.path.hasSuffix("/chat/completions") == true })
        XCTAssertEqual(connection.health, .unknown)
    }

    func test_retry_trustsASuggestionThatArrivedWhileModelsWereListed() async throws {
        let (settings, connection, _) = makeRig()
        stubOpenAI()
        let connector = OpenAICompatibleEndpointConnector(settings: settings, connection: connection)
        try await connector.connect(baseURLString: "https://api.openai.com/v1", provider: .openAI, typedAPIKey: "sk-test")
        let release = try stubOpenAIHoldingModels()
        ConnectorStubURLProtocol.clearRequests()

        let retry = Task { await connector.retry() }
        while connection.state != .connecting { await Task.yield() }
        connection.recordGenerationSuccess(
            model: "gpt-6-luna", latency: 0.1, generation: connection.healthGeneration
        )
        release()
        await retry.value

        XCTAssertFalse(ConnectorStubURLProtocol.requests.contains { $0.url?.path.hasSuffix("/chat/completions") == true })
        XCTAssertTrue(connection.health.provesTextGeneration(by: "gpt-6-luna"), "\(connection.health)")
    }

    func test_retry_keepsAKeyDenialThatArrivedWhileModelsWereListed() async throws {
        let (settings, connection, _) = makeRig()
        stubOpenAI()
        let connector = OpenAICompatibleEndpointConnector(settings: settings, connection: connection)
        try await connector.connect(baseURLString: "https://api.openai.com/v1", provider: .openAI, typedAPIKey: "sk-test")
        let release = try stubOpenAIHoldingModels()
        ConnectorStubURLProtocol.clearRequests()

        let retry = Task { await connector.retry() }
        while connection.state != .connecting { await Task.yield() }
        connection.recordGenerationFailure(
            KeychainCredentialError(status: errSecUserCanceled, subject: .apiKey),
            generation: connection.healthGeneration
        )
        release()
        await retry.value

        XCTAssertFalse(ConnectorStubURLProtocol.requests.contains { $0.url?.path.hasSuffix("/chat/completions") == true })
        XCTAssertEqual(connection.health.failure?.kind, .keyUnreadable)
    }

    /// The test sends the key it was given, so its outcome must not hide that suggestions can't read one.
    func test_runTest_keepsAKeyDenialThatArrivedWhileItRan() async throws {
        for testFails in [false, true] {
            let (settings, connection, _) = makeRig()
            stubOpenAI()
            let connector = OpenAICompatibleEndpointConnector(settings: settings, connection: connection)
            try await connector.connect(
                baseURLString: "https://api.openai.com/v1", provider: .openAI, typedAPIKey: "sk-test"
            )
            let answer = try XCTUnwrap(ConnectorStubURLProtocol.handler)
            let gate = DispatchSemaphore(value: 0)
            ConnectorStubURLProtocol.handler = { request in
                _ = gate.wait(timeout: .now() + 10)
                if testFails { throw URLError(.timedOut) }
                return try answer(request)
            }

            let test = Task { await connector.runTest() }
            while connection.health != .testing { await Task.yield() }
            connection.recordGenerationFailure(
                KeychainCredentialError(status: errSecUserCanceled, subject: .apiKey),
                generation: connection.healthGeneration
            )
            gate.signal()
            await test.value

            XCTAssertEqual(connection.health.failure?.kind, .keyUnreadable, "test fails: \(testFails)")
        }
    }

    func test_aServerErrorIsNotReportedAsUnreachable() async throws {
        let (settings, connection, _) = makeRig()
        let connector = OpenAICompatibleEndpointConnector(settings: settings, connection: connection)
        ConnectorStubURLProtocol.handler = { request in
            (HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!, Data())
        }
        try await connector.connect(baseURLString: "https://one.example.com/v1", provider: .custom, typedAPIKey: nil)
        XCTAssertEqual(connection.listingFailure, .errored)

        ConnectorStubURLProtocol.handler = { _ in throw URLError(.cannotConnectToHost) }
        await connector.refreshApproved()
        XCTAssertEqual(connection.listingFailure, .unavailable)
    }

    func test_aModelTypedWhileModelsAreListedIsKept() async throws {
        let (settings, connection, _) = makeRig()
        let connector = OpenAICompatibleEndpointConnector(settings: settings, connection: connection)

        let releaseConnect = try stubOpenAIHoldingModels()
        let connect = Task {
            try await connector.connect(
                baseURLString: "https://api.openai.com/v1", provider: .openAI, typedAPIKey: "sk-test"
            )
        }
        while connection.state != .connecting { await Task.yield() }
        settings.setOpenAICompatibleModelName("typed-during-connect")
        releaseConnect()
        try await connect.value
        XCTAssertEqual(settings.openAICompatibleModelName, "typed-during-connect")
        XCTAssertTrue(connection.health.provesTextGeneration(by: "typed-during-connect"), "\(connection.health)")

        settings.setOpenAICompatibleModelName("")
        let releaseRefresh = try stubOpenAIHoldingModels()
        let refresh = Task { await connector.refreshApproved() }
        while connection.state != .connecting { await Task.yield() }
        settings.setOpenAICompatibleModelName("typed-during-refresh")
        releaseRefresh()
        await refresh.value
        XCTAssertEqual(settings.openAICompatibleModelName, "typed-during-refresh")
    }

    /// A saved name always belongs to the connected server: switching clears it, even when the new
    /// server then fails to list, so a later listing can fill it in.
    func test_connect_toAnotherServerForgetsTheOldModelEvenWhenListingFails() async throws {
        let (settings, connection, _) = makeRig()
        settings.setOpenAICompatibleModelName("qwen3.5:2b")
        settings.setPowerProfile(.openAICompatible(modelName: "qwen3.5:2b"), for: .battery)
        ConnectorStubURLProtocol.handler = { _ in throw URLError(.cannotConnectToHost) }
        let connector = OpenAICompatibleEndpointConnector(settings: settings, connection: connection)

        try await connector.connect(baseURLString: "https://api.openai.com/v1", provider: .openAI, typedAPIKey: "sk-test")
        XCTAssertNotNil(connection.state.failureDetail)
        XCTAssertEqual(settings.openAICompatibleModelName, "")
        XCTAssertEqual(settings.batteryEndpointModelName, "", "A power profile must not bring it back")

        stubOpenAI()
        await connector.refreshApproved()
        XCTAssertEqual(settings.openAICompatibleModelName, "gpt-6-luna")
    }

    /// Retrying the same server keeps an unlisted model whatever happened in between.
    func test_connect_toTheSameServerKeepsItsModelAfterAFailure() async throws {
        let (settings, connection, _) = makeRig()
        let connector = OpenAICompatibleEndpointConnector(settings: settings, connection: connection)
        ConnectorStubURLProtocol.handler = { _ in throw URLError(.cannotConnectToHost) }
        try await connector.connect(
            baseURLString: "https://one.example.com/v1",
            provider: .custom,
            typedAPIKey: nil,
            choice: OpenAICompatibleConnectChoice(modelName: "my-finetune")
        )
        XCTAssertNotNil(connection.state.failureDetail)

        stubOpenAI()
        try await connector.connect(baseURLString: "https://one.example.com/v1", provider: .custom, typedAPIKey: nil)
        XCTAssertEqual(settings.openAICompatibleModelName, "my-finetune")
        XCTAssertTrue(connection.health.provesTextGeneration(by: "my-finetune"), "\(connection.health)")
    }

    func test_connect_fromAProxyToTheServiceItselfLeavesTextCompletionsBehind() async throws {
        let (settings, connection, _) = makeRig()
        stubOpenAI()
        let connector = OpenAICompatibleEndpointConnector(settings: settings, connection: connection)
        try await connector.connect(
            baseURLString: "http://127.0.0.1:4000/v1",
            provider: .deepSeek,
            typedAPIKey: nil,
            choice: OpenAICompatibleConnectChoice(apiMode: .completions)
        )
        XCTAssertEqual(settings.openAICompatibleAPIMode, .completions)

        try await connector.connect(baseURLString: "https://api.deepseek.com/v1", provider: .deepSeek, typedAPIKey: "sk-test")
        XCTAssertEqual(settings.openAICompatibleAPIMode, .chatCompletions)
    }

    func test_serverInUse_onlyWhileTheEngineIsSelectedAndTheServerApproved() throws {
        let (settings, connection, _) = makeRig()
        let connector = OpenAICompatibleEndpointConnector(settings: settings, connection: connection)
        settings.selectEngine(.openAICompatible)
        XCTAssertNil(connector.serverInUse, "Nobody approved the server")

        try settings.approveOpenAICompatibleEndpoint(baseURLString: "https://api.openai.com/v1", provider: .openAI)
        XCTAssertEqual(
            connector.serverInUse,
            OpenAICompatibleServerInUse(baseURLString: "https://api.openai.com/v1", provider: .openAI, receivesTextNow: true)
        )

        settings.selectEngine(.llamaOpenSource)
        XCTAssertNil(connector.serverInUse, "Another engine generates")

        settings.setPowerProfile(.openAICompatible(modelName: "gpt-6-luna"), for: .pluggedIn)
        XCTAssertNil(connector.serverInUse, "Profiles do nothing while power switching is off")
        settings.setPowerBasedModelSwitchingEnabled(true)
        XCTAssertEqual(connector.serverInUse?.receivesTextNow, false, "Plugging in would start sending text")
    }

    private static func response(
        _ request: URLRequest,
        contentType: String = "application/json",
        body: String
    ) -> (HTTPURLResponse, Data) {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": contentType]
        )!
        return (response, Data(body.utf8))
    }
}

/// Answers every request from `handler` and records it, so a test can assert what was sent and in
/// which order. Static state is reset in `tearDown`; the suite's tests run one at a time.
private final class ConnectorStubURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    private static let lock = NSLock()
    private nonisolated(unsafe) static var recorded: [URLRequest] = []

    static var requests: [URLRequest] {
        lock.withLock { recorded }
    }

    static func clearRequests() {
        lock.withLock { recorded = [] }
    }

    static func reset() {
        handler = nil
        clearRequests()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.withLock { Self.recorded.append(request) }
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
