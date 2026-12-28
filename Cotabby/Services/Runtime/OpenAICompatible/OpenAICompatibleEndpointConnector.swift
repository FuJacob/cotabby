import Foundation

/// File overview:
/// The Connect sequence for the "Server or API" engine, shared by the Settings pane and onboarding.
///
/// Why it exists as its own type: Connect is the one action that decides which server receives the
/// user's text and which key goes with it (the approval rule from #921), and it has to happen in a
/// fixed order: save the key for exactly that server, approve it and commit the address with its
/// provider (`SuggestionSettingsModel.connectOpenAICompatibleEndpoint`), list the models, choose one
/// with the provider's guidance, then send a test generation. Two views running their own copy of that
/// order would drift (one sending another server's key, one choosing a model without the profile).
/// One type keeps the order in one place.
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

    /// The server that receives typed text right now: the approved one, and only while this engine is
    /// the one generating. Onboarding can approve a server before the user switches to the engine.
    var serverInUse: OpenAICompatibleServerInUse? {
        guard settings.selectedEngine == .openAICompatible,
              (try? settings.openAICompatibleApprovedConfiguration) != nil else { return nil }
        return OpenAICompatibleServerInUse(
            baseURLString: settings.openAICompatibleBaseURL,
            provider: settings.openAICompatibleProvider
        )
    }

    /// Connects to `baseURLString` as `provider`, the user's explicit confirmation. `typedAPIKey` is nil
    /// when the user typed nothing, and the key saved for this very server is used; "" removes it.
    ///
    /// `choice` holds the model and format the user picked for this server. They are saved only once the
    /// switch succeeded, so a refused address never changes what the previous server is asked for.
    ///
    /// `onCommitted` runs right after the key, address, and provider are saved and before any request,
    /// so a caller can drop its drafts at the moment they stop being drafts. Only the steps before that
    /// throw: the endpoint in use is then still the previous one, so its status is left alone and the
    /// caller shows the error beside its own fields. What the server answers is on the connection.
    /// Callers check `OpenAICompatibleProviderProfile.apiKeyProblem` first, so a hosted service is
    /// never sent a request without a key.
    func connect(
        baseURLString: String,
        provider: OpenAICompatibleProvider,
        typedAPIKey: String?,
        choice: OpenAICompatibleConnectChoice = .automatic,
        onCommitted: () -> Void = {}
    ) async throws {
        let previousProvider = settings.openAICompatibleProvider
        let committed = try settings.connectOpenAICompatibleEndpoint(
            baseURLString: baseURLString,
            provider: provider,
            typedAPIKey: typedAPIKey
        )
        // Listing models ignores both; the test below re-reads the settings, so it uses them.
        settings.setOpenAICompatibleAPIMode(choice.apiMode ?? provider.profile.automaticAPIMode(
            saved: settings.openAICompatibleAPIMode,
            savedProvider: previousProvider,
            address: baseURLString
        ))
        if let modelName = choice.modelName { settings.setOpenAICompatibleModelName(modelName) }
        onCommitted()
        // Connecting again to the same server and key changes no setting, yet must still lift a pause,
        // even when listing models fails and the test below is skipped.
        connection.resetHealth()
        // False also when a newer Connect took over: that one picks the model and runs its own test.
        guard await connection.refresh(
            configuration: committed.configuration,
            apiKey: committed.apiKey,
            isConnect: true
        ) else { return }
        if choice.modelName == nil { adoptPreferredModel() }
        await runTest()
    }

    /// Lists models from the server the user already approved, without approving anything new.
    /// Used when a view appears; an unapproved server gets no request, and the recorded failure
    /// tells the user to press Connect instead. The user did not ask for this, so it only fills in a
    /// missing model: one the server does not list may still be one they typed and use.
    func refreshApproved() async {
        do {
            let configuration = try settings.openAICompatibleApprovedConfiguration
            let apiKey = try settings.openAICompatibleAPIKey()
            if await connection.refresh(configuration: configuration, apiKey: apiKey), configuration.modelName.isEmpty {
                adoptPreferredModel()
            }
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
        // Evaluated inside `runTest`, which reports a key that cannot be read as that failure.
        await connection.runTest(configuration: configuration, apiKey: try settings.openAICompatibleAPIKey())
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
