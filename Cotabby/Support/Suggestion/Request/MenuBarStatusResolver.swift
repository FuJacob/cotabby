import Foundation

/// File overview:
/// Picks the one status the menu bar shows when several things are true at once. Pure and
/// deterministic: the clock, calendar, and locale are parameters.
///
/// It sits beside `SuggestionAvailabilityEvaluator` because the two must agree on whether Cotabby is
/// blocked. They differ in order on purpose. The evaluator only needs some reason to stop; this names
/// the reason worth acting on first, so problems that stop Cotabby everywhere (permission, engine)
/// come before ones that apply only here (this app, this field). A new blocking rule in the evaluator
/// needs a matching status here, or the menu would say "Ready" while nothing appears.
nonisolated enum MenuBarStatusResolver {
    /// The first matching status, in priority order.
    static func resolve(
        _ input: MenuBarStatusInput,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> MenuBarStatus {
        guard input.isGloballyEnabled else {
            return MenuBarStatus(tone: .resting, message: "Cotabby is off", action: .turnOn)
        }
        // An expired pause may linger until the settings model clears it, so check it against `now`.
        if let pause = input.pauseState?.activeState(at: now) {
            return MenuBarStatus(
                tone: .resting,
                message: pauseMessage(pause, now: now, calendar: calendar, locale: locale),
                action: .resume
            )
        }
        return accessibilityProblem(input)
            ?? engineStatus(input)
            ?? localStatus(input)
            ?? MenuBarStatus(tone: .working, message: "Ready")
    }

    /// A clock time alone is only unambiguous today, so later times name the day.
    private static func pauseMessage(
        _ pause: SuggestionPauseState,
        now: Date,
        calendar: Calendar,
        locale: Locale
    ) -> String {
        guard case let .until(end) = pause else { return "Paused" }

        func formatted(_ date: Date.FormatStyle.DateStyle, _ time: Date.FormatStyle.TimeStyle) -> String {
            end.formatted(Date.FormatStyle(
                date: date, time: time, locale: locale, calendar: calendar, timeZone: calendar.timeZone
            ))
        }

        if calendar.isDate(end, inSameDayAs: now) {
            return "Paused until \(formatted(.omitted, .shortened))"
        }
        // Calendar arithmetic rather than adding 24 hours, which is wrong when the clocks change.
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
        if let tomorrow, calendar.isDate(end, inSameDayAs: tomorrow) {
            // "Pause Until Tomorrow" ends at the start of the day; a short pause can also cross midnight.
            return end == tomorrow ? "Paused until tomorrow" : "Paused until tomorrow at \(formatted(.omitted, .shortened))"
        }
        return "Paused until \(formatted(.abbreviated, .shortened))"
    }

    private static func accessibilityProblem(_ input: MenuBarStatusInput) -> MenuBarStatus? {
        switch input.accessibility {
        case .granted:
            return nil
        case .missing:
            return MenuBarStatus(
                tone: .needsAttention,
                message: "Needs permission",
                detail: "Cotabby needs \(input.accessibilityPaneName) to see where you type.",
                action: .allowAccessibility
            )
        case .limitedToSomeApps:
            return MenuBarStatus(
                tone: .needsAttention,
                message: "Can't access every app",
                detail: "Cotabby can only see the apps chosen in System Settings.",
                action: .fixAccessibility
            )
        }
    }

    /// The selected engine's failure or progress. Switching on the engine first is what keeps another
    /// engine's trouble out of the menu.
    private static func engineStatus(_ input: MenuBarStatusInput) -> MenuBarStatus? {
        switch input.selectedEngine {
        case .appleIntelligence:
            guard case let .unavailable(reason) = input.appleIntelligence else { return nil }
            return MenuBarStatus(
                tone: .needsAttention,
                message: "Engine unavailable",
                detail: reason,
                action: .chooseEngine
            )
        case .llamaOpenSource:
            return modelStatus(input)
        case .openAICompatible:
            return endpointStatus(input.endpoint)
        }
    }

    private static func modelStatus(_ input: MenuBarStatusInput) -> MenuBarStatus? {
        // Before the load failure: with no model on disk the runtime also reports a failed load, and
        // trying that again cannot help.
        guard input.hasInstalledModel else {
            return MenuBarStatus(tone: .needsAttention, message: "No model yet", action: .getModel)
        }
        switch input.modelState {
        case let .failed(message):
            return MenuBarStatus(
                tone: .needsAttention,
                message: "Couldn't load model",
                detail: message,
                action: .retryModel
            )
        case .loading:
            return MenuBarStatus(tone: .resting, message: "Loading model")
        case .idle, .ready:
            // An idle runtime loads its model on the next request, so it is not a problem.
            return nil
        }
    }

    /// Retrying helps with a passing problem. The rest need another key, model or address, so their button
    /// opens the endpoint's settings, which show the full error and can try again too.
    private static func endpointStatus(_ endpoint: MenuBarStatusInput.Endpoint) -> MenuBarStatus? {
        func problem(_ message: String, _ detail: String, _ action: MenuBarStatus.Action) -> MenuBarStatus {
            MenuBarStatus(tone: .needsAttention, message: message, detail: detail, action: action)
        }
        switch endpoint {
        case .available:
            return nil
        case .connecting:
            return MenuBarStatus(tone: .resting, message: "Connecting")
        case let .notSetUp(reason):
            return problem("Endpoint isn't set up", reason, .setUpEndpoint)
        case let .unreachable(reason):
            return problem("Can't reach endpoint", reason, .retryEndpoint)
        case let .returnedError(reason):
            return problem("Endpoint error", reason, .retryEndpoint)
        case let .keyUnreadable(reason):
            return problem("Can't read API key", reason, .retryEndpoint)
        case let .refused(reason), let .pausedAfterRefusals(reason):
            return problem("Endpoint refused the request", reason, .openEndpointSettings)
        case let .returnedNoText(reason):
            return problem("Endpoint sent no text", reason, .openEndpointSettings)
        }
    }

    /// Reasons Cotabby is quiet right here or right now while nothing is broken, in the evaluator's
    /// order except where noted.
    private static func localStatus(_ input: MenuBarStatusInput) -> MenuBarStatus? {
        if input.isPausedForLowPowerMode {
            return MenuBarStatus(
                tone: .resting,
                message: "Paused for Low Power Mode",
                action: .openBatterySettings
            )
        }
        // Before the per-app rule, unlike the evaluator: offering to turn Cotabby on in a terminal it
        // can never work in would be a button that leads nowhere.
        if input.isTerminalApp {
            return MenuBarStatus(tone: .resting, message: "Doesn't work in terminals")
        }
        if let app = input.disabledAppName {
            return MenuBarStatus(
                tone: .resting, message: "Off in \(app)",
                action: input.needsGhosttySetting ? .openGhosttySettings : .turnOnInApp
            )
        }
        if let host = input.disabledSiteHost {
            return MenuBarStatus(tone: .resting, message: "Off on \(host)", action: .turnOnOnSite)
        }
        if input.isDisabledIntegratedTerminal {
            return MenuBarStatus(
                tone: .resting,
                message: "Off in built-in terminals",
                action: .turnOnInIntegratedTerminals
            )
        }
        switch input.field {
        case .available:
            return nil
        case .password:
            return MenuBarStatus(tone: .resting, message: "Off in password fields")
        case .unsupported:
            return MenuBarStatus(tone: .resting, message: "Can't suggest here")
        }
    }
}
