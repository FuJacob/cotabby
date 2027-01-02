import Foundation

/// File overview:
/// Pure decisions behind setup's "Endpoint" page: which providers are asked for a key, whether the connected
/// server and the chosen model can write suggestions, which is what Continue waits for, and what to say when
/// they cannot.
///
/// The namespace has no state and no owner; `SetupEndpointPage` calls its static functions with the shared
/// connection's state. Nothing in here sends a request.
enum OnboardingEndpointSetupRules {
    /// Hosted services need a key; Custom may or may not, so it offers an optional one. Local servers rarely
    /// use keys, and Settings covers the few that do.
    static func showsAPIKeyField(for provider: OpenAICompatibleProvider) -> Bool {
        provider.profile.requiresAPIKey || provider == .custom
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

    /// Whether the endpoint can serve suggestions well enough to leave the page: the saved
    /// server listed its models and the chosen one is usable (`isUsableModel`). A failing test
    /// request does not block, since the user may know better (a model still loading can time out
    /// once) and Settings can fix it.
    ///
    /// Without a list, or while it is asked for again, the chosen model being known to write text all the same
    /// is proof enough.
    static func isEndpointReady(
        state: OpenAICompatibleConnectionState,
        catalog: [String],
        modelName: String,
        profile: OpenAICompatibleProviderProfile,
        health: OpenAICompatibleEndpointHealth,
        worksWithoutList: Bool = false
    ) -> Bool {
        if worksWithoutList, health.provesTextGeneration(by: modelName) { return true }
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
}
