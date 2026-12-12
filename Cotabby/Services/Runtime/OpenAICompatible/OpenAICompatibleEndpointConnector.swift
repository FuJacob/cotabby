import Foundation

/// File overview:
/// The Connect sequence for the "Server or API" engine, shared by the Settings pane and onboarding.
///
/// Why it exists as its own type: Connect is the one action that decides which server receives the
/// user's text and which key goes with it (the approval rule from #921), and it has to happen in a
/// fixed order: approve the server and commit the address with its provider, save the key under that
/// provider, list the models, choose one with the provider's guidance, then send a test generation.
/// Two views running their own copy of that order would drift (one saving the key before approving,
/// one choosing a model without the profile). One type keeps the order in one place.
///
/// Ownership: a lightweight value created on demand by a view from the two long-lived objects
/// `CotabbyAppEnvironment` builds, `SuggestionSettingsModel` (saved provider, address, model, keys)
/// and `OpenAICompatibleConnectionModel` (catalog and health). It holds no state of its own, so
/// creating one per call is free and two views can never disagree about a connector's state.
///
/// `@MainActor` (the module default, spelled out because it matters here): both collaborators are
/// main-actor observable objects whose published changes drive SwiftUI. The awaited network calls
/// suspend instead of blocking, so the main actor stays free while the server answers.
@MainActor
struct OpenAICompatibleEndpointConnector {
    let settings: SuggestionSettingsModel
    let connection: OpenAICompatibleConnectionModel

    /// Connects to `baseURLString` as `provider` with `apiKey`, the user's explicit confirmation.
    ///
    /// `onCommitted` runs right after the address and provider are saved and before any request,
    /// so a caller can drop its drafts at the moment they stop being drafts. A failure is recorded
    /// on the connection (so the status line explains it) and rethrown for the caller's own copy.
    /// Callers check `OpenAICompatibleProviderProfile.apiKeyProblem` first, so a hosted service is
    /// never sent a request without a key.
    func connect(
        baseURLString: String,
        provider: OpenAICompatibleProvider,
        apiKey: String,
        onCommitted: () -> Void = {}
    ) async throws {
        do {
            // Approval first: it validates the address and writes the Keychain record, so a bad
            // address leaves the previous approval, address, provider, and key untouched.
            let configuration = try settings.approveOpenAICompatibleEndpoint(
                baseURLString: baseURLString,
                provider: provider
            )
            onCommitted()
            try settings.saveOpenAICompatibleAPIKey(apiKey, for: provider)
            await connection.refresh(configuration: configuration, apiKey: apiKey)
            adoptPreferredModel()
            await runTest()
        } catch {
            connection.setFailure(error.localizedDescription)
            throw error
        }
    }

    /// Lists models from the server the user already approved, without approving anything new.
    /// Used when a view appears; an unapproved server gets no request, and the recorded failure
    /// tells the user to press Connect instead.
    func refreshApproved() async {
        do {
            let configuration = try settings.openAICompatibleApprovedConfiguration
            let apiKey = try settings.openAICompatibleAPIKey()
            await connection.refresh(configuration: configuration, apiKey: apiKey)
            adoptPreferredModel()
        } catch {
            connection.setFailure(error.localizedDescription)
        }
    }

    /// One tiny generation, so the status says whether suggestions work rather than only whether
    /// the server listed models. Skipped when listing failed: that error is the one to read first.
    /// It re-reads the approved configuration so the test uses the model `adoptPreferredModel` chose.
    func runTest() async {
        guard case .ready = connection.state,
              let configuration = try? settings.openAICompatibleApprovedConfiguration else {
            return
        }
        let apiKey = try? settings.openAICompatibleAPIKey()
        await connection.runTest(configuration: configuration, apiKey: apiKey)
    }

    /// Keeps a model that is still served, otherwise picks the connected provider's recommended
    /// model, then a plausible one (`OpenAICompatibleModelSelectionResolver`). Without the profile a
    /// fresh OpenAI connection would choose whatever sorts first, often an embedding model.
    func adoptPreferredModel() {
        if let preferredModel = OpenAICompatibleModelSelectionResolver.preferredSelection(
            currentSelection: settings.openAICompatibleModelName,
            discoveredModels: connection.models,
            profile: settings.openAICompatibleProvider.profile
        ), preferredModel != settings.openAICompatibleModelName {
            settings.setOpenAICompatibleModelName(preferredModel)
        }
    }
}
