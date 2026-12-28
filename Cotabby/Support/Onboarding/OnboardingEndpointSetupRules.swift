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

    /// The address a tile shows when the user comes back to it: what they typed there earlier in
    /// this visit, so browsing another provider never throws away a half-entered Custom address, or
    /// else the tile's starting address.
    static func address(
        for provider: OpenAICompatibleProvider,
        drafts: [OpenAICompatibleProvider: String],
        savedProvider: OpenAICompatibleProvider,
        savedBaseURL: String
    ) -> String {
        drafts[provider] ?? initialAddress(for: provider, savedProvider: savedProvider, savedBaseURL: savedBaseURL)
    }

    /// The provider's default address when the tile shows another one, else nil. Onboarding shows a
    /// known provider's address as text, so this is the only way back to the default for a returning
    /// user whose saved Ollama or LM Studio address points at a port the server no longer uses.
    static func defaultAddressOffer(for provider: OpenAICompatibleProvider, address: String) -> String? {
        guard let defaultURL = provider.profile.defaultBaseURL,
              address.trimmingCharacters(in: .whitespacesAndNewlines) != defaultURL else {
            return nil
        }
        return defaultURL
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

    /// Whether Cotabby may already be talking to the saved server: the user approved it with an
    /// earlier Connect and the connection has done something since launch. A returning user's tier
    /// choice switches the engine on, and the engine then contacts that server on its own, so the
    /// view must not claim that nothing is sent. A server nobody approved never gets a request.
    static func savedServerInUse(savedServerIsApproved: Bool, state: OpenAICompatibleConnectionState) -> Bool {
        savedServerIsApproved && state != .idle
    }

    /// Whether the shared connection status describes what the user sees. It describes the saved
    /// server, so it is hidden while another provider is being looked at. Before the user presses
    /// Connect it is shown only while the saved server is in use (`savedServerInUse`): otherwise the
    /// first thing a new user would read is the "press Connect to confirm" refusal the engine
    /// records for a server nobody approved yet.
    static func showsLiveStatus(
        hasUncommittedChanges: Bool,
        hasPressedConnect: Bool,
        savedServerInUse: Bool
    ) -> Bool {
        guard !hasUncommittedChanges else { return false }
        return hasPressedConnect || savedServerInUse
    }

    /// What the status area says while it does not show the live connection. When the saved server
    /// is in use the text names it, so the user knows where their text goes until Connect.
    static func idleHint(
        provider: OpenAICompatibleProvider,
        savedProvider: OpenAICompatibleProvider,
        hasUncommittedChanges: Bool,
        savedServerInUse: Bool
    ) -> String {
        guard hasUncommittedChanges, savedServerInUse else {
            return "Cotabby sends nothing until you press Connect."
        }
        return "Press Connect to use \(provider.profile.displayName). " +
            "Until then Cotabby keeps using \(savedProvider.profile.displayName)."
    }

    /// Whether a model name can serve suggestions from this catalog: the server lists it and it
    /// generates text. A name left over from another server, or an embeddings model picked because
    /// nothing else was listed, is not one.
    static func isUsableModel(
        _ modelName: String,
        catalog: [String],
        profile: OpenAICompatibleProviderProfile
    ) -> Bool {
        let model = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, catalog.contains(model) else { return false }
        return profile.guidance(forModel: model) != .notTextGeneration
    }

    /// Whether the endpoint can serve suggestions well enough to leave the template step: the saved
    /// server listed its models and the chosen one is usable (`isUsableModel`). A failing test
    /// request does not block, since the user may know better (a model still loading can time out
    /// once) and Settings can fix it.
    static func isEndpointReady(
        state: OpenAICompatibleConnectionState,
        catalog: [String],
        modelName: String,
        profile: OpenAICompatibleProviderProfile
    ) -> Bool {
        guard case .ready = state else { return false }
        return isUsableModel(modelName, catalog: catalog, profile: profile)
    }

    /// Why a connected server is not ready yet, shown under the model row, or nil when it is ready.
    static func modelProblem(
        catalog: [String],
        modelName: String,
        profile: OpenAICompatibleProviderProfile
    ) -> String? {
        if isUsableModel(modelName, catalog: catalog, profile: profile) {
            return nil
        }
        if !catalog.contains(where: { profile.guidance(forModel: $0) != .notTextGeneration }) {
            return "This server lists no text models. Load one on the server, then press Connect again."
        }
        return "Choose a model to continue."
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
