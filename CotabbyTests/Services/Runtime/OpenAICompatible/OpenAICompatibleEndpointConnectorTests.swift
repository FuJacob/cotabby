import Foundation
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

    private func makeRig() -> (SuggestionSettingsModel, OpenAICompatibleConnectionModel, OpenAICompatibleCredentialStoring) {
        let credentials = InMemoryOpenAICompatibleCredentialStore()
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
