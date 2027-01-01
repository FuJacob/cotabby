import Foundation

/// File overview:
/// Pure decisions behind the onboarding "Endpoint" setup: which address a provider tile
/// connects to (`OnboardingEndpointTarget` keeps the ones the user typed), which fields it asks for, when Connect may go ahead, when the shared connection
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
            return "Enter your endpoint's address, then connect."
        }
        return provider.profile.apiKeyProblem(apiKey, address: address)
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

    /// Whether the shared connection status says something about the saved server: the user approved it
    /// with an earlier Connect and the connection has done something since launch. A server nobody
    /// approved never gets a request, so its status is only the refusal the engine records.
    static func savedServerHasStatus(savedServerIsApproved: Bool, state: OpenAICompatibleConnectionState) -> Bool {
        savedServerIsApproved && state != .idle
    }

    /// Whether the shared connection status describes what the user sees. It describes the saved
    /// server, so it is hidden while another provider is being looked at. Before the user presses
    /// Connect it is shown only when it says something (`savedServerHasStatus`): otherwise the first
    /// thing a new user would read is the "press Connect to confirm" refusal the engine records for a
    /// server nobody approved yet.
    static func showsLiveStatus(
        hasUncommittedChanges: Bool,
        hasPressedConnect: Bool,
        savedServerHasStatus: Bool
    ) -> Bool {
        guard !hasUncommittedChanges else { return false }
        return hasPressedConnect || savedServerHasStatus
    }

    /// What the status area says while it does not show the live connection.
    ///
    /// Only a server nobody approved is certain to get nothing until Connect. An approved one starts
    /// receiving text as soon as a tier card switches the engine on, and may be answering a Connect
    /// right now, so for it the hint makes no such promise. `savedServerInUse` is stricter
    /// (`OpenAICompatibleServerInUse.receivesTextNow`): typed text goes to it now, not to another
    /// engine, so the hint can say which server Cotabby keeps using.
    static func idleHint(
        target: OnboardingEndpointTarget,
        savedProvider: OpenAICompatibleProvider,
        savedBaseURL: String,
        savedServerIsApproved: Bool,
        savedServerInUse: Bool
    ) -> String {
        guard savedServerIsApproved else { return "Cotabby sends nothing until you press Connect." }

        // The same provider at another address: its name would read "use Ollama … keeps using Ollama".
        let isSameProvider = target.provider == savedProvider
        let address = target.address.trimmingCharacters(in: .whitespacesAndNewlines)
        let next = isSameProvider && !address.isEmpty ? address : target.provider.profile.displayName
        let isChange = hasUncommittedChanges(
            provider: target.provider, address: address, savedProvider: savedProvider, savedBaseURL: savedBaseURL
        )
        guard isChange, savedServerInUse else { return "Press Connect to use \(next)." }
        let current = isSameProvider ? savedBaseURL : savedProvider.profile.displayName
        return "Press Connect to use \(next). Until then Cotabby keeps using \(current)."
    }

    /// Whether a model name can serve suggestions from this catalog. One that just wrote text can,
    /// whatever it is called (`provesTextGeneration`). Otherwise the server must list it and its name
    /// must not mark it as something else: a name left over from another server, or an embeddings
    /// model picked because nothing else was listed, is not usable.
    static func isUsableModel(
        _ modelName: String,
        catalog: [String],
        profile: OpenAICompatibleProviderProfile,
        health: OpenAICompatibleEndpointHealth
    ) -> Bool {
        if health.provesTextGeneration(by: modelName) { return true }
        let model = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, catalog.contains(model) else { return false }
        return profile.guidance(forModel: model) != .notTextGeneration
    }

    /// Whether the endpoint can serve suggestions well enough to leave the template step: the saved
    /// server listed its models and the chosen one is usable (`isUsableModel`). A failing test
    /// request does not block, since the user may know better (a model still loading can time out
    /// once) and Settings can fix it.
    ///
    /// Without a list, the chosen model having written text since the listing began is proof enough.
    static func isEndpointReady(
        state: OpenAICompatibleConnectionState,
        catalog: [String],
        modelName: String,
        profile: OpenAICompatibleProviderProfile,
        health: OpenAICompatibleEndpointHealth,
        hasWorkedSinceListing: Bool = false
    ) -> Bool {
        if hasWorkedSinceListing, health.provesTextGeneration(by: modelName) { return true }
        guard case .ready = state else { return false }
        return isUsableModel(modelName, catalog: catalog, profile: profile, health: health)
    }

    /// Why a connected server is not ready yet, shown under the model row, or nil when it is ready.
    static func modelProblem(
        catalog: [String],
        modelName: String,
        profile: OpenAICompatibleProviderProfile,
        health: OpenAICompatibleEndpointHealth
    ) -> String? {
        if isUsableModel(modelName, catalog: catalog, profile: profile, health: health) {
            return nil
        }
        if !catalog.contains(where: { profile.guidance(forModel: $0) != .notTextGeneration }) {
            return "This endpoint lists no text models. Load one on its server, then press Connect again."
        }
        return "Choose a model to continue."
    }

    /// The engine line at the bottom of each tier card when "Endpoint" is chosen.
    static func planLabel(
        provider: OpenAICompatibleProvider,
        modelName: String,
        isReady: Bool
    ) -> String {
        let model = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isReady, !model.isEmpty else {
            return "Endpoint · connect a provider above"
        }
        return "\(provider.profile.displayName) · \(model)"
    }
}

/// The provider tile being looked at and the address Connect would use for it.
///
/// Why its own type: switching tiles must bring back an address the user typed, but only that one. An
/// address that was merely shown is a copy of the saved one, and restoring the copy after Settings
/// changed the original would connect to the old server. Telling the two apart needs the address the
/// tile started from, which is only known here. `WelcomeEndpointSetupView` owns one as view state.
struct OnboardingEndpointTarget: Equatable {
    private(set) var provider: OpenAICompatibleProvider
    /// What the address field holds. The field binds to it, so any change here is the user's edit.
    var address: String
    private var startingAddress: String
    /// Edited addresses of the other tiles.
    private var edits: [OpenAICompatibleProvider: String] = [:]

    init(savedProvider: OpenAICompatibleProvider, savedBaseURL: String) {
        provider = savedProvider
        address = savedBaseURL
        startingAddress = savedBaseURL
    }

    private var isEdited: Bool {
        address.trimmingCharacters(in: .whitespacesAndNewlines)
            != startingAddress.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    mutating func select(
        _ newProvider: OpenAICompatibleProvider,
        savedProvider: OpenAICompatibleProvider,
        savedBaseURL: String
    ) {
        edits[provider] = isEdited ? address : nil
        provider = newProvider
        startingAddress = OnboardingEndpointSetupRules.initialAddress(
            for: newProvider, savedProvider: savedProvider, savedBaseURL: savedBaseURL
        )
        address = edits[newProvider] ?? startingAddress
    }

    /// The saved endpoint changed, here or in Settings: an address nobody edited follows it.
    mutating func savedEndpointChanged(savedProvider: OpenAICompatibleProvider, savedBaseURL: String) {
        let wasEdited = isEdited
        startingAddress = OnboardingEndpointSetupRules.initialAddress(
            for: provider, savedProvider: savedProvider, savedBaseURL: savedBaseURL
        )
        if !wasEdited { address = startingAddress }
    }

    /// Connect saved this address, so it is no longer an edit. Named explicitly because the user may
    /// already be on another tile.
    mutating func finishConnect(provider connected: OpenAICompatibleProvider, address saved: String) {
        if connected == provider {
            startingAddress = saved
        } else {
            edits[connected] = nil
        }
    }
}
