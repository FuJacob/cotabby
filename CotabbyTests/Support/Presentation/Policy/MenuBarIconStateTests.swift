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

    func test_voiceOverReadsTheReason() {
        let paused = MenuBarStatus(tone: .resting, lead: "Paused", completion: "until tomorrow")
        XCTAssertEqual(MenuBarIconState.resting.accessibilityLabel(for: paused), "Cotabby, Paused until tomorrow")
        XCTAssertEqual(MenuBarIconState.normal.accessibilityLabel(for: paused), "Cotabby")
    }

    private func icon(_ change: (inout MenuBarStatusInput) -> Void = { _ in }) -> MenuBarIconState {
        var input = MenuBarStatusResolverTests.healthyInput
        change(&input)
        return MenuBarIconState(status: MenuBarStatusResolver.resolve(input), input: input)
    }
}
