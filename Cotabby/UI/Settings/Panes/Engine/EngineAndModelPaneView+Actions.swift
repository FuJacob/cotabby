import SwiftUI

/// Shared callout, bindings, and user actions for the unified engine pane.
/// These members are internal because Swift extensions in separate files cannot share lexical `private` access;
/// the owning view itself remains module-internal.
extension EngineAndModelPaneView {
// MARK: - Callout

    /// Surface the engine's failure mode at the top of the pane so it sits next to the controls
    /// that fix it. Only the selected engine surfaces a warning; the inactive engine's status is
    /// informational and doesn't warrant alarming the user.
    var callout: SettingsPaneCallout? {
        switch suggestionSettings.selectedEngine {
        case .appleIntelligence:
            guard !foundationModelAvailabilityService.isAvailable else { return nil }
            return SettingsPaneCallout(
                tone: .warning,
                message: foundationModelAvailabilityService.userVisibleMessage
            )
        case .llamaOpenSource:
            guard case .failed(let detail) = runtimeModel.state else { return nil }
            return SettingsPaneCallout(tone: .warning, message: detail)
        case .openAICompatible:
            // Reports an unapproved server too, so the pane says why nothing is being sent instead of
            // failing silently.
            // Connection and suggestion failures are on the Connection status line, beside the
            // button that retries them; repeating them here put the same sentence on screen twice.
            guard let configurationError = suggestionSettings.openAICompatibleConfigurationError else {
                return nil
            }
            return SettingsPaneCallout(tone: .warning, message: configurationError)
        }
    }

    // MARK: - Bindings & actions

    var selectedEngineBinding: Binding<SuggestionEngineKind> {
        Binding(
            get: { suggestionSettings.selectedEngine },
            set: { engine in
                // Second line of defense behind the disabled menu item: never persist an engine the
                // Mac cannot run, even if a future picker style ignores `selectionDisabled`.
                guard isEngineSelectable(engine) else { return }
                suggestionSettings.selectEngine(engine)
            }
        )
    }

    func isEngineSelectable(_ engine: SuggestionEngineKind) -> Bool {
        SuggestionEngineSelectionPolicy.isSelectable(
            engine,
            foundationModelAvailable: foundationModelAvailabilityService.isAvailable
        )
    }

    var selectedModelBinding: Binding<String> {
        Binding(
            get: {
                runtimeModel.selectedModelFilename
                    ?? runtimeModel.availableModels.first?.filename
                    ?? ""
            },
            set: { filename in
                Task { await runtimeModel.selectModel(filename) }
            }
        )
    }

    /// What the Server URL field shows: the uncommitted draft while there is one, else the saved
    /// address. Keeping the draft in view state means a half-typed or newly pasted address never
    /// receives a request, and the API key never follows an edit until the user presses Connect.
    var endpointBaseURLText: String {
        endpointBaseURLDraft ?? suggestionSettings.openAICompatibleBaseURL
    }

    var endpointProvider: OpenAICompatibleProvider {
        endpointProviderDraft ?? suggestionSettings.openAICompatibleProvider
    }

    var endpointProfile: OpenAICompatibleProviderProfile { endpointProvider.profile }

    var endpointHasUncommittedChanges: Bool {
        endpointBaseURLDraft != nil || endpointProviderDraft != nil
    }

    /// Where typed text goes for the address Connect would use. Read from the address's host scope
    /// rather than the provider, so a local provider pointed at another machine is described as one.
    var endpointPrivacyText: String {
        let configuration = try? OpenAICompatibleEndpointConfiguration(
            baseURLString: endpointBaseURLText,
            modelName: suggestionSettings.openAICompatibleModelName,
            apiMode: suggestionSettings.openAICompatibleAPIMode
        )
        switch configuration?.hostScope {
        case .loopback:
            return "Runs on this Mac. Nothing you type leaves your device."
        case .publicInternet:
            return "What you type, and any context you've turned on, is sent to \(endpointDestinationName)."
        case .localNetwork:
            return configuration?.privacyWarning ?? ""
        case nil:
            return "Enter a server address to see where your text would go."
        }
    }

    /// Who receives the text. The provider's name only when the address is the provider's own host: a
    /// provider pointed at another server must not be described as if the provider received it.
    private var endpointDestinationName: String {
        guard endpointProvider != .custom else { return "this server" }
        let host = URLComponents(string: endpointBaseURLText.trimmingCharacters(in: .whitespacesAndNewlines))?.host
        let providerHost = endpointProfile.defaultBaseURL.flatMap { URLComponents(string: $0)?.host }
        if let host, host.lowercased() != providerHost?.lowercased() { return host }
        return endpointProfile.displayName
    }

    var endpointPrivacyIsLocal: Bool {
        (try? OpenAICompatibleEndpointConfiguration(
            baseURLString: endpointBaseURLText,
            modelName: "",
            apiMode: .chatCompletions
        ))?.hostScope == .loopback
    }

    /// Once connected and unchanged, the main action re-runs the check instead of reconnecting.
    var endpointShowsTestAgain: Bool {
        guard !endpointHasUncommittedChanges, case .ready = openAICompatibleConnectionModel.state else {
            return false
        }
        return true
    }

    var endpointIsBusy: Bool {
        openAICompatibleConnectionModel.state == .connecting || openAICompatibleConnectionModel.health == .testing
    }

    var endpointAPIKeyPrompt: String {
        endpointProvider == .openAI ? "sk-…" : "Paste API key"
    }

    /// The connected server's models, or none while another provider or address is being drafted: the
    /// catalog says nothing about a server that has not been asked yet.
    private var endpointCatalog: [OpenAICompatibleModelOption] {
        endpointHasUncommittedChanges ? [] : openAICompatibleConnectionModel.models
    }

    var endpointShowsManualModelField: Bool {
        endpointEntersModelManually
            || endpointCatalog.isEmpty
            || !endpointCatalog.contains { $0.id == suggestionSettings.openAICompatibleModelName }
                && !suggestionSettings.openAICompatibleModelName.isEmpty
                && !endpointProfile.recommendedModels.contains(suggestionSettings.openAICompatibleModelName)
    }

    /// The model menu's sections. Before connecting it offers the provider's recommendations so a
    /// new user can pick one; once connected it lists what the server actually serves, hides models
    /// that do not generate text, and sets aside models that cannot turn reasoning off.
    var endpointModelChoices: EndpointModelChoices {
        let profile = endpointProfile
        let catalog = endpointCatalog.map(\.id)
        guard !catalog.isEmpty else {
            return EndpointModelChoices(recommended: profile.recommendedModels, others: [], reasoningOnly: [])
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
        return EndpointModelChoices(recommended: recommended, others: others, reasoningOnly: reasoningOnly)
    }

    var endpointModelGuidanceText: (text: String, isWarning: Bool)? {
        let model = suggestionSettings.openAICompatibleModelName
        guard !model.isEmpty else { return nil }
        switch endpointProfile.guidance(forModel: model) {
        case .recommended:
            return ("Fast, with reasoning turned off. A good fit for autocomplete.", false)
        case .cannotDisableReasoning:
            return (
                "\(endpointProfile.displayName) documents that this model can't turn off reasoning, so it " +
                    "spends the suggestion budget thinking and shows nothing. Choose a recommended model.",
                true
            )
        case .notTextGeneration:
            return ("This model doesn't generate text. Choose a chat model.", true)
        case .unknown:
            return nil
        }
    }

    /// Search can land on a control inside the closed Advanced group, which would otherwise scroll to
    /// nothing. The scaffold repeats its scroll after layout, so opening here is early enough.
    func openAdvancedIfNeeded(for item: SettingsItem?) {
        switch item {
        case .endpointAPIMode, .endpointExtraParameters:
            endpointShowsAdvanced = true
        case .endpointBaseURL where endpointProvider != .custom:
            endpointShowsAdvanced = true
        case .endpointAPIKey where !endpointShowsAPIKeyInConnection:
            endpointShowsAdvanced = true
        default:
            break
        }
    }

    /// Whether the key belongs beside Connect or, being optional for a local server, under Advanced.
    var endpointShowsAPIKeyInConnection: Bool {
        endpointProfile.requiresAPIKey || endpointProvider == .custom
    }

    var endpointAPIFormatIsUnsupported: Bool {
        suggestionSettings.openAICompatibleAPIMode == .completions && !endpointProfile.supportsTextCompletions
    }

    var endpointAPIFormatCaption: String {
        if endpointAPIFormatIsUnsupported {
            return "\(endpointProfile.displayName)'s current models don't support text completions. Use Chat."
        }
        return "Chat works with almost every model. Text completions is for base models on your own server."
    }

    var endpointBaseURLBinding: Binding<String> {
        Binding(
            get: { endpointBaseURLText },
            set: { value in
                endpointBaseURLDraft = value == suggestionSettings.openAICompatibleBaseURL ? nil : value
                endpointAPIKeyDrafts.discardUnaddressedEdits()
                loadEndpointAPIKey()
            }
        )
    }

    /// The server in the address field, which is the one whose key the key field shows and Connect
    /// saves and sends.
    var endpointFieldOwner: OpenAICompatibleAPIKeyOwner {
        SuggestionSettingsModel.apiKeyOwner(provider: endpointProvider, baseURLString: endpointBaseURLText)
    }

    var endpointAPIKeyBinding: Binding<String> {
        Binding(
            get: { endpointAPIKeyDrafts.text(for: endpointFieldOwner) },
            set: { endpointAPIKeyDrafts.type($0, for: endpointFieldOwner) }
        )
    }

    /// Compact feedback stays beside the connection action instead of repeating the URL in a second
    /// card. This view has no independent lifetime; the endpoint connection model drives every state.
    var endpointConnectionStatus: some View {
        HStack(spacing: 6) {
            Group {
                if openAICompatibleConnectionModel.state == .connecting
                    || openAICompatibleConnectionModel.health == .testing {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: endpointConnectionSymbol)
                        .foregroundStyle(endpointConnectionColor)
                }
            }
            .frame(width: 14)

            Text(endpointStatusSummary)
                .font(.caption.weight(.medium))
                .foregroundStyle(endpointConnectionColor)
                .lineLimit(2)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Server status")
        .accessibilityValue("\(endpointStatusSummary), \(endpointDisplayURL)")
    }

    /// Whether suggestions work wins over whether models listed, once anything is known about it.
    var endpointStatusSummary: String {
        if case .ready = openAICompatibleConnectionModel.state,
           let health = openAICompatibleConnectionModel.health.summary {
            return health
        }
        return openAICompatibleConnectionModel.state.summary
    }

    var endpointConnectionSymbol: String {
        if case .ready = openAICompatibleConnectionModel.state {
            switch openAICompatibleConnectionModel.health {
            case .failing: return "exclamationmark.triangle.fill"
            case .working: return "checkmark.circle.fill"
            case .unknown, .testing: break
            }
        }
        switch openAICompatibleConnectionModel.state {
        case .idle: return "circle.dashed"
        case .connecting: return "circle.dashed"
        case .ready: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    var endpointConnectionColor: Color {
        if case .ready = openAICompatibleConnectionModel.state,
           openAICompatibleConnectionModel.health.failure != nil {
            return .orange
        }
        switch openAICompatibleConnectionModel.state {
        case .idle, .connecting: return .secondary
        case .ready: return .green
        case .failed: return .orange
        }
    }

    var endpointDisplayURL: String {
        if let configuration = try? suggestionSettings.openAICompatibleConfiguration {
            return configuration.baseURL.absoluteString
        }
        let enteredURL = suggestionSettings.openAICompatibleBaseURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return enteredURL.isEmpty ? "No endpoint configured" : enteredURL
    }

    var pendingDeletionAlertBinding: Binding<Bool> {
        Binding(
            get: { pendingDeletionModel != nil },
            set: { isPresented in
                if !isPresented {
                    pendingDeletionModel = nil
                }
            }
        )
    }

    func deleteModel(_ model: RuntimeModelOption) {
        modelDownloadManager.deleteModel(filename: model.filename)
        runtimeModel.refreshAvailableModels()
        pendingDeletionModel = nil
    }

    func refreshModels() {
        modelDownloadManager.refreshModelStates()
        runtimeModel.refreshAvailableModels()
    }

    /// Shows the key saved for the server in the field. Runs on every address edit, so it reads the
    /// Keychain only the first time each provider comes up.
    func loadEndpointAPIKey() {
        let owner = endpointFieldOwner
        guard endpointAPIKeyDrafts.needsSavedKey(for: owner.provider) else { return }
        do {
            endpointAPIKeyDrafts.setSavedKey(
                try suggestionSettings.savedOpenAICompatibleAPIKey(for: owner.provider),
                for: owner.provider
            )
        } catch {
            endpointAPIKeyDrafts.setError(error.localizedDescription, for: owner)
        }
    }

    func clearEndpointAPIKey() {
        let owner = endpointFieldOwner
        do {
            try suggestionSettings.saveOpenAICompatibleAPIKey(nil, for: owner)
            endpointAPIKeyDrafts.finishEdit(for: owner)
            loadEndpointAPIKey()
            // Removing the connected server's key drops its catalog and health. The server is still
            // the approved one and may need no key, so ask it again instead of reading "Not connected".
            if openAICompatibleConnectionModel.state == .idle,
               (try? suggestionSettings.openAICompatibleApprovedConfiguration) != nil {
                refreshApprovedEndpointModels()
            }
        } catch {
            endpointAPIKeyDrafts.setError(error.localizedDescription, for: owner)
        }
    }

    /// Connect (button or Return) is the only action that changes which server receives text and
    /// which key goes with it. It saves the key typed for that server, approves the server in the
    /// Keychain, commits the address and provider together, and only then sends the first request, with
    /// that server's key and never the one shown for another server: list models, choose one, and send
    /// a test generation. Pressing it is the user's confirmation, including for a plain-HTTP LAN server
    /// whose warning says the key is unencrypted.
    func connectEndpoint() {
        let baseURL = endpointBaseURLText
        let owner = endpointFieldOwner
        let profile = endpointProfile
        // Retries a key that could not be read before. If it still cannot be, `needsSavedKey` stays true
        // and Connect reports the Keychain's error instead of asking for a key that may already exist.
        loadEndpointAPIKey()
        let shownAPIKey = endpointAPIKeyDrafts.text(for: owner).trimmingCharacters(in: .whitespacesAndNewlines)
        if profile.requiresAPIKey, shownAPIKey.isEmpty, !endpointAPIKeyDrafts.needsSavedKey(for: owner.provider) {
            endpointAPIKeyDrafts.setError("Paste your \(profile.displayName) API key, then connect.", for: owner)
            return
        }
        let typedAPIKey = endpointAPIKeyDrafts.typedKey(for: owner)
        Task {
            do {
                let connection = try suggestionSettings.connectOpenAICompatibleEndpoint(
                    baseURLString: baseURL,
                    provider: owner.provider,
                    typedAPIKey: typedAPIKey
                )
                endpointBaseURLDraft = nil
                endpointProviderDraft = nil
                endpointAPIKeyDrafts.finishEdit(for: owner)
                loadEndpointAPIKey()
                // Connecting again to the same server and key changes no setting, yet must still lift a
                // pause, even when listing models fails and the test below is skipped.
                openAICompatibleConnectionModel.resetHealth()
                guard await openAICompatibleConnectionModel.refresh(
                    configuration: connection.configuration,
                    apiKey: connection.apiKey
                ) else { return }
                adoptPreferredEndpointModel()
                await testEndpoint()
            } catch {
                // Only the steps before the switch throw, so the endpoint in use is still the previous
                // one and its status stands. The callout under the key field shows what went wrong,
                // including an address that is not valid.
                endpointAPIKeyDrafts.setError(error.localizedDescription, for: owner)
            }
        }
    }

    /// Looks at another provider without committing it: fills the address with the provider's
    /// default (Custom keeps whatever is typed) and shows that provider's saved key.
    func selectEndpointProvider(_ provider: OpenAICompatibleProvider) {
        guard provider != endpointProvider else { return }
        let savedProvider = suggestionSettings.openAICompatibleProvider
        let savedURL = suggestionSettings.openAICompatibleBaseURL
        if provider == savedProvider {
            endpointProviderDraft = nil
            endpointBaseURLDraft = nil
        } else {
            endpointProviderDraft = provider
            if let defaultURL = provider.profile.defaultBaseURL {
                endpointBaseURLDraft = defaultURL == savedURL ? nil : defaultURL
            }
        }
        endpointExtraParametersDraft = nil
        endpointExtraParametersError = nil
        endpointAPIKeyDrafts.discardUnaddressedEdits()
        loadEndpointAPIKey()
    }

    /// Extra parameters belong to the provider being looked at, so the field follows the tiles.
    var endpointExtraParametersBinding: Binding<String> {
        Binding(
            get: {
                endpointExtraParametersDraft ?? suggestionSettings.openAICompatibleExtraParameters(for: endpointProvider)
            },
            set: { value in
                let saved = suggestionSettings.openAICompatibleExtraParameters(for: endpointProvider)
                endpointExtraParametersDraft = value == saved ? nil : value
                endpointExtraParametersError = nil
            }
        )
    }

    func saveEndpointExtraParameters() {
        guard let draft = endpointExtraParametersDraft else { return }
        do {
            try suggestionSettings.setOpenAICompatibleExtraParameters(draft, for: endpointProvider)
            endpointExtraParametersDraft = nil
            endpointExtraParametersError = nil
        } catch {
            endpointExtraParametersError = error.localizedDescription
        }
    }

    /// Automatic discovery (the pane appears, or the engine is switched here) only talks to the
    /// server the user already approved. An unapproved server gets no request; the failure state
    /// tells the user to press Connect instead.
    func refreshApprovedEndpointModels() {
        Task {
            do {
                let configuration = try suggestionSettings.openAICompatibleApprovedConfiguration
                let apiKey = try suggestionSettings.openAICompatibleAPIKey()
                if await openAICompatibleConnectionModel.refresh(configuration: configuration, apiKey: apiKey) {
                    adoptPreferredEndpointModel()
                }
            } catch {
                openAICompatibleConnectionModel.setFailure(error.localizedDescription)
            }
        }
    }

    /// Connect ends with one tiny generation, so the status says whether suggestions work rather
    /// than only whether the server listed models. Skipped when listing failed: that error is the
    /// one to read first.
    func testEndpoint() async {
        guard case .ready = openAICompatibleConnectionModel.state,
              let configuration = try? suggestionSettings.openAICompatibleApprovedConfiguration else {
            return
        }
        await openAICompatibleConnectionModel.runTest(
            configuration: configuration,
            apiKey: try suggestionSettings.openAICompatibleAPIKey()
        )
    }

    func adoptPreferredEndpointModel() {
        if let preferredModel = OpenAICompatibleModelSelectionResolver.preferredSelection(
            currentSelection: suggestionSettings.openAICompatibleModelName,
            discoveredModels: openAICompatibleConnectionModel.models,
            profile: suggestionSettings.openAICompatibleProvider.profile
        ), preferredModel != suggestionSettings.openAICompatibleModelName {
            suggestionSettings.setOpenAICompatibleModelName(preferredModel)
        }
    }
}

/// The endpoint model menu's three sections, grouped by `OpenAICompatibleProviderProfile.guidance`.
struct EndpointModelChoices {
    let recommended: [String]
    let others: [String]
    let reasoningOnly: [String]
}
