import Foundation

/// File overview:
/// The Connect sequence for the "Endpoint" engine, shared by the Settings pane and onboarding.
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

    /// The server that receives typed text, now or once a power profile switches to it: the approved
    /// one, by the same rule that decides whether an upgrade keeps it. Power switching sets
    /// `selectedEngine` when it applies a profile, so that alone says who receives text now. Onboarding
    /// can approve a server before any engine choice uses it.
    var serverInUse: OpenAICompatibleServerInUse? {
        guard OpenAICompatibleOriginApprovalPolicy.endpointInUse(
            selectedEngine: settings.selectedEngine,
            isPowerBasedModelSwitchingEnabled: settings.isPowerBasedModelSwitchingEnabled,
            batteryEngine: settings.batteryEngine,
            pluggedInEngine: settings.pluggedInEngine
        ), (try? settings.openAICompatibleApprovedConfiguration) != nil else { return nil }
        return OpenAICompatibleServerInUse(
            baseURLString: settings.openAICompatibleBaseURL,
            provider: settings.openAICompatibleProvider,
            receivesTextNow: settings.selectedEngine == .openAICompatible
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
        let previousServer = settings.openAICompatibleServerOwner
        let committed = try settings.connectOpenAICompatibleEndpoint(
            baseURLString: baseURLString,
            provider: provider,
            typedAPIKey: typedAPIKey
        )
        // Everything from here to the first request runs without suspending, so nothing can see the new
        // server with the old one's model. Listing models ignores model and format; the test below
        // re-reads the settings, so it uses them.
        let changesServer = settings.openAICompatibleServerOwner != previousServer
        if changesServer { settings.forgetOpenAICompatibleModelNames() }
        settings.setOpenAICompatibleAPIMode(choice.apiMode ?? provider.profile.automaticAPIMode(
            saved: settings.openAICompatibleAPIMode,
            changesServer: changesServer,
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
        adoptPreferredModel()
        await runTest()
    }

    /// Lists models from the server the user already approved, without approving anything new.
    /// Used when a view appears; an unapproved server gets no request, and the recorded failure
    /// tells the user to press Connect instead.
    ///
    /// `justRead` supplies the approved server's key when the caller has just read it.
    func refreshApproved(justRead: JustReadAPIKey? = nil) async {
        do {
            if try await listApprovedModels(justRead: justRead).isListed { adoptPreferredModel() }
        } catch {
            connection.setFailure(error)
        }
    }

    /// Returns the key it read, so a caller that needs it again does not read it twice: macOS can ask
    /// the user about every read. Throws only before any request is sent.
    private func listApprovedModels(
        justRead: JustReadAPIKey? = nil
    ) async throws -> (apiKey: String?, isListed: Bool) {
        let configuration = try settings.openAICompatibleApprovedConfiguration
        // A request starts a moment after its key was read, and another server may be the approved one by then.
        let isForThisServer = justRead?.owner == settings.openAICompatibleServerOwner
        let apiKey = if let justRead, isForThisServer { justRead.key } else { try settings.openAICompatibleAPIKey() }
        return (apiKey, await connection.refresh(configuration: configuration, apiKey: apiKey))
    }

    /// "Retry" for the approved server: lists its models, then sends the test generation.
    ///
    /// Unlike Connect, the test also runs when models could not be listed. Some servers never list them,
    /// or take too long to, and still write suggestions with a model typed by hand.
    ///
    /// `justRead` is as in `refreshApproved`.
    func retry(justRead: JustReadAPIKey? = nil) async {
        // Cotabby stops asking after repeated refusals; forgetting them is what lets this try again.
        connection.resetHealth()
        let generation = connection.healthGeneration
        let listed: (apiKey: String?, isListed: Bool)
        do {
            listed = try await listApprovedModels(justRead: justRead)
        } catch {
            connection.setFailure(error)
            return
        }
        let health = connection.health
        // A suggestion was just refused the key. The test would reuse the key read above and report
        // "working", while the next suggestion has to read the Keychain and is refused again. Filling in a
        // missing model would hide the refusal too, so that waits until the key can be read.
        if health.failure?.kind == .keyUnreadable { return }
        // Read before a missing model is filled in, which starts a new generation without the user changing
        // anything.
        let isSameChoice = connection.healthGeneration == generation
        if listed.isListed { adoptPreferredModel() }
        // The server, key, model or format changed meanwhile, or another test began. This retry was for
        // the old choice and must not disturb what is known about the new one.
        guard isSameChoice else { return }
        // A real suggestion arrived while the models were listed. That is better proof than the tiny
        // test, which a reasoning model can fail by spending its few tokens thinking.
        if case .working = health { return }
        guard let configuration = try? settings.openAICompatibleApprovedConfiguration,
              !configuration.modelName.isEmpty else { return }
        // Still the right key: changing it would have started a new health generation.
        await connection.runTest(configuration: configuration, apiKey: listed.apiKey)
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

    /// Fills in a missing model: the connected provider's recommended one, then a plausible one
    /// (`OpenAICompatibleModelSelectionResolver`). A saved name is always the user's for this server
    /// (`forgetOpenAICompatibleModelNames`) and is never replaced, listed or not. It reads the setting as
    /// it is now, because the user can type a model while the listing is still running. Without the profile a
    /// fresh OpenAI connection would choose whatever sorts first, often an embedding model.
    func adoptPreferredModel() {
        guard settings.openAICompatibleModelName.isEmpty else { return }
        if let preferredModel = OpenAICompatibleModelSelectionResolver.preferredSelection(
            currentSelection: settings.openAICompatibleModelName,
            discoveredModels: connection.models,
            profile: settings.openAICompatibleProvider.profile
        ) {
            settings.setOpenAICompatibleModelName(preferredModel)
        }
    }
}

/// A key Settings has just read, with the server it was saved for. macOS can ask the user about every read,
/// so the next request uses this one, but only while that server is still the approved one.
struct JustReadAPIKey {
    let owner: OpenAICompatibleAPIKeyOwner
    /// Nil when the server has no saved key.
    let key: String?
}
