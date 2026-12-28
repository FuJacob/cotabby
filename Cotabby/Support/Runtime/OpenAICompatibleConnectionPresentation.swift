import Foundation

/// File overview:
/// The words and status a "Server or API" connection shows, as pure values. Settings and onboarding
/// both put a provider, a privacy note, and a status line in front of the user; deriving them here
/// means the two surfaces cannot describe the same server differently, and every case is tested
/// without rendering a view. Neither type imports SwiftUI: views map `tone` to a color themselves.

/// Where typed text goes for the address Connect would use, said before the user presses it.
///
/// Read from the address's host scope rather than from the provider, so a "local" provider pointed
/// at another machine is described as one. That makes this note the disclosure the approval rule
/// (#921) relies on: the user sees the destination, then Connect is their consent. Created on demand
/// by whichever view shows it; nothing owns it. Main-actor isolated (the module default) because it
/// reads `OpenAICompatibleProvider.profile`, which is.
struct OpenAICompatiblePrivacyNote: Equatable {
    let text: String
    /// True only for a loopback server, where nothing leaves the Mac. Views pick a lock or a globe.
    let isLocal: Bool

    init(baseURLString: String, provider: OpenAICompatibleProvider) {
        // Model and route do not affect where the request goes, so placeholders keep this a pure
        // question about the address.
        let configuration = try? OpenAICompatibleEndpointConfiguration(
            baseURLString: baseURLString,
            modelName: "",
            apiMode: .chatCompletions
        )
        isLocal = configuration?.hostScope == .loopback
        switch configuration?.hostScope {
        case .loopback:
            text = "Runs on this Mac. Nothing you type leaves your device."
        case .publicInternet:
            let destination = Self.destinationName(host: configuration?.baseURL.host, provider: provider)
            text = "What you type, and any context you've turned on, is sent to \(destination)."
        case .localNetwork:
            text = configuration?.privacyWarning ?? ""
        case nil:
            text = "Enter a server address to see where your text would go."
        }
    }

    /// Who receives the text. The provider's name only when the address is the provider's own host: a
    /// provider pointed at another server must not be described as if the provider received it.
    private static func destinationName(host: String?, provider: OpenAICompatibleProvider) -> String {
        guard provider != .custom else { return "this server" }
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
