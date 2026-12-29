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
        XCTAssertNil(
            Rules.connectProblem(provider: .openAI, address: "http://127.0.0.1:4000/v1", apiKey: ""),
            "A returning user's proxy behind the OpenAI tile may need no key"
        )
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

    func test_target_restoresAnAddressTypedForATileAfterBrowsingAnother() {
        let saved = "http://127.0.0.1:11434/v1"
        var target = OnboardingEndpointTarget(savedProvider: .ollama, savedBaseURL: saved)
        func select(_ provider: OpenAICompatibleProvider) {
            target.select(provider, savedProvider: .ollama, savedBaseURL: saved)
        }
        select(.custom)
        target.address = "https://half.example"
        select(.openAI)
        XCTAssertEqual(target.address, "https://api.openai.com/v1", "A tile with no edit starts where it always did")
        select(.custom)
        XCTAssertEqual(target.address, "https://half.example")
        select(.openAI)
        select(.custom)
        XCTAssertEqual(target.address, "https://half.example", "Looking at an edit does not discard it")
    }

    func test_target_followsANewSavedAddressUnlessTheUserEditedTheirs() {
        let old = "http://127.0.0.1:11500/v1"
        let new = "http://127.0.0.1:11600/v1"
        var browsedAway = OnboardingEndpointTarget(savedProvider: .ollama, savedBaseURL: old)
        browsedAway.select(.openAI, savedProvider: .ollama, savedBaseURL: old)
        browsedAway.select(.ollama, savedProvider: .ollama, savedBaseURL: new)
        XCTAssertEqual(browsedAway.address, new)

        var onScreen = OnboardingEndpointTarget(savedProvider: .ollama, savedBaseURL: old)
        onScreen.savedEndpointChanged(savedProvider: .ollama, savedBaseURL: new)
        XCTAssertEqual(onScreen.address, new)

        onScreen.address = "http://127.0.0.1:9/v1"
        onScreen.savedEndpointChanged(savedProvider: .ollama, savedBaseURL: old)
        XCTAssertEqual(onScreen.address, "http://127.0.0.1:9/v1", "An edit is the user's")

        // Once Connect saved the edit, it follows later changes like any saved address.
        onScreen.finishConnect(provider: .ollama, address: "http://127.0.0.1:9/v1")
        onScreen.savedEndpointChanged(savedProvider: .ollama, savedBaseURL: new)
        XCTAssertEqual(onScreen.address, new)
    }

    /// Two tiles can share one proxy address, so Settings can change the provider alone.
    func test_target_followsAProviderOnlyChange() {
        let proxy = "http://127.0.0.1:4000/v1"
        var target = OnboardingEndpointTarget(savedProvider: .openAI, savedBaseURL: proxy)
        target.select(.deepSeek, savedProvider: .openAI, savedBaseURL: proxy)
        XCTAssertEqual(target.address, "https://api.deepseek.com/v1")

        target.savedEndpointChanged(savedProvider: .deepSeek, savedBaseURL: proxy)
        XCTAssertEqual(target.address, proxy)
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
    func test_liveStatus_staysHiddenUntilConnectUnlessTheSavedServerHasOne() {
        let refusal = OpenAICompatibleConnectionState.failed("Press Connect to confirm …")
        XCTAssertFalse(Rules.savedServerHasStatus(savedServerIsApproved: false, state: refusal))
        XCTAssertFalse(Rules.savedServerHasStatus(savedServerIsApproved: true, state: .idle))
        XCTAssertTrue(Rules.savedServerHasStatus(savedServerIsApproved: true, state: .connecting))

        XCTAssertFalse(Rules.showsLiveStatus(hasUncommittedChanges: false, hasPressedConnect: false, savedServerHasStatus: false))
        XCTAssertTrue(Rules.showsLiveStatus(hasUncommittedChanges: false, hasPressedConnect: true, savedServerHasStatus: false))
        XCTAssertTrue(
            Rules.showsLiveStatus(hasUncommittedChanges: false, hasPressedConnect: false, savedServerHasStatus: true),
            "A returning user's approved server being contacted shows as such"
        )
        XCTAssertFalse(
            Rules.showsLiveStatus(hasUncommittedChanges: true, hasPressedConnect: true, savedServerHasStatus: true),
            "The status describes the saved server, not the provider being looked at"
        )
    }

    private func hint(
        _ provider: OpenAICompatibleProvider,
        address: String? = nil,
        saved: OpenAICompatibleProvider = .ollama,
        savedURL: String = "http://127.0.0.1:11500/v1",
        approved: Bool = true,
        inUse: Bool
    ) -> String {
        var target = OnboardingEndpointTarget(savedProvider: saved, savedBaseURL: savedURL)
        target.select(provider, savedProvider: saved, savedBaseURL: savedURL)
        if let address { target.address = address }
        return Rules.idleHint(
            target: target,
            savedProvider: saved,
            savedBaseURL: savedURL,
            savedServerIsApproved: approved,
            savedServerInUse: inUse
        )
    }

    func test_idleHint_namesTheServerInUseOnlyWhileTextGoesToIt() {
        XCTAssertEqual(
            hint(.openAI, inUse: true),
            "Press Connect to use OpenAI. Until then Cotabby keeps using Ollama."
        )
        // Approved, but another engine writes the suggestions: neither claim would be true. The server
        // may be answering a Connect right now, and a tier card can switch the engine to it.
        XCTAssertEqual(hint(.openAI, inUse: false), "Press Connect to use OpenAI.")
        XCTAssertEqual(
            hint(.openAI, approved: false, inUse: false),
            "Cotabby sends nothing until you press Connect."
        )
    }

    func test_idleHint_namesAddressesWhenOnlyTheAddressChanges() {
        XCTAssertEqual(
            hint(.ollama, address: "http://127.0.0.1:11434/v1", inUse: true),
            "Press Connect to use http://127.0.0.1:11434/v1. Until then Cotabby keeps using http://127.0.0.1:11500/v1."
        )
    }

    // MARK: - Readiness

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
            "This server lists no text models. Load one on the server, then press Connect again."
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
            "This server lists no text models. Load one on the server, then press Connect again."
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
