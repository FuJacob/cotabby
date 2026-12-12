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

    /// The approval rule's visible half: a new user's first screen never shows the refusal the
    /// engine records for a server nobody approved, only "nothing is sent until Connect".
    func test_liveStatus_staysHiddenUntilConnectUnlessAlreadyConnected() {
        let refusal = OpenAICompatibleConnectionState.failed("Press Connect to confirm …")
        XCTAssertFalse(Rules.showsLiveStatus(hasUncommittedChanges: false, hasPressedConnect: false, state: refusal))
        XCTAssertFalse(Rules.showsLiveStatus(hasUncommittedChanges: false, hasPressedConnect: false, state: .idle))
        XCTAssertTrue(Rules.showsLiveStatus(hasUncommittedChanges: false, hasPressedConnect: true, state: refusal))
        XCTAssertTrue(Rules.showsLiveStatus(
            hasUncommittedChanges: false, hasPressedConnect: false, state: .ready(modelCount: 2)
        ), "A returning user's working server shows as connected")
        XCTAssertFalse(Rules.showsLiveStatus(
            hasUncommittedChanges: true, hasPressedConnect: true, state: .ready(modelCount: 2)
        ), "The status describes the saved server, not the provider being looked at")
    }

    func test_endpointReady_needsAListedCatalogAndAModel() {
        XCTAssertTrue(Rules.isEndpointReady(state: .ready(modelCount: 1), modelName: "qwen3.5:2b"))
        XCTAssertFalse(Rules.isEndpointReady(state: .ready(modelCount: 1), modelName: "  "))
        XCTAssertFalse(Rules.isEndpointReady(state: .connecting, modelName: "qwen3.5:2b"))
        XCTAssertFalse(Rules.isEndpointReady(state: .failed("offline"), modelName: "qwen3.5:2b"))
        XCTAssertFalse(Rules.isEndpointReady(state: .idle, modelName: "qwen3.5:2b"))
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
