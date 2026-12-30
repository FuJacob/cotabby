import XCTest
@testable import Cotabby

@MainActor
final class SetupReadinessTests: XCTestCase {
    func test_aWorkingEngineIsReady() {
        XCTAssertEqual(SetupReadiness(input: input(), download: nil), .ready)
        // A model that is already there writes suggestions while another downloads.
        XCTAssertEqual(
            SetupReadiness(input: input(.llamaOpenSource), download: .downloading(progress: 0.5)), .ready
        )
    }

    func test_withoutAModelTheDownloadDecides() {
        var input = input(.llamaOpenSource)
        input.hasInstalledModel = false
        // The runtime also reports a failed load while there is no model, which must not win.
        input.modelState = .failed("No model")
        let expected: [(ModelDownloadState?, SetupReadiness)] = [
            (.downloading(progress: 0.64), .downloading(percent: 64)), (.downloading(progress: nil), .downloading(percent: nil)),
            (.paused(progress: 0.2), .downloadPaused), (.failed("Offline"), .downloadFailed),
            (.downloaded, .loadingModel), (.idle, .notSetUp), (nil, .notSetUp)
        ]
        for (download, readiness) in expected {
            XCTAssertEqual(SetupReadiness(input: input, download: download), readiness)
        }
    }

    func test_whatStopsCotabbyEverywhereComesFirst() {
        var input = input(.llamaOpenSource)
        input.hasInstalledModel = false
        input.accessibility = .limitedToSomeApps
        XCTAssertEqual(SetupReadiness(input: input, download: nil), .needsAccessibility)
        input.pauseState = .indefinitely
        XCTAssertEqual(SetupReadiness(input: input, download: nil), .paused)
        input.isGloballyEnabled = false
        XCTAssertEqual(SetupReadiness(input: input, download: nil), .turnedOff)
    }

    func test_enginesThatAreNotSetUpOrFailing() {
        var apple = input()
        apple.appleIntelligence = .unavailable("Not on this Mac")
        XCTAssertEqual(SetupReadiness(input: apple, download: nil), .notSetUp)

        var endpoint = input(.openAICompatible)
        endpoint.endpoint = .notSetUp("No model")
        XCTAssertEqual(SetupReadiness(input: endpoint, download: nil), .notSetUp)
        endpoint.endpoint = .connecting
        XCTAssertEqual(SetupReadiness(input: endpoint, download: nil), .connecting)
        endpoint.endpoint = .unreachable("Offline")
        XCTAssertEqual(SetupReadiness(input: endpoint, download: nil), .trouble("Can't reach endpoint"))

        var model = input(.llamaOpenSource)
        model.modelState = .loading("Loading")
        XCTAssertEqual(SetupReadiness(input: model, download: nil), .loadingModel)
        model.modelState = .failed("Broken file")
        XCTAssertEqual(SetupReadiness(input: model, download: nil), .trouble("Couldn't load model"))
    }

    func test_lowPowerMode() {
        var input = input()
        input.isPausedForLowPowerMode = true
        XCTAssertEqual(SetupReadiness(input: input, download: nil), .lowPower)

        // Ending Low Power Mode would not help with what is missing.
        input.selectedEngine = .llamaOpenSource
        input.hasInstalledModel = false
        XCTAssertEqual(SetupReadiness(input: input, download: nil), .notSetUp)
        XCTAssertEqual(SetupReadiness(input: input, download: .downloading(progress: 0.5)), .lowPower)
        input.selectedEngine = .openAICompatible
        input.endpoint = .notSetUp("No model")
        XCTAssertEqual(SetupReadiness(input: input, download: nil), .notSetUp)
        // A failing endpoint is still named, as in the menu, but gets no text.
        input.endpoint = .unreachable("Offline")
        XCTAssertEqual(SetupReadiness(input: input, download: nil), .trouble("Can't reach endpoint", isAsked: false))
        input.isPausedForLowPowerMode = false
        XCTAssertEqual(SetupReadiness(input: input, download: nil), .trouble("Can't reach endpoint"))
        input.endpoint = .pausedAfterRefusals("Bad key")
        XCTAssertEqual(
            SetupReadiness(input: input, download: nil), .trouble("Endpoint refused the request", isAsked: false)
        )
    }

    private func input(_ engine: SuggestionEngineKind = .appleIntelligence) -> MenuBarStatusInput {
        MenuBarStatusInput(
            isGloballyEnabled: true, pauseState: nil, accessibility: .granted, accessibilityPaneName: "Accessibility",
            selectedEngine: engine, appleIntelligence: .available, hasInstalledModel: true, modelState: .ready("Ready"),
            endpoint: .available, isPausedForLowPowerMode: false, isTerminalApp: false,
            isDisabledIntegratedTerminal: false, field: .available
        )
    }
}
