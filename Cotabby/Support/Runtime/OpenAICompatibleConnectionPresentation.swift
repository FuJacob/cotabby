import Foundation

/// File overview:
/// The words and status an "Endpoint" connection shows, as pure values. Settings and onboarding
/// both put a provider, a privacy note, and a status line in front of the user; deriving them here
/// means the two surfaces cannot describe the same server differently, and every case is tested
/// without rendering a view. Neither type imports SwiftUI: views map `tone` to a color themselves.

/// The server suggestions are sent to. Built on demand by
/// `OpenAICompatibleEndpointConnector.serverInUse`; nil there means no typed text goes to any server.
nonisolated struct OpenAICompatibleServerInUse: Equatable, Sendable {
    let baseURLString: String
    let provider: OpenAICompatibleProvider
    /// False while another engine generates and only a power profile leads here. Plugging in or
    /// unplugging then starts sending text without another click, so notes must mention it, but must
    /// not say it is happening now.
    let receivesTextNow: Bool
}

/// Where typed text goes for the address on screen, said before the user presses Connect.
///
/// Read from the address's host scope rather than from the provider, so a "local" provider pointed
/// at another machine is described as one. That makes this note the disclosure the approval rule
/// (#921) relies on: the user sees the destination, then Connect is their consent. The address may be
/// one the user is only looking at while another server still receives their text, so the note must be
/// true for both: it never says "nothing leaves your device" while something does. Created on demand
/// by whichever view shows it; nothing owns it. Main-actor isolated (the module default) because it
/// reads `OpenAICompatibleProvider.profile`, which is.
struct OpenAICompatiblePrivacyNote: Equatable {
    let text: String
    /// True only when nothing leaves the Mac, now or after Connect. Views pick a lock or a globe.
    let isLocal: Bool

    init(baseURLString: String, provider: OpenAICompatibleProvider, serverInUse: OpenAICompatibleServerInUse?) {
        let shown = Self.configuration(baseURLString)
        let inUse = serverInUse.flatMap { Self.configuration($0.baseURLString) }
        let shownOrigin = shown.flatMap { OpenAICompatibleEndpointOrigin(url: $0.baseURL) }
        let isInUse = shownOrigin != nil && shownOrigin == inUse.flatMap { OpenAICompatibleEndpointOrigin(url: $0.baseURL) }

        // Named only when it is another server, and one off this Mac: that text is leaving the device
        // whatever the address on screen says.
        var stillReceiving: String?
        if let serverInUse, let inUse, !isInUse, inUse.hostScope != .loopback {
            let host = inUse.baseURL.host
            stillReceiving = serverInUse.provider == .custom
                ? host ?? "the current endpoint"
                : Self.destinationName(host: host, provider: serverInUse.provider)
        }

        isLocal = shown?.hostScope == .loopback && stillReceiving == nil
        let note: String
        switch shown?.hostScope {
        case .loopback:
            note = stillReceiving == nil
                ? "Runs on this Mac. Nothing you type leaves your device."
                : "Runs on this Mac, so nothing you type will leave your device once you connect."
        case .publicInternet:
            let destination = Self.destinationName(host: shown?.baseURL.host, provider: provider)
            note = isInUse && serverInUse?.receivesTextNow == true
                ? "What you type, and any context you've turned on, is sent to \(destination)."
                : "When you use this endpoint, what you type, and any context you've turned on, is sent to \(destination)."
        case .localNetwork:
            note = shown?.privacyWarning ?? ""
        case nil:
            note = "Enter an endpoint address to see where your text would go."
        }
        text = stillReceiving.map { server in
            serverInUse?.receivesTextNow == true
                ? "\(note) Until then, what you type still goes to \(server)."
                : "\(note) Until then, what you type goes to \(server) whenever a power profile switches to it."
        } ?? note
    }

    /// Model and route do not affect where a request goes, so placeholders keep this a pure question
    /// about the address.
    private static func configuration(_ baseURLString: String) -> OpenAICompatibleEndpointConfiguration? {
        try? OpenAICompatibleEndpointConfiguration(
            baseURLString: baseURLString,
            modelName: "",
            apiMode: .chatCompletions
        )
    }

    /// Who receives the text. The provider's name only when the address is the provider's own host: a
    /// provider pointed at another server must not be described as if the provider received it.
    private static func destinationName(host: String?, provider: OpenAICompatibleProvider) -> String {
        guard provider != .custom else { return "this endpoint" }
        let providerHost = provider.profile.defaultBaseURL.flatMap { URLComponents(string: $0)?.host }
        if let host, host.lowercased() != providerHost?.lowercased() { return host }
        return provider.profile.displayName
    }
}

/// The one status line beside Connect: a summary, an SF Symbol, a tone, and whether work is running.
///
/// Why it exists: the connection model publishes two separate facts, whether `GET /models` worked
/// (`state`) and whether a generation worked (`health`). Users care about the second, so once the
/// server is reachable, health wins. That precedence was easy to get subtly different in two views;
/// here it is one rule with one test.
///
/// It stays main-actor isolated (the module default) because its inputs, the connection state the
/// `@MainActor` connection model publishes, are; views build it during rendering on the main actor.
struct OpenAICompatibleConnectionStatus: Equatable {
    /// How the status should read at a glance. The view decides the color for each tone.
    enum Tone: Equatable {
        case neutral
        case success
        case warning
    }

    let summary: String
    let symbolName: String
    let tone: Tone
    /// Listing models or running the test request: views show a spinner and disable Connect.
    let isBusy: Bool

    init(state: OpenAICompatibleConnectionState, health: OpenAICompatibleEndpointHealth) {
        isBusy = state == .connecting || health == .testing

        if case .ready = state, let healthSummary = health.summary {
            summary = healthSummary
        } else {
            summary = state.summary
        }

        // Health only describes the server once it is reachable; before that, the phase decides.
        if case .ready = state {
            switch health {
            case .failing:
                symbolName = "exclamationmark.triangle.fill"
                tone = .warning
            case .working, .unknown, .testing:
                symbolName = "checkmark.circle.fill"
                tone = .success
            }
            return
        }
        switch state {
        case .idle, .connecting:
            symbolName = "circle.dashed"
            tone = .neutral
        case .failed:
            symbolName = "exclamationmark.triangle.fill"
            tone = .warning
        case .ready:
            // Handled above; kept so the switch stays exhaustive without a default.
            symbolName = "checkmark.circle.fill"
            tone = .success
        }
    }
}

nonisolated extension OpenAICompatibleEndpointHealth {
    /// Whether this model just wrote text. That settles what its name can only hint at, so it
    /// overrides `OpenAICompatibleModelGuidance.notTextGeneration`.
    func provesTextGeneration(by modelName: String) -> Bool {
        guard case .working(let model, _) = self else { return false }
        return model == modelName.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// One heading of provider tiles.
///
/// Custom gets a heading of its own: Cotabby cannot know where it runs, and listing it under Cloud
/// told users of a server on their own Mac or network that their text goes to the internet.
struct OpenAICompatibleProviderGroup: Equatable {
    let title: String
    let providers: [OpenAICompatibleProvider]

    static let all: [OpenAICompatibleProviderGroup] = [
        group("On this Mac", .thisMac), group("Cloud", .cloud), group("Other", .userDefined)
    ]

    private static func group(_ title: String, _ location: OpenAICompatibleProviderLocation) -> Self {
        Self(title: title, providers: OpenAICompatibleProvider.allCases.filter { $0.profile.location == location })
    }
}

/// The model menu's sections, grouped by `OpenAICompatibleProviderProfile.guidance`.
///
/// Before connecting there is no catalog, so the menu offers the provider's recommendations and a
/// new user can pick one. Once connected it lists what the server actually serves, drops models that
/// do not generate text, and sets aside models that cannot turn reasoning off, so the menu leads
/// with choices that work. Settings and onboarding both build their model menus from this value.
nonisolated struct OpenAICompatibleModelChoices: Equatable, Sendable {
    let recommended: [String]
    let others: [String]
    let reasoningOnly: [String]

    init(catalog: [String], profile: OpenAICompatibleProviderProfile) {
        guard !catalog.isEmpty else {
            recommended = profile.recommendedModels
            others = []
            reasoningOnly = []
            return
        }
        var recommended: [String] = []
        var others: [String] = []
        var reasoningOnly: [String] = []
        for model in catalog {
            switch profile.guidance(forModel: model) {
            case .recommended: recommended.append(model)
            case .unknown: others.append(model)
            case .cannotDisableReasoning: reasoningOnly.append(model)
            case .notTextGeneration: continue
            }
        }
        self.recommended = recommended
        self.others = others
        self.reasoningOnly = reasoningOnly
    }
}
