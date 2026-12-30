import XCTest
@testable import Cotabby

/// Tests for the words and status the "Endpoint" engine shows in Settings and onboarding. Both
/// surfaces render these values, so each case here is what the user reads in both places.
@MainActor
final class OpenAICompatibleConnectionPresentationTests: XCTestCase {
    // MARK: - Privacy note

    private let localAddress = "http://127.0.0.1:11434/v1"
    private let openAIAddress = "https://api.openai.com/v1"

    /// The note for an address, by default one that is already in use.
    private func note(
        _ address: String,
        _ provider: OpenAICompatibleProvider,
        inUse: (String, OpenAICompatibleProvider)? = nil,
        receivesTextNow: Bool = true
    ) -> OpenAICompatiblePrivacyNote {
        let server = inUse ?? (address, provider)
        return OpenAICompatiblePrivacyNote(
            baseURLString: address,
            provider: provider,
            serverInUse: OpenAICompatibleServerInUse(baseURLString: server.0, provider: server.1, receivesTextNow: receivesTextNow)
        )
    }

    func test_privacyNote_describesTheAddressNotTheProvider() {
        let local = note(localAddress, .ollama)
        XCTAssertTrue(local.isLocal)
        XCTAssertEqual(local.text, "Runs on this Mac. Nothing you type leaves your device.")

        let cloud = note(openAIAddress, .openAI)
        XCTAssertFalse(cloud.isLocal)
        XCTAssertEqual(cloud.text, "What you type, and any context you've turned on, is sent to OpenAI.")

        // A local provider pointed at another machine is described as that machine, not as local.
        let lan = note("http://192.168.1.20:11434/v1", .ollama)
        XCTAssertFalse(lan.isLocal)
        XCTAssertTrue(lan.text.contains("without encryption"), lan.text)
    }

    /// The local promise must never show while a cloud server still receives what the user types.
    func test_privacyNote_promisesNothingLeavesOnlyWhenNothingDoes() {
        let drafted = note(localAddress, .ollama, inUse: (openAIAddress, .openAI))
        XCTAssertFalse(drafted.isLocal)
        XCTAssertEqual(
            drafted.text,
            "Runs on this Mac, so nothing you type will leave your device once you connect. " +
                "Until then, what you type still goes to OpenAI."
        )
        XCTAssertTrue(
            note("", .custom, inUse: ("https://models.example.com/v1", .custom)).text
                .hasSuffix("Until then, what you type still goes to models.example.com.")
        )

        // Another local server, or none, is no reason to qualify it.
        XCTAssertTrue(note(localAddress, .ollama, inUse: ("http://127.0.0.1:1234/v1", .lmStudio)).isLocal)
        let unused = OpenAICompatiblePrivacyNote(baseURLString: localAddress, provider: .ollama, serverInUse: nil)
        XCTAssertEqual(unused.text, "Runs on this Mac. Nothing you type leaves your device.")
    }

    /// On battery with a local engine, but plugging in switches to the cloud server.
    func test_privacyNote_mentionsAServerOnlyAPowerProfileUsesWithoutSayingItReceivesTextNow() {
        let drafted = note(localAddress, .ollama, inUse: (openAIAddress, .openAI), receivesTextNow: false)
        XCTAssertFalse(drafted.isLocal)
        XCTAssertTrue(
            drafted.text.hasSuffix("Until then, what you type goes to OpenAI whenever a power profile switches to it."),
            drafted.text
        )
        XCTAssertTrue(note(openAIAddress, .openAI, receivesTextNow: false).text.hasPrefix("When you use this endpoint"))
    }

    func test_privacyNote_doesNotSayAServerReceivesTextBeforeItDoes() {
        let drafted = note(openAIAddress, .openAI, inUse: (localAddress, .ollama))
        XCTAssertEqual(
            drafted.text,
            "When you use this endpoint, what you type, and any context you've turned on, is sent to OpenAI."
        )
    }

    func test_privacyNote_namesNoServiceForCustomAndAsksForAnAddressWhenThereIsNone() {
        XCTAssertEqual(
            note("https://models.example.com/v1", .custom).text,
            "What you type, and any context you've turned on, is sent to this endpoint."
        )
        let empty = OpenAICompatiblePrivacyNote(baseURLString: "", provider: .custom, serverInUse: nil)
        XCTAssertFalse(empty.isLocal)
        XCTAssertEqual(empty.text, "Enter an endpoint address to see where your text would go.")
    }

    func test_privacyNote_namesTheHostWhenAProviderPointsAtAnotherServer() {
        XCTAssertEqual(
            note("https://proxy.example.com/v1", .openAI).text,
            "What you type, and any context you've turned on, is sent to proxy.example.com."
        )
    }

    // MARK: - Provider groups

    func test_providerGroups_listEveryProviderOnceAndDoNotCallCustomCloud() {
        let groups = OpenAICompatibleProviderGroup.all
        XCTAssertEqual(groups.map(\.title), ["On this Mac", "Cloud", "Other"])
        XCTAssertEqual(groups.flatMap(\.providers), OpenAICompatibleProvider.allCases)
        XCTAssertEqual(groups.last?.providers, [.custom])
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
