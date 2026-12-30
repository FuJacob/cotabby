import XCTest
@testable import Cotabby

/// Pins the menu bar status line: the copy of every status, and which one wins when several apply.
/// The clock, calendar, and locale are fixed, so results do not depend on the machine running them.
final class MenuBarStatusResolverTests: XCTestCase {
    // MARK: - One test per status

    func test_ready_whenNothingIsWrong() {
        XCTAssertEqual(
            resolve(),
            MenuBarStatus(tone: .working, lead: "Ready", completion: "when you are")
        )
    }

    func test_turnedOff() {
        XCTAssertEqual(
            resolve { $0.isGloballyEnabled = false },
            MenuBarStatus(tone: .resting, lead: "Cotabby is off", primaryAction: .turnOn)
        )
    }

    func test_pausedByUser() {
        XCTAssertEqual(
            resolve { $0.pauseState = .indefinitely },
            MenuBarStatus(
                tone: .resting, lead: "Paused", completion: "until you turn it back on", primaryAction: .resume
            )
        )
    }

    func test_accessibilityMissing_usesTheSuppliedPaneName() {
        XCTAssertEqual(
            resolve { $0.accessibility = .missing },
            MenuBarStatus(
                tone: .needsAttention,
                lead: "Cotabby needs permission",
                detail: "Turn on Accessibility to get suggestions",
                primaryAction: .allowAccessibility
            )
        )
        let renamed = resolve {
            $0.accessibility = .missing
            $0.accessibilityPaneName = "Renamed Pane"
        }
        XCTAssertEqual(renamed.detail, "Turn on Renamed Pane to get suggestions")
    }

    func test_accessibilityLimitedToSomeApps() {
        XCTAssertEqual(
            resolve { $0.accessibility = .limitedToSomeApps },
            MenuBarStatus(
                tone: .needsAttention,
                lead: "Cotabby only has access to some apps",
                primaryAction: .fixAccessibility
            )
        )
    }

    func test_appleIntelligenceUnavailable() {
        XCTAssertEqual(
            resolve { $0.appleIntelligence = .unavailable("Apple Intelligence is turned off.") },
            MenuBarStatus(
                tone: .needsAttention,
                lead: "Apple Intelligence isn't available",
                detail: "Apple Intelligence is turned off.",
                primaryAction: .chooseEngine
            )
        )
    }

    func test_noModelInstalled() {
        XCTAssertEqual(
            resolve {
                $0.selectedEngine = .llamaOpenSource
                $0.hasInstalledModel = false
            },
            MenuBarStatus(tone: .needsAttention, lead: "No model yet", primaryAction: .getModel)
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
                lead: "Couldn't load Qwen Small",
                detail: "Not enough memory.",
                primaryAction: .retryModel
            )
        )
        let unnamed = resolve {
            failed(&$0)
            $0.modelName = nil
        }
        XCTAssertEqual(unnamed.lead, "Couldn't load your model")
    }

    func test_endpointNotSetUp_offersSetupInsteadOfRetrying() {
        XCTAssertEqual(
            resolve {
                $0.selectedEngine = .openAICompatible
                $0.endpoint = .notSetUp("Choose a model.")
            },
            MenuBarStatus(
                tone: .needsAttention,
                lead: "Your endpoint isn't set up",
                detail: "Choose a model.",
                primaryAction: .setUpEndpoint
            )
        )
    }

    func test_endpointFailures_sayWhatActuallyHappened() {
        let cases: [(endpoint: MenuBarStatusInput.Endpoint, lead: String)] = [
            (.unreachable("Why."), "Can't reach your endpoint"),
            (.returnedError("Why."), "Your endpoint returned an error"),
            (.refused("Why."), "Your endpoint refused the request"),
            (.returnedNoText("Why."), "Your endpoint sent back no text"),
            (.keyUnreadable("Why."), "Can't read your API key"),
            (.pausedAfterRefusals("Why."), "Your endpoint keeps refusing requests")
        ]
        for testCase in cases {
            XCTAssertEqual(
                resolve {
                    $0.selectedEngine = .openAICompatible
                    $0.endpoint = testCase.endpoint
                },
                MenuBarStatus(
                    tone: .needsAttention,
                    lead: testCase.lead,
                    detail: "Why.",
                    primaryAction: .retryEndpoint,
                    secondaryAction: .openEndpointSettings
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
            MenuBarStatus(tone: .resting, lead: "Loading", completion: "your model")
        )
    }

    func test_connectingToEndpoint() {
        XCTAssertEqual(
            resolve {
                $0.selectedEngine = .openAICompatible
                $0.endpoint = .connecting
            },
            MenuBarStatus(tone: .resting, lead: "Connecting", completion: "to your endpoint")
        )
    }

    func test_pausedForLowPowerMode() {
        XCTAssertEqual(
            resolve { $0.isPausedForLowPowerMode = true },
            MenuBarStatus(
                tone: .resting,
                lead: "Paused",
                completion: "for Low Power Mode",
                primaryAction: .openBatterySettings
            )
        )
    }

    func test_offInApp() {
        XCTAssertEqual(
            resolve { $0.disabledAppName = "Slack" },
            MenuBarStatus(tone: .resting, lead: "Off", completion: "in Slack", primaryAction: .turnOnInApp)
        )
    }

    func test_offOnSite() {
        XCTAssertEqual(
            resolve { $0.disabledSiteHost = "example.com" },
            MenuBarStatus(tone: .resting, lead: "Off", completion: "on example.com", primaryAction: .turnOnOnSite)
        )
    }

    func test_terminalApp() {
        XCTAssertEqual(
            resolve { $0.isTerminalApp = true },
            MenuBarStatus(tone: .resting, lead: "Doesn't work in terminals")
        )
    }

    func test_integratedTerminal() {
        XCTAssertEqual(
            resolve { $0.isDisabledIntegratedTerminal = true },
            MenuBarStatus(
                tone: .resting,
                lead: "Off",
                completion: "in built-in terminals",
                primaryAction: .turnOnInIntegratedTerminals
            )
        )
    }

    func test_passwordField() {
        XCTAssertEqual(
            resolve { $0.field = .password },
            MenuBarStatus(tone: .resting, lead: "Off", completion: "in password fields")
        )
    }

    func test_unsupportedField() {
        XCTAssertEqual(
            resolve { $0.field = .unsupported },
            MenuBarStatus(tone: .resting, lead: "Can't suggest in this field")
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

        let steps: [(lead: String, completion: String?, fix: (inout MenuBarStatusInput) -> Void)] = [
            ("Cotabby is off", nil, { $0.isGloballyEnabled = true }),
            ("Paused", "until you turn it back on", { $0.pauseState = nil }),
            ("Cotabby needs permission", nil, { $0.accessibility = .limitedToSomeApps }),
            ("Cotabby only has access to some apps", nil, { $0.accessibility = .granted }),
            ("Can't reach your endpoint", nil, { $0.endpoint = .connecting }),
            ("Connecting", "to your endpoint", { $0.endpoint = .available }),
            ("Paused", "for Low Power Mode", { $0.isPausedForLowPowerMode = false }),
            ("Doesn't work in terminals", nil, { $0.isTerminalApp = false }),
            ("Off", "in Slack", { $0.disabledAppName = nil }),
            ("Off", "on example.com", { $0.disabledSiteHost = nil }),
            ("Off", "in built-in terminals", { $0.isDisabledIntegratedTerminal = false }),
            ("Off", "in password fields", { $0.field = .unsupported }),
            ("Can't suggest in this field", nil, { $0.field = .available }),
            ("Ready", "when you are", { _ in })
        ]
        for step in steps {
            let status = MenuBarStatusResolver.resolve(input)
            XCTAssertEqual(status.lead, step.lead)
            XCTAssertEqual(status.completion, step.completion, step.lead)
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
            XCTAssertEqual(status.lead, "Ready", "\(engine)")
        }
    }

    func test_noModelInstalled_beatsTheLoadFailureItCauses() {
        let status = resolve {
            $0.selectedEngine = .llamaOpenSource
            $0.hasInstalledModel = false
            $0.modelState = .failed("No model found.")
        }
        XCTAssertEqual(status.lead, "No model yet")
    }

    func test_idleModel_isReady_becauseItLoadsOnDemand() {
        let status = resolve {
            $0.selectedEngine = .llamaOpenSource
            $0.modelState = .idle
        }
        XCTAssertEqual(status.lead, "Ready")
    }

    // MARK: - Pause wording

    func test_pauseEndingToday_showsOnlyTheTime_inTheGivenLocale() throws {
        let end = try date(day: 28, hour: 15, minute: 30)

        XCTAssertEqual(try pauseCompletion(until: end), "until 3:30 PM")
        XCTAssertEqual(try pauseCompletion(until: end, locale: "de_DE"), "until 15:30")
    }

    func test_pauseEndingTomorrow() throws {
        XCTAssertEqual(try pauseCompletion(until: date(day: 29, hour: 0, minute: 0)), "until tomorrow")
        // Thirty minutes from 11:45 PM: "until 12:15 AM" alone would not say which day.
        XCTAssertEqual(
            try pauseCompletion(until: date(day: 29, hour: 0, minute: 15)),
            "until tomorrow at 12:15 AM"
        )
    }

    func test_pauseEndingLater_includesTheDate() throws {
        let completion = try pauseCompletion(until: date(day: 30, hour: 9, minute: 0))

        // The joiner between date and time varies by macOS version, so check the parts.
        XCTAssertTrue(completion.hasPrefix("until Jun 30, 2026"), completion)
        XCTAssertTrue(completion.hasSuffix("9:00 AM"), completion)
    }

    func test_expiredPause_isIgnored() throws {
        let now = try date(day: 28, hour: 14, minute: 0)
        var input = Self.healthyInput
        input.pauseState = .until(now)

        XCTAssertEqual(MenuBarStatusResolver.resolve(input, now: now).lead, "Ready")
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
        modelName: "Qwen Small",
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

    /// The completion for a pause seen at 2 PM on June 28. Newer systems put a narrow no-break space
    /// before AM/PM; it is replaced with a plain one so the expectations stay readable.
    private func pauseCompletion(until end: Date, locale: String = "en_US") throws -> String {
        var input = Self.healthyInput
        input.pauseState = .until(end)
        let status = MenuBarStatusResolver.resolve(
            input,
            now: try date(day: 28, hour: 14, minute: 0),
            calendar: try calendar(),
            locale: Locale(identifier: locale)
        )
        return try XCTUnwrap(status.completion).replacingOccurrences(of: "\u{202F}", with: " ")
    }
}
