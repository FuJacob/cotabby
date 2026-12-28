import XCTest
@testable import Cotabby

/// Tests for the onboarding "Server or API" setup rules: which address a tile connects to, which
/// fields it asks for, when Connect may go ahead, and when the shared status is shown.
@MainActor
final class OnboardingEndpointSetupRulesTests: XCTestCase {
    private typealias Rules = OnboardingEndpointSetupRules

    func test_initialAddress_keepsTheSavedAddressForTheSavedProviderAndDefaultsOtherwise() {
        let saved = "http://127.0.0.1:11500/v1"
        XCTAssertEqual(Rules.initialAddress(for: .ollama, savedProvider: .ollama, savedBaseURL: saved), saved)
        XCTAssertEqual(
            Rules.initialAddress(for: .openAI, savedProvider: .ollama, savedBaseURL: saved),
            "https://api.openai.com/v1"
        )
        XCTAssertEqual(Rules.initialAddress(for: .custom, savedProvider: .ollama, savedBaseURL: saved), "")
    }

    func test_fields_cloudAsksForAKeyCustomForAnAddressAndAnOptionalKey() {
        for provider in OpenAICompatibleProvider.allCases {
            switch provider.profile.location {
            case .thisMac:
                XCTAssertFalse(Rules.showsAPIKeyField(for: provider), "\(provider)")
                XCTAssertFalse(Rules.showsAddressField(for: provider), "\(provider)")
            case .cloud:
                XCTAssertTrue(Rules.showsAPIKeyField(for: provider), "\(provider)")
                XCTAssertFalse(Rules.showsAddressField(for: provider), "\(provider)")
            case .userDefined:
                XCTAssertTrue(Rules.showsAPIKeyField(for: provider))
                XCTAssertTrue(Rules.showsAddressField(for: provider))
            }
        }
    }

    func test_connectProblem_blocksAnEmptyAddressAndAMissingRequiredKeyBeforeAnythingIsSent() {
        XCTAssertEqual(
            Rules.connectProblem(provider: .custom, address: "  ", apiKey: ""),
            "Enter your server's address, then connect."
        )
        XCTAssertEqual(
            Rules.connectProblem(provider: .openAI, address: "https://api.openai.com/v1", apiKey: ""),
            "Paste your OpenAI API key, then connect."
        )
        XCTAssertNil(Rules.connectProblem(provider: .openAI, address: "https://api.openai.com/v1", apiKey: "sk-1"))
        XCTAssertNil(Rules.connectProblem(provider: .ollama, address: "http://127.0.0.1:11434/v1", apiKey: ""))
    }

    func test_uncommittedChanges_followProviderAndAddressIgnoringSurroundingSpaces() {
        let saved = "http://127.0.0.1:11434/v1"
        XCTAssertFalse(Rules.hasUncommittedChanges(
            provider: .ollama, address: " \(saved) ", savedProvider: .ollama, savedBaseURL: saved
        ))
        XCTAssertTrue(Rules.hasUncommittedChanges(
            provider: .openAI, address: saved, savedProvider: .ollama, savedBaseURL: saved
        ))
        XCTAssertTrue(Rules.hasUncommittedChanges(
            provider: .ollama, address: "http://127.0.0.1:11500/v1", savedProvider: .ollama, savedBaseURL: saved
        ))
    }

    // MARK: - Addresses

    func test_address_restoresWhatWasTypedForATileAfterBrowsingAnother() {
        let saved = "http://127.0.0.1:11434/v1"
        let drafts: [OpenAICompatibleProvider: String] = [.custom: "https://half.example"]
        XCTAssertEqual(
            Rules.address(for: .custom, drafts: drafts, savedProvider: .ollama, savedBaseURL: saved),
            "https://half.example"
        )
        XCTAssertEqual(
            Rules.address(for: .openAI, drafts: drafts, savedProvider: .ollama, savedBaseURL: saved),
            "https://api.openai.com/v1",
            "A tile with no draft starts where it always did"
        )
    }

    /// A returning user's saved Ollama address can point at a port the server left; onboarding shows
    /// that address as text, so it must offer the way back to the default.
    func test_defaultAddressOffer_onlyWhenAKnownProviderShowsAnotherAddress() {
        XCTAssertEqual(
            Rules.defaultAddressOffer(for: .ollama, address: "http://127.0.0.1:11500/v1"),
            OpenAICompatibleProvider.ollama.profile.defaultBaseURL
        )
        XCTAssertNil(Rules.defaultAddressOffer(for: .ollama, address: " http://127.0.0.1:11434/v1 "))
        XCTAssertNil(Rules.defaultAddressOffer(for: .custom, address: "https://models.example.com/v1"))
    }

    // MARK: - Status

    /// The approval rule's visible half: a new user's first screen never shows the refusal the
    /// engine records for a server nobody approved, only "nothing is sent until Connect".
    func test_liveStatus_staysHiddenUntilConnectUnlessTheSavedServerIsInUse() {
        let refusal = OpenAICompatibleConnectionState.failed("Press Connect to confirm …")
        XCTAssertFalse(Rules.savedServerInUse(savedServerIsApproved: false, state: refusal))
        XCTAssertFalse(Rules.savedServerInUse(savedServerIsApproved: true, state: .idle))
        XCTAssertTrue(Rules.savedServerInUse(savedServerIsApproved: true, state: .connecting))

        XCTAssertFalse(Rules.showsLiveStatus(hasUncommittedChanges: false, hasPressedConnect: false, savedServerInUse: false))
        XCTAssertTrue(Rules.showsLiveStatus(hasUncommittedChanges: false, hasPressedConnect: true, savedServerInUse: false))
        XCTAssertTrue(
            Rules.showsLiveStatus(hasUncommittedChanges: false, hasPressedConnect: false, savedServerInUse: true),
            "A returning user's approved server being contacted shows as such"
        )
        XCTAssertFalse(
            Rules.showsLiveStatus(hasUncommittedChanges: true, hasPressedConnect: true, savedServerInUse: true),
            "The status describes the saved server, not the provider being looked at"
        )
    }

    /// Never claim nothing is sent while the engine is talking to the saved server.
    func test_idleHint_namesTheSavedServerWhileItIsInUse() {
        XCTAssertEqual(
            Rules.idleHint(provider: .openAI, savedProvider: .ollama, hasUncommittedChanges: true, savedServerInUse: true),
            "Press Connect to use OpenAI. Until then Cotabby keeps using Ollama."
        )
        XCTAssertEqual(
            Rules.idleHint(provider: .openAI, savedProvider: .ollama, hasUncommittedChanges: true, savedServerInUse: false),
            "Cotabby sends nothing until you press Connect."
        )
    }

    // MARK: - Readiness

    private let ollama = OpenAICompatibleProvider.ollama.profile

    func test_endpointReady_needsAListedTextModelThatIsChosen() {
        let catalog = ["qwen3.5:2b", "nomic-embed-text"]
        XCTAssertTrue(Rules.isEndpointReady(state: .ready(modelCount: 2), catalog: catalog, modelName: "qwen3.5:2b", profile: ollama))
        XCTAssertFalse(Rules.isEndpointReady(state: .ready(modelCount: 2), catalog: catalog, modelName: "  ", profile: ollama))
        XCTAssertFalse(Rules.isEndpointReady(state: .connecting, catalog: catalog, modelName: "qwen3.5:2b", profile: ollama))
        XCTAssertFalse(Rules.isEndpointReady(state: .failed("offline"), catalog: catalog, modelName: "qwen3.5:2b", profile: ollama))
    }

    /// A name left over from the previous server does not count when this server lists nothing.
    func test_endpointReady_rejectsAModelTheServerDoesNotList() {
        XCTAssertFalse(Rules.isEndpointReady(state: .ready(modelCount: 0), catalog: [], modelName: "llama3", profile: ollama))
        XCTAssertFalse(Rules.isEndpointReady(
            state: .ready(modelCount: 1), catalog: ["qwen3.5:2b"], modelName: "llama3", profile: ollama
        ))
        XCTAssertEqual(
            Rules.modelProblem(catalog: [], modelName: "llama3", profile: ollama),
            "This server lists no text models. Load one on the server, then press Connect again."
        )
        XCTAssertEqual(
            Rules.modelProblem(catalog: ["qwen3.5:2b"], modelName: "llama3", profile: ollama),
            "Choose a model to continue."
        )
        XCTAssertNil(Rules.modelProblem(catalog: ["qwen3.5:2b"], modelName: "qwen3.5:2b", profile: ollama))
    }

    /// The resolver falls back to the first model even when every one is an embeddings model.
    func test_endpointReady_rejectsAnEmbeddingsOnlyServer() {
        let catalog = ["nomic-embed-text"]
        XCTAssertFalse(Rules.isEndpointReady(
            state: .ready(modelCount: 1), catalog: catalog, modelName: "nomic-embed-text", profile: ollama
        ))
        XCTAssertEqual(
            Rules.modelProblem(catalog: catalog, modelName: "nomic-embed-text", profile: ollama),
            "This server lists no text models. Load one on the server, then press Connect again."
        )
    }

    func test_planLabel_namesTheConnectedProviderAndModel() {
        XCTAssertEqual(
            Rules.planLabel(provider: .openAI, modelName: "gpt-6-luna", isReady: true),
            "OpenAI · gpt-6-luna"
        )
        XCTAssertEqual(
            Rules.planLabel(provider: .openAI, modelName: "gpt-6-luna", isReady: false),
            "Server or API · connect a provider above"
        )
    }
}
