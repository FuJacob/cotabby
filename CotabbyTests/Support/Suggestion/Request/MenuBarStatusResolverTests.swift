import XCTest
@testable import Cotabby

/// Pins the menu bar status line: the copy of every status, and which one wins when several apply.
/// The clock, calendar, and locale are fixed, so results do not depend on the machine running them.
final class MenuBarStatusResolverTests: XCTestCase {
    // MARK: - One test per status

    func test_ready_whenNothingIsWrong() {
        XCTAssertEqual(
            resolve(),
            MenuBarStatus(tone: .working, message: "Ready")
        )
    }

    func test_turnedOff() {
        XCTAssertEqual(
            resolve { $0.isGloballyEnabled = false },
            MenuBarStatus(tone: .resting, message: "Cotabby is off", action: .turnOn)
        )
    }

    func test_pausedByUser() {
        XCTAssertEqual(
            resolve { $0.pauseState = .indefinitely },
            MenuBarStatus(
                tone: .resting, message: "Paused", action: .resume
            )
        )
    }

    func test_accessibilityMissing_usesTheSuppliedPaneName() {
        XCTAssertEqual(
            resolve { $0.accessibility = .missing },
            MenuBarStatus(
                tone: .needsAttention,
                message: "Needs permission",
                detail: "Cotabby needs Accessibility to see where you type.",
                action: .allowAccessibility
            )
        )
        let renamed = resolve {
            $0.accessibility = .missing
            $0.accessibilityPaneName = "Renamed Pane"
        }
        XCTAssertEqual(renamed.detail, "Cotabby needs Renamed Pane to see where you type.")
    }

    func test_accessibilityLimitedToSomeApps() {
        XCTAssertEqual(
            resolve { $0.accessibility = .limitedToSomeApps },
            MenuBarStatus(
                tone: .needsAttention,
                message: "Can't access every app",
                detail: "Cotabby can only see the apps chosen in System Settings.",
                action: .fixAccessibility
            )
        )
    }

    func test_appleIntelligenceUnavailable() {
        XCTAssertEqual(
            resolve { $0.appleIntelligence = .unavailable("Apple Intelligence is turned off.") },
            MenuBarStatus(
                tone: .needsAttention,
                message: "Engine unavailable",
                detail: "Apple Intelligence is turned off.",
                action: .chooseEngine
            )
        )
    }

    func test_noModelInstalled() {
        XCTAssertEqual(
            resolve {
                $0.selectedEngine = .llamaOpenSource
                $0.hasInstalledModel = false
            },
            MenuBarStatus(tone: .needsAttention, message: "No model yet", action: .getModel)
        )
    }

    func test_modelFailedToLoad() {
        let failed: (inout MenuBarStatusInput) -> Void = {
            $0.selectedEngine = .llamaOpenSource
            $0.modelState = .failed("Not enough memory.")
        }
        XCTAssertEqual(
            resolve(failed),
            MenuBarStatus(
                tone: .needsAttention,
                message: "Couldn't load model",
                detail: "Not enough memory.",
                action: .retryModel
            )
        )
    }

    func test_endpointNotSetUp_offersSetupInsteadOfRetrying() {
        XCTAssertEqual(
            resolve {
                $0.selectedEngine = .openAICompatible
                $0.endpoint = .notSetUp("Choose a model.")
            },
            MenuBarStatus(
                tone: .needsAttention,
                message: "Endpoint isn't set up",
                detail: "Choose a model.",
                action: .setUpEndpoint
            )
        )
    }

    func test_endpointFailures_sayWhatActuallyHappened() {
        let cases: [(endpoint: MenuBarStatusInput.Endpoint, message: String, action: MenuBarStatus.Action)] = [
            (.unreachable("Why."), "Can't reach endpoint", .retryEndpoint),
            (.returnedError("Why."), "Endpoint error", .retryEndpoint),
            (.keyUnreadable("Why."), "Can't read API key", .retryEndpoint),
            (.refused("Why."), "Endpoint refused the request", .openEndpointSettings),
            (.pausedAfterRefusals("Why."), "Endpoint refused the request", .openEndpointSettings),
            (.returnedNoText("Why."), "Endpoint sent no text", .openEndpointSettings)
        ]
        for testCase in cases {
            XCTAssertEqual(
                resolve {
                    $0.selectedEngine = .openAICompatible
                    $0.endpoint = testCase.endpoint
                },
                MenuBarStatus(
                    tone: .needsAttention, message: testCase.message, detail: "Why.", action: testCase.action
                )
            )
        }
    }

    func test_loadingModel() {
        XCTAssertEqual(
            resolve {
                $0.selectedEngine = .llamaOpenSource
                $0.modelState = .loading("Loading Qwen Small into memory.")
            },
            MenuBarStatus(tone: .resting, message: "Loading model")
        )
    }

    func test_connectingToEndpoint() {
        XCTAssertEqual(
            resolve {
                $0.selectedEngine = .openAICompatible
                $0.endpoint = .connecting
            },
            MenuBarStatus(tone: .resting, message: "Connecting")
        )
    }

    func test_pausedForLowPowerMode() {
        XCTAssertEqual(
            resolve { $0.isPausedForLowPowerMode = true },
            MenuBarStatus(
                tone: .resting,
                message: "Paused for Low Power Mode",
                action: .openBatterySettings
            )
        )
    }

    func test_offInApp() {
        XCTAssertEqual(
            resolve { $0.disabledAppName = "Slack" },
            MenuBarStatus(tone: .resting, message: "Off in Slack", action: .turnOnInApp)
        )
        let ghostty = resolve {
            $0.disabledAppName = "Ghostty"
            $0.needsGhosttySetting = true
        }
        XCTAssertEqual(ghostty.action, .openGhosttySettings, "Settings explains the pictures it needs")
    }

    func test_offOnSite() {
        XCTAssertEqual(
            resolve { $0.disabledSiteHost = "example.com" },
            MenuBarStatus(tone: .resting, message: "Off on example.com", action: .turnOnOnSite)
        )
    }

    func test_terminalApp() {
        XCTAssertEqual(
            resolve { $0.isTerminalApp = true },
            MenuBarStatus(tone: .resting, message: "Doesn't work in terminals")
        )
    }

    func test_integratedTerminal() {
        XCTAssertEqual(
            resolve { $0.isDisabledIntegratedTerminal = true },
            MenuBarStatus(
                tone: .resting,
                message: "Off in built-in terminals",
                action: .turnOnInIntegratedTerminals
            )
        )
    }

    func test_passwordField() {
        XCTAssertEqual(
            resolve { $0.field = .password },
            MenuBarStatus(tone: .resting, message: "Off in password fields")
        )
    }

    func test_unsupportedField() {
        XCTAssertEqual(
            resolve { $0.field = .unsupported },
            MenuBarStatus(tone: .resting, message: "Can't suggest here")
        )
    }

    // MARK: - Precedence

    /// Starts with everything wrong and fixes the winner each time, so every neighbouring pair in the
    /// priority order is checked. The endpoint is the engine here; the others are covered below.
    func test_priorityOrder_whenEverythingIsWrongAtOnce() {
        var input = Self.healthyInput
        input.isGloballyEnabled = false
        input.pauseState = .indefinitely
        input.accessibility = .missing
        input.selectedEngine = .openAICompatible
        input.endpoint = .unreachable("Why.")
        input.isPausedForLowPowerMode = true
        input.disabledAppName = "Slack"
        input.disabledSiteHost = "example.com"
        input.isTerminalApp = true
        input.isDisabledIntegratedTerminal = true
        input.field = .password

        let steps: [(message: String, fix: (inout MenuBarStatusInput) -> Void)] = [
            ("Cotabby is off", { $0.isGloballyEnabled = true }),
            ("Paused", { $0.pauseState = nil }),
            ("Needs permission", { $0.accessibility = .limitedToSomeApps }),
            ("Can't access every app", { $0.accessibility = .granted }),
            ("Can't reach endpoint", { $0.endpoint = .connecting }),
            ("Connecting", { $0.endpoint = .available }),
            ("Paused for Low Power Mode", { $0.isPausedForLowPowerMode = false }),
            ("Doesn't work in terminals", { $0.isTerminalApp = false }),
            ("Off in Slack", { $0.disabledAppName = nil }),
            ("Off on example.com", { $0.disabledSiteHost = nil }),
            ("Off in built-in terminals", { $0.isDisabledIntegratedTerminal = false }),
            ("Off in password fields", { $0.field = .unsupported }),
            ("Can't suggest here", { $0.field = .available }),
            ("Ready", { _ in })
        ]
        for step in steps {
            XCTAssertEqual(MenuBarStatusResolver.resolve(input).message, step.message)
            step.fix(&input)
        }
    }

    func test_otherEnginesProblemsAreIgnored() {
        for engine in SuggestionEngineKind.allCases {
            let status = resolve {
                $0.selectedEngine = engine
                if engine != .appleIntelligence { $0.appleIntelligence = .unavailable("Why.") }
                if engine != .llamaOpenSource {
                    $0.hasInstalledModel = false
                    $0.modelState = .failed("Why.")
                }
                if engine != .openAICompatible { $0.endpoint = .unreachable("Why.") }
            }
            XCTAssertEqual(status.message, "Ready", "\(engine)")
        }
    }

    func test_noModelInstalled_beatsTheLoadFailureItCauses() {
        let status = resolve {
            $0.selectedEngine = .llamaOpenSource
            $0.hasInstalledModel = false
            $0.modelState = .failed("No model found.")
        }
        XCTAssertEqual(status.message, "No model yet")
    }

    func test_idleModel_isReady_becauseItLoadsOnDemand() {
        let status = resolve {
            $0.selectedEngine = .llamaOpenSource
            $0.modelState = .idle
        }
        XCTAssertEqual(status.message, "Ready")
    }

    // MARK: - Pause wording

    func test_pauseEndingToday_showsOnlyTheTime_inTheGivenLocale() throws {
        let end = try date(day: 28, hour: 15, minute: 30)

        XCTAssertEqual(try pauseMessage(until: end), "Paused until 3:30 PM")
        XCTAssertEqual(try pauseMessage(until: end, locale: "de_DE"), "Paused until 15:30")
    }

    func test_pauseEndingTomorrow() throws {
        XCTAssertEqual(try pauseMessage(until: date(day: 29, hour: 0, minute: 0)), "Paused until tomorrow")
        // Thirty minutes from 11:45 PM: "until 12:15 AM" alone would not say which day.
        XCTAssertEqual(
            try pauseMessage(until: date(day: 29, hour: 0, minute: 15)),
            "Paused until tomorrow at 12:15 AM"
        )
    }

    func test_pauseEndingLater_includesTheDate() throws {
        let message = try pauseMessage(until: date(day: 30, hour: 9, minute: 0))

        // The joiner between date and time varies by macOS version, so check the parts.
        XCTAssertTrue(message.hasPrefix("Paused until Jun 30, 2026"), message)
        XCTAssertTrue(message.hasSuffix("9:00 AM"), message)
    }

    func test_expiredPause_isIgnored() throws {
        let now = try date(day: 28, hour: 14, minute: 0)
        var input = Self.healthyInput
        input.pauseState = .until(now)

        XCTAssertEqual(MenuBarStatusResolver.resolve(input, now: now).message, "Ready")
    }

    // MARK: - Fixtures

    /// Shared with the menu's own tests.
    static let healthyInput = MenuBarStatusInput(
        isGloballyEnabled: true,
        pauseState: nil,
        accessibility: .granted,
        accessibilityPaneName: "Accessibility",
        selectedEngine: .appleIntelligence,
        appleIntelligence: .available,
        hasInstalledModel: true,
        modelState: .ready("Loaded Qwen Small in-process."),
        endpoint: .available,
        isPausedForLowPowerMode: false,
        disabledAppName: nil,
        disabledSiteHost: nil,
        isTerminalApp: false,
        isDisabledIntegratedTerminal: false,
        field: .available
    )

    /// Resolves a healthy input after `change` breaks something in it.
    private func resolve(_ change: (inout MenuBarStatusInput) -> Void = { _ in }) -> MenuBarStatus {
        var input = Self.healthyInput
        change(&input)
        return MenuBarStatusResolver.resolve(input)
    }

    private func calendar() throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Toronto"))
        return calendar
    }

    /// A moment in June 2026, Toronto time.
    private func date(day: Int, hour: Int, minute: Int) throws -> Date {
        try XCTUnwrap(calendar().date(
            from: DateComponents(year: 2026, month: 6, day: day, hour: hour, minute: minute)
        ))
    }

    /// The message for a pause seen at 2 PM on June 28. Newer systems put a narrow no-break space
    /// before AM/PM; it is replaced with a plain one so the expectations stay readable.
    private func pauseMessage(until end: Date, locale: String = "en_US") throws -> String {
        var input = Self.healthyInput
        input.pauseState = .until(end)
        let status = MenuBarStatusResolver.resolve(
            input,
            now: try date(day: 28, hour: 14, minute: 0),
            calendar: try calendar(),
            locale: Locale(identifier: locale)
        )
        return status.message.replacingOccurrences(of: "\u{202F}", with: " ")
    }
}
