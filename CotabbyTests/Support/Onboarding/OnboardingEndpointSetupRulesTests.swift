import XCTest
@testable import Cotabby

/// When setup's Endpoint page asks for a key, when it may continue, and what it says when it may not.
@MainActor
final class OnboardingEndpointSetupRulesTests: XCTestCase {
    private typealias Rules = OnboardingEndpointSetupRules

    func test_apiKeyField_isShownForCloudAndCustomProvidersOnly() {
        for provider in OpenAICompatibleProvider.allCases {
            let isOnThisMac = provider.profile.location == .thisMac
            XCTAssertEqual(Rules.showsAPIKeyField(for: provider), !isOnThisMac, "\(provider)")
        }
    }

    private let ollama = OpenAICompatibleProvider.ollama.profile

    func test_endpointReady_needsAListedTextModelThatIsChosen() {
        let catalog = ["qwen3.5:2b", "nomic-embed-text"]
        XCTAssertTrue(Rules.isEndpointReady(state: .ready(modelCount: 2), catalog: catalog, modelName: "qwen3.5:2b", profile: ollama, health: .unknown))
        XCTAssertFalse(Rules.isEndpointReady(state: .ready(modelCount: 2), catalog: catalog, modelName: "  ", profile: ollama, health: .unknown))
        XCTAssertFalse(Rules.isEndpointReady(state: .connecting, catalog: catalog, modelName: "qwen3.5:2b", profile: ollama, health: .unknown))
        XCTAssertFalse(Rules.isEndpointReady(state: .failed("offline"), catalog: catalog, modelName: "qwen3.5:2b", profile: ollama, health: .unknown))
    }

    /// A name left over from the previous server does not count when this server lists nothing.
    func test_endpointReady_rejectsAModelTheServerDoesNotList() {
        XCTAssertFalse(Rules.isEndpointReady(state: .ready(modelCount: 0), catalog: [], modelName: "llama3", profile: ollama, health: .unknown))
        XCTAssertFalse(Rules.isEndpointReady(
            state: .ready(modelCount: 1), catalog: ["qwen3.5:2b"], modelName: "llama3", profile: ollama, health: .unknown
        ))
        XCTAssertEqual(
            Rules.modelProblem(catalog: [], modelName: "llama3", profile: ollama, health: .unknown),
            "This endpoint lists no text models. Load one on its server, then press Connect again."
        )
        XCTAssertEqual(
            Rules.modelProblem(catalog: ["qwen3.5:2b"], modelName: "llama3", profile: ollama, health: .unknown),
            "Choose a model to continue."
        )
        XCTAssertNil(Rules.modelProblem(catalog: ["qwen3.5:2b"], modelName: "qwen3.5:2b", profile: ollama, health: .unknown))
    }

    /// The resolver falls back to the first model even when every one is an embeddings model.
    func test_endpointReady_rejectsAnEmbeddingsOnlyServer() {
        let catalog = ["nomic-embed-text"]
        XCTAssertFalse(Rules.isEndpointReady(
            state: .ready(modelCount: 1), catalog: catalog, modelName: "nomic-embed-text", profile: ollama, health: .unknown
        ))
        XCTAssertEqual(
            Rules.modelProblem(catalog: catalog, modelName: "nomic-embed-text", profile: ollama, health: .unknown),
            "This endpoint lists no text models. Load one on its server, then press Connect again."
        )
    }

    /// A name is only a hint. Once the test request got text from the model, Continue must not stay
    /// blocked, but an embeddings-only server whose test never passed still is.
    func test_endpointReady_acceptsAModelWhoseTestPassedWhateverItsName() {
        let model = "llama-3-embedded-chat"
        func isReady(_ health: OpenAICompatibleEndpointHealth) -> Bool {
            Rules.isEndpointReady(
                state: .ready(modelCount: 1), catalog: [model], modelName: model, profile: ollama, health: health
            )
        }
        XCTAssertTrue(isReady(.working(model: model, latencyMilliseconds: 90)))
        XCTAssertFalse(isReady(.working(model: "another", latencyMilliseconds: 90)))
        XCTAssertFalse(isReady(.testing))
        XCTAssertFalse(isReady(.failing(.init(kind: .rejected, message: "no"))))
        XCTAssertNil(Rules.modelProblem(
            catalog: [model], modelName: model, profile: ollama, health: .working(model: model, latencyMilliseconds: 90)
        ))
    }
}
