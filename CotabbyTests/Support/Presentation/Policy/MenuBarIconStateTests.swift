import XCTest
@testable import Cotabby

@MainActor
final class MenuBarIconStateTests: XCTestCase {
    func test_problemsShowTheDot() {
        XCTAssertEqual(icon { $0.accessibility = .missing }, .needsAttention)
        XCTAssertEqual(
            icon {
                $0.selectedEngine = .llamaOpenSource
                $0.modelState = .failed("No memory")
            },
            .needsAttention
        )
    }

    func test_choicesThatLast_fadeTheIcon() {
        XCTAssertEqual(icon { $0.isGloballyEnabled = false }, .resting)
        XCTAssertEqual(icon { $0.pauseState = .indefinitely }, .resting)
        XCTAssertEqual(icon { $0.isPausedForLowPowerMode = true }, .resting)
        XCTAssertEqual(icon { $0.disabledAppName = "Slack" }, .resting)
        XCTAssertEqual(icon { $0.isTerminalApp = true }, .resting)
        XCTAssertEqual(icon { $0.disabledSiteHost = "github.com" }, .resting)
        XCTAssertEqual(icon { $0.isDisabledIntegratedTerminal = true }, .resting)
    }

    func test_passingStates_leaveTheIconAlone() {
        XCTAssertEqual(icon(), .normal)
        XCTAssertEqual(
            icon {
                $0.selectedEngine = .llamaOpenSource
                $0.modelState = .loading("Loading")
            },
            .normal
        )
        XCTAssertEqual(icon { $0.field = .password }, .normal)
        XCTAssertEqual(icon { $0.pauseState = .until(.distantPast) }, .normal)
    }

    func test_passwordFieldOnADisabledSite_keepsTheIconFaded() {
        var input = MenuBarStatusResolverTests.healthyInput
        input.field = .password
        let status = MenuBarStatusResolver.resolve(input)
        XCTAssertEqual(MenuBarIconState(status: status, input: input, followsDisabledSite: true), .resting)
        // Any other field reveals its site, so what came before it no longer matters.
        input.field = .available
        XCTAssertEqual(
            MenuBarIconState(status: MenuBarStatusResolver.resolve(input), input: input, followsDisabledSite: true),
            .normal
        )
    }

    func test_voiceOverReadsTheReason() {
        XCTAssertEqual(label(), "Cotabby")
        XCTAssertEqual(label { $0.pauseState = .indefinitely }, "Cotabby, Paused until you turn it back on")
        XCTAssertEqual(label { $0.disabledAppName = "Slack" }, "Cotabby, Off in Slack")
        XCTAssertEqual(label { $0.accessibility = .missing }, "Cotabby, Cotabby needs permission")
    }

    func test_voiceOverReadsWhyItIsOff_whileTheEngineIsStillStarting() {
        XCTAssertEqual(
            label {
                $0.selectedEngine = .llamaOpenSource
                $0.modelState = .loading("Loading")
                $0.disabledSiteHost = "github.com"
            },
            "Cotabby, Off on github.com"
        )
        XCTAssertEqual(
            label {
                $0.selectedEngine = .openAICompatible
                $0.endpoint = .connecting
                $0.isDisabledIntegratedTerminal = true
            },
            "Cotabby, Off in built-in terminals"
        )
        XCTAssertEqual(
            label {
                $0.pauseState = .indefinitely
                $0.disabledAppName = "Slack"
            },
            "Cotabby, Paused until you turn it back on"
        )
    }

    private func label(_ change: (inout MenuBarStatusInput) -> Void = { _ in }) -> String {
        var input = MenuBarStatusResolverTests.healthyInput
        change(&input)
        let status = MenuBarStatusResolver.resolve(input)
        return MenuBarIconState(status: status, input: input).accessibilityLabel(for: status, input: input)
    }

    private func icon(_ change: (inout MenuBarStatusInput) -> Void = { _ in }) -> MenuBarIconState {
        var input = MenuBarStatusResolverTests.healthyInput
        change(&input)
        return MenuBarIconState(status: MenuBarStatusResolver.resolve(input), input: input)
    }
}
