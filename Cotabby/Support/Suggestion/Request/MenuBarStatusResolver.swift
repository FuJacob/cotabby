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
            return MenuBarStatus(tone: .resting, lead: "Cotabby is off", primaryAction: .turnOn)
        }
        // An expired pause may linger until the settings model clears it, so check it against `now`.
        if let pause = input.pauseState?.activeState(at: now) {
            return MenuBarStatus(
                tone: .resting,
                lead: "Paused",
                completion: pauseCompletion(pause, now: now, calendar: calendar, locale: locale),
                primaryAction: .resume
            )
        }
        return accessibilityProblem(input)
            ?? engineStatus(input)
            ?? localStatus(input)
            ?? MenuBarStatus(tone: .working, lead: "Ready", completion: "when you are")
    }

    /// Finishes "Paused …". A clock time alone is only unambiguous today, so later times name the day.
    private static func pauseCompletion(
        _ pause: SuggestionPauseState,
        now: Date,
        calendar: Calendar,
        locale: Locale
    ) -> String {
        guard case let .until(end) = pause else { return "until you turn it back on" }

        func formatted(_ date: Date.FormatStyle.DateStyle, _ time: Date.FormatStyle.TimeStyle) -> String {
            end.formatted(Date.FormatStyle(
                date: date, time: time, locale: locale, calendar: calendar, timeZone: calendar.timeZone
            ))
        }

        if calendar.isDate(end, inSameDayAs: now) {
            return "until \(formatted(.omitted, .shortened))"
        }
        // Calendar arithmetic rather than adding 24 hours, which is wrong when the clocks change.
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
        if let tomorrow, calendar.isDate(end, inSameDayAs: tomorrow) {
            // "Pause Until Tomorrow" ends at the start of the day; a short pause can also cross midnight.
            return end == tomorrow ? "until tomorrow" : "until tomorrow at \(formatted(.omitted, .shortened))"
        }
        return "until \(formatted(.abbreviated, .shortened))"
    }

    private static func accessibilityProblem(_ input: MenuBarStatusInput) -> MenuBarStatus? {
        switch input.accessibility {
        case .granted:
            return nil
        case .missing:
            return MenuBarStatus(
                tone: .needsAttention,
                lead: "Cotabby needs permission",
                detail: "Turn on \(input.accessibilityPaneName) to get suggestions",
                primaryAction: .allowAccessibility
            )
        case .limitedToSomeApps:
            return MenuBarStatus(
                tone: .needsAttention,
                lead: "Cotabby only has access to some apps",
                primaryAction: .fixAccessibility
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
                lead: "Apple Intelligence isn't available",
                detail: reason,
                primaryAction: .chooseEngine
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
            return MenuBarStatus(tone: .needsAttention, lead: "No model yet", primaryAction: .getModel)
        }
        switch input.modelState {
        case let .failed(message):
            return MenuBarStatus(
                tone: .needsAttention,
                lead: "Couldn't load \(input.modelName ?? "your model")",
                detail: message,
                primaryAction: .retryModel
            )
        case .loading:
            return MenuBarStatus(tone: .resting, lead: "Loading", completion: "your model")
        case .idle, .ready:
            // An idle runtime loads its model on the next request, so it is not a problem.
            return nil
        }
    }

    private static func endpointStatus(_ endpoint: MenuBarStatusInput.Endpoint) -> MenuBarStatus? {
        let lead: String
        let detail: String
        switch endpoint {
        case .available:
            return nil
        case .connecting:
            return MenuBarStatus(tone: .resting, lead: "Connecting", completion: "to your endpoint")
        case let .notSetUp(message):
            return MenuBarStatus(
                tone: .needsAttention,
                lead: "Your endpoint isn't set up",
                detail: message,
                primaryAction: .setUpEndpoint
            )
        case let .unreachable(message):
            (lead, detail) = ("Can't reach your endpoint", message)
        case let .returnedError(message):
            (lead, detail) = ("Your endpoint returned an error", message)
        case let .refused(message):
            (lead, detail) = ("Your endpoint refused the request", message)
        case let .returnedNoText(message):
            (lead, detail) = ("Your endpoint sent back no text", message)
        case let .keyUnreadable(message):
            (lead, detail) = ("Can't read your API key", message)
        case let .pausedAfterRefusals(message):
            (lead, detail) = ("Your endpoint keeps refusing requests", message)
        }
        return MenuBarStatus(
            tone: .needsAttention,
            lead: lead,
            detail: detail,
            primaryAction: .retryEndpoint,
            secondaryAction: .openEndpointSettings
        )
    }

    /// Reasons Cotabby is quiet right here or right now while nothing is broken, in the evaluator's
    /// order except where noted.
    private static func localStatus(_ input: MenuBarStatusInput) -> MenuBarStatus? {
        if input.isPausedForLowPowerMode {
            return MenuBarStatus(
                tone: .resting,
                lead: "Paused",
                completion: "for Low Power Mode",
                primaryAction: .openBatterySettings
            )
        }
        // Before the per-app rule, unlike the evaluator: offering to turn Cotabby on in a terminal it
        // can never work in would be a button that leads nowhere.
        if input.isTerminalApp {
            return MenuBarStatus(tone: .resting, lead: "Doesn't work in terminals")
        }
        if let app = input.disabledAppName {
            return MenuBarStatus(tone: .resting, lead: "Off", completion: "in \(app)", primaryAction: .turnOnInApp)
        }
        if let host = input.disabledSiteHost {
            return MenuBarStatus(tone: .resting, lead: "Off", completion: "on \(host)", primaryAction: .turnOnOnSite)
        }
        if input.isDisabledIntegratedTerminal {
            return MenuBarStatus(
                tone: .resting,
                lead: "Off",
                completion: "in built-in terminals",
                primaryAction: .turnOnInIntegratedTerminals
            )
        }
        switch input.field {
        case .available:
            return nil
        case .password:
            return MenuBarStatus(tone: .resting, lead: "Off", completion: "in password fields")
        case .unsupported:
            return MenuBarStatus(tone: .resting, lead: "Can't suggest in this field")
        }
    }
}
