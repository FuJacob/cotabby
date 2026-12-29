import SwiftUI
import XCTest
@testable import Cotabby

/// Draws the redesigned menu in every state, from the same inputs and rules the app uses. Set
/// `COTABBY_SNAPSHOT_DIR` to keep the images (see `ViewSnapshot`).
@MainActor
final class MenuPanelViewTests: XCTestCase {
    func test_everyState_drawsAtTheMenusWidth() throws {
        for (name, content) in Self.states {
            for dark in [true, false] {
                let bitmap = try ViewSnapshot.capture(
                    MenuPanelView(content: content, isPresented: false) { _, _ in }, dark: dark, name: "menu-\(name)"
                )
                XCTAssertEqual(bitmap.size.width, MenuPanelView.width, name)
                XCTAssertGreaterThan(ViewSnapshot.distinctColorCount(bitmap), 10, name)
            }
        }
    }

    // MARK: - Where the button goes

    func test_onlyProblemsGetTheFilledButton() {
        XCTAssertEqual(MenuActionPlacement.placement(of: .allowAccessibility, tone: .needsAttention), .primary)
        XCTAssertEqual(MenuActionPlacement.placement(of: .openBatterySettings, tone: .resting), .link)
        XCTAssertEqual(MenuActionPlacement.placement(of: .resume, tone: .resting), .header)
        XCTAssertEqual(MenuActionPlacement.placement(of: .turnOn, tone: .resting), .header)
    }

    func test_actionsWithNowhereToGo_orAlreadyInTheMenu_areHidden() {
        XCTAssertEqual(MenuActionPlacement.placement(of: .turnOnInApp, tone: .resting), .hidden)
        XCTAssertEqual(MenuActionPlacement.placement(of: .turnOnOnSite, tone: .resting), .hidden)
    }

    // MARK: - States

    private static var states: [(String, MenuPanelContent)] {
        [
            ("ready", content()),
            ("ready-endpoint", content(engine: .openAICompatible)),
            ("ready-apple", content(engine: .appleIntelligence)),
            ("paused", content { $0.pauseState = .indefinitely }),
            ("off", content { $0.isGloballyEnabled = false }),
            ("loading", content { $0.modelState = .loading("Loading") }),
            ("connecting", content(engine: .openAICompatible) { $0.endpoint = .connecting }),
            ("off-app", content(app: .init(name: "Slack", isOn: false)) { $0.disabledAppName = "Slack" }),
            ("off-site", content { $0.disabledSiteHost = "github.com" }),
            ("terminal", content(app: nil) { $0.isTerminalApp = true }),
            ("integrated-terminal", content { $0.isDisabledIntegratedTerminal = true }),
            ("password", content { $0.field = .password }),
            ("unsupported-field", content { $0.field = .unsupported }),
            ("low-power", content { $0.isPausedForLowPowerMode = true }),
            ("no-permission", content { $0.accessibility = .missing }),
            ("some-apps", content { $0.accessibility = .limitedToSomeApps }),
            ("no-model", content(hasModel: false) { $0.hasInstalledModel = false }),
            ("model-failed", content { $0.modelState = .failed("There isn't enough free memory to load it.") }),
            ("apple-unavailable", content(engine: .appleIntelligence) {
                $0.appleIntelligence = .unavailable("Turn on Apple Intelligence in System Settings.")
            }),
            ("endpoint-not-set-up", content(engine: .openAICompatible, hasModel: false) {
                $0.endpoint = .notSetUp("Choose or enter a model before generating suggestions.")
            }),
            ("endpoint-unreachable", content(engine: .openAICompatible) {
                $0.endpoint = .unreachable("Could not connect to the server.")
            }),
            ("endpoint-refused", content(engine: .openAICompatible) {
                $0.endpoint = .refused("401: Incorrect API key provided.")
            }),
            ("endpoint-no-text", content(engine: .openAICompatible) {
                $0.endpoint = .returnedNoText("The model used its whole budget on reasoning.")
            }),
            ("endpoint-long-error", content(engine: .openAICompatible) {
                $0.endpoint = .pausedAfterRefusals(String(repeating: "The model does not support this request. ", count: 12))
            }),
            ("extras", {
                var extras = content()
                extras.screenReading = .needsPermission
                extras.showsPredictionTip = true
                extras.showsDebugNotice = true
                return extras
            }()),
            ("long-names", content(
                model: "Qwen3 Coder 30B A3B Instruct Q4_K_M", app: .init(name: "Microsoft Remote Desktop Beta", isOn: true)
            ))
        ]
    }

    private static func content(
        engine: SuggestionEngineKind = .llamaOpenSource,
        model: String? = nil,
        hasModel: Bool = true,
        app: MenuPanelContent.AppSwitch? = .init(name: "Slack", isOn: true),
        _ change: (inout MenuBarStatusInput) -> Void = { _ in }
    ) -> MenuPanelContent {
        var input = MenuBarStatusResolverTests.healthyInput
        input.selectedEngine = engine
        change(&input)
        let modelName = model ?? (engine == .openAICompatible ? "gpt-5-mini" : "Qwen Small")
        return MenuPanelContent(
            version: "0.8.0",
            status: MenuBarStatusResolver.resolve(input),
            engine: .init(value: engine.displayLabel, selectedID: nil, choices: []),
            model: engine == .appleIntelligence || !hasModel ? nil : .init(value: modelName, selectedID: nil, choices: []),
            length: .init(value: "4–7 words", selectedID: nil, choices: []),
            screenReading: .on,
            readsClipboard: false,
            app: app
        )
    }
}
