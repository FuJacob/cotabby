import XCTest
@testable import Cotabby

/// Tests for the words and status the "Server or API" engine shows in Settings and onboarding. Both
/// surfaces render these values, so each case here is what the user reads in both places.
@MainActor
final class OpenAICompatibleConnectionPresentationTests: XCTestCase {
    // MARK: - Privacy note

    func test_privacyNote_describesTheAddressNotTheProvider() {
        let local = OpenAICompatiblePrivacyNote(baseURLString: "http://127.0.0.1:11434/v1", provider: .ollama)
        XCTAssertTrue(local.isLocal)
        XCTAssertEqual(local.text, "Runs on this Mac. Nothing you type leaves your device.")

        let cloud = OpenAICompatiblePrivacyNote(baseURLString: "https://api.openai.com/v1", provider: .openAI)
        XCTAssertFalse(cloud.isLocal)
        XCTAssertEqual(cloud.text, "What you type, and any context you've turned on, is sent to OpenAI.")

        // A local provider pointed at another machine is described as that machine, not as local.
        let lan = OpenAICompatiblePrivacyNote(baseURLString: "http://192.168.1.20:11434/v1", provider: .ollama)
        XCTAssertFalse(lan.isLocal)
        XCTAssertTrue(lan.text.contains("without encryption"), lan.text)
    }

    func test_privacyNote_namesNoServiceForCustomAndAsksForAnAddressWhenThereIsNone() {
        let custom = OpenAICompatiblePrivacyNote(baseURLString: "https://models.example.com/v1", provider: .custom)
        XCTAssertEqual(custom.text, "What you type, and any context you've turned on, is sent to this server.")

        let empty = OpenAICompatiblePrivacyNote(baseURLString: "", provider: .custom)
        XCTAssertFalse(empty.isLocal)
        XCTAssertEqual(empty.text, "Enter a server address to see where your text would go.")
    }

    func test_privacyNote_namesTheHostWhenAProviderPointsAtAnotherServer() {
        let proxied = OpenAICompatiblePrivacyNote(baseURLString: "https://proxy.example.com/v1", provider: .openAI)
        XCTAssertEqual(proxied.text, "What you type, and any context you've turned on, is sent to proxy.example.com.")
    }

    // MARK: - Connection status

    func test_status_beforeConnectingIsNeutralAndConnectingIsBusy() {
        let idle = OpenAICompatibleConnectionStatus(state: .idle, health: .unknown)
        XCTAssertEqual(idle.summary, "Not connected")
        XCTAssertEqual(idle.tone, .neutral)
        XCTAssertFalse(idle.isBusy)

        let connecting = OpenAICompatibleConnectionStatus(state: .connecting, health: .unknown)
        XCTAssertEqual(connecting.summary, "Connecting…")
        XCTAssertTrue(connecting.isBusy)
    }

    func test_status_onceReachable_healthWinsOverTheModelCount() {
        let listed = OpenAICompatibleConnectionStatus(state: .ready(modelCount: 3), health: .unknown)
        XCTAssertEqual(listed.summary, "Connected · 3 models")
        XCTAssertEqual(listed.tone, .success)

        let testing = OpenAICompatibleConnectionStatus(state: .ready(modelCount: 3), health: .testing)
        XCTAssertEqual(testing.summary, "Testing…")
        XCTAssertTrue(testing.isBusy)

        let working = OpenAICompatibleConnectionStatus(
            state: .ready(modelCount: 3),
            health: .working(model: "gpt-6-luna", latencyMilliseconds: 240)
        )
        XCTAssertEqual(working.summary, "Working · gpt-6-luna · 240 ms")
        XCTAssertEqual(working.symbolName, "checkmark.circle.fill")
        XCTAssertEqual(working.tone, .success)

        let failing = OpenAICompatibleConnectionStatus(
            state: .ready(modelCount: 3),
            health: .failing(.init(kind: .rejected, message: "Incorrect API key"))
        )
        XCTAssertEqual(failing.summary, "Incorrect API key")
        XCTAssertEqual(failing.symbolName, "exclamationmark.triangle.fill")
        XCTAssertEqual(failing.tone, .warning)
    }

    func test_status_aFailedConnectionIgnoresStaleHealth() {
        let status = OpenAICompatibleConnectionStatus(
            state: .failed("The server returned HTTP 503."),
            health: .working(model: "old", latencyMilliseconds: 10)
        )
        XCTAssertEqual(status.summary, "The server returned HTTP 503.")
        XCTAssertEqual(status.tone, .warning)
    }

    // MARK: - Model choices

    func test_modelChoices_offerRecommendationsBeforeConnectingAndGroupTheCatalogAfter() {
        let openAI = OpenAICompatibleProvider.openAI.profile
        let beforeConnecting = OpenAICompatibleModelChoices(catalog: [], profile: openAI)
        XCTAssertEqual(beforeConnecting.recommended, openAI.recommendedModels)
        XCTAssertTrue(beforeConnecting.others.isEmpty)

        let connected = OpenAICompatibleModelChoices(
            catalog: ["gpt-6-luna", "gpt-6.3-astra", "text-embedding-3-small", "babbage-002"],
            profile: openAI
        )
        XCTAssertEqual(connected.recommended, ["gpt-6-luna"])
        XCTAssertEqual(connected.others, ["babbage-002"])
        XCTAssertEqual(connected.reasoningOnly, ["gpt-6.3-astra"])
    }
}
