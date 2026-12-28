import Foundation

/// File overview:
/// Pure decisions behind the onboarding "Server or API" setup: which address a provider tile
/// connects to, which fields it asks for, when Connect may go ahead, when the shared connection
/// status describes what the user is looking at, and how the tier cards describe the engine.
///
/// Why its own type: onboarding shows the same provider tiles and Connect as Settings, but in a
/// smaller space and for a user who has never configured anything, so a few rules differ (no
/// Advanced section, no status before the user has asked for one). Keeping those rules here keeps
/// `WelcomeEndpointSetupView` a renderer and lets the tests pin down the approval rule from #921:
/// nothing in this file, and nothing the view does before Connect, sends a request. The namespace
/// has no state and no owner; callers use its static functions.
enum OnboardingEndpointSetupRules {
    /// The address a provider tile starts with. The saved provider keeps the saved address, so a
    /// returning user whose Ollama runs on another port is not silently moved back to the default;
    /// any other provider starts at its default, and Custom starts empty for the user to fill in.
    static func initialAddress(
        for provider: OpenAICompatibleProvider,
        savedProvider: OpenAICompatibleProvider,
        savedBaseURL: String
    ) -> String {
        if provider == savedProvider {
            return savedBaseURL
        }
        return provider.profile.defaultBaseURL ?? ""
    }

    /// Hosted services need a key; Custom may or may not, so it offers an optional one. Local
    /// servers rarely use keys, and Settings' Advanced section covers the few that do.
    static func showsAPIKeyField(for provider: OpenAICompatibleProvider) -> Bool {
        provider.profile.requiresAPIKey || provider == .custom
    }

    /// Only Custom asks for an address in onboarding: every other provider's address is a known
    /// default, shown as text and changeable later in Settings.
    static func showsAddressField(for provider: OpenAICompatibleProvider) -> Bool {
        provider == .custom
    }

    /// Why Connect cannot go ahead yet, or nil when it can. An empty address or a missing required
    /// key is caught here, before anything is approved or sent; a malformed address is reported by
    /// `SuggestionSettingsModel.connectOpenAICompatibleEndpoint`, which owns URL validation. A nil key
    /// could not be read from the Keychain; see `OpenAICompatibleProviderProfile.apiKeyProblem`.
    static func connectProblem(
        provider: OpenAICompatibleProvider,
        address: String,
        apiKey: String?
    ) -> String? {
        if address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Enter your server's address, then connect."
        }
        return provider.profile.apiKeyProblem(apiKey)
    }

    /// True while the tiles show something other than the saved endpoint: Connect has not yet
    /// committed the provider or address the user is looking at.
    static func hasUncommittedChanges(
        provider: OpenAICompatibleProvider,
        address: String,
        savedProvider: OpenAICompatibleProvider,
        savedBaseURL: String
    ) -> Bool {
        provider != savedProvider
            || address.trimmingCharacters(in: .whitespacesAndNewlines)
                != savedBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether the shared connection status describes what the user sees. It describes the saved
    /// server, so it is hidden while another provider is being looked at. Before the user presses
    /// Connect it is shown only once connected (a returning user's working server): otherwise the
    /// first thing a new user would read is the "press Connect to confirm" refusal the engine
    /// records for a server nobody approved yet.
    static func showsLiveStatus(
        hasUncommittedChanges: Bool,
        hasPressedConnect: Bool,
        state: OpenAICompatibleConnectionState
    ) -> Bool {
        guard !hasUncommittedChanges else { return false }
        if hasPressedConnect { return true }
        if case .ready = state { return true }
        return false
    }

    /// Whether the endpoint can serve suggestions well enough to leave the template step: the saved
    /// server listed its models and a model is chosen. A failing test request does not block, since
    /// the user may know better (a model still loading can time out once) and Settings can fix it.
    static func isEndpointReady(state: OpenAICompatibleConnectionState, modelName: String) -> Bool {
        guard case .ready = state else { return false }
        return !modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The engine line at the bottom of each tier card when "Server or API" is chosen.
    static func planLabel(
        provider: OpenAICompatibleProvider,
        modelName: String,
        isReady: Bool
    ) -> String {
        let model = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isReady, !model.isEmpty else {
            return "Server or API · connect a provider above"
        }
        return "\(provider.profile.displayName) · \(model)"
    }
}
