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

    /// Where typed text goes, now and for the address Connect would use (`OpenAICompatiblePrivacyNote`,
    /// the same wording onboarding shows).
    var endpointPrivacy: OpenAICompatiblePrivacyNote {
        OpenAICompatiblePrivacyNote(
            baseURLString: endpointBaseURLText,
            provider: endpointProvider,
            serverInUse: endpointConnector.serverInUse
        )
    }

    /// The Connect sequence shared with onboarding. Built per use: it holds only the two long-lived
    /// objects this pane already observes.
    var endpointConnector: OpenAICompatibleEndpointConnector {
        OpenAICompatibleEndpointConnector(settings: suggestionSettings, connection: openAICompatibleConnectionModel)
    }

    var endpointConnectionStatusValue: OpenAICompatibleConnectionStatus {
        OpenAICompatibleConnectionStatus(
            state: openAICompatibleConnectionModel.state,
            health: openAICompatibleConnectionModel.health
        )
    }

    /// Once connected and unchanged, the main action re-runs the check instead of reconnecting. An
    /// edited key is a change: pressing the button saves it.
    var endpointShowsTestAgain: Bool {
        guard !endpointHasUncommittedChanges, case .ready = openAICompatibleConnectionModel.state else {
            return false
        }
        return !endpointAPIKeyDrafts.hasUnsavedEdit(for: endpointFieldOwner)
    }

    var endpointIsBusy: Bool {
        endpointConnectionStatusValue.isBusy
    }

    var endpointAPIKeyPrompt: String {
        endpointProvider == .openAI ? "sk-…" : "Paste API key"
    }

    /// The connected server's models, or none while another provider or address is being drafted: the
    /// catalog says nothing about a server that has not been asked yet.
    private var endpointCatalog: [OpenAICompatibleModelOption] {
        endpointHasUncommittedChanges ? [] : openAICompatibleConnectionModel.models
    }

    /// The model for the server on screen: the pick waiting for Connect, or the saved one.
    var endpointModelName: String {
        endpointModelDrafts.shownModel(
            saved: suggestionSettings.openAICompatibleModelName,
            isSavedServer: endpointFieldOwner == suggestionSettings.openAICompatibleServerOwner
        )
    }

    func pickEndpointModel(_ model: String) {
        if let model = endpointModelDrafts.pickModel(model, isDrafting: endpointHasUncommittedChanges) {
            suggestionSettings.setOpenAICompatibleModelName(model)
        }
    }

    var endpointModelNameBinding: Binding<String> {
        Binding(
            get: { endpointModelName },
            set: { text in
                // SwiftUI may write a field's unchanged text back on focus; that is not a pick.
                guard text != endpointModelName else { return }
                if let text = endpointModelDrafts.typeModel(text, isDrafting: endpointHasUncommittedChanges) {
                    suggestionSettings.setOpenAICompatibleModelName(text)
                }
            }
        )
    }

    var endpointAPIModeBinding: Binding<OpenAICompatibleAPIMode> {
        Binding(
            get: {
                endpointModelDrafts.shownAPIMode(automatic: endpointProfile.automaticAPIMode(
                    saved: suggestionSettings.openAICompatibleAPIMode,
                    changesServer: endpointFieldOwner != suggestionSettings.openAICompatibleServerOwner,
                    address: endpointBaseURLText
                ))
            },
            set: { mode in
                if let mode = endpointModelDrafts.pickAPIMode(mode, isDrafting: endpointHasUncommittedChanges) {
                    suggestionSettings.setOpenAICompatibleAPIMode(mode)
                }
            }
        )
    }

    var endpointShowsManualModelField: Bool {
        endpointModelDrafts.entersModelManually
            || endpointCatalog.isEmpty
            || !endpointCatalog.contains { $0.id == endpointModelName }
                && !endpointModelName.isEmpty
                && !endpointProfile.recommendedModels.contains(endpointModelName)
    }

    /// The model menu's sections (`OpenAICompatibleModelChoices`, shared with onboarding).
    var endpointModelChoices: OpenAICompatibleModelChoices {
        OpenAICompatibleModelChoices(
            catalog: endpointCatalog.map(\.id),
            profile: endpointProfile
        )
    }

    var endpointModelGuidanceText: (text: String, isWarning: Bool)? {
        let model = endpointModelName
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
            // The name is only a hint; a model that just wrote text generates text.
            guard !openAICompatibleConnectionModel.health.provesTextGeneration(by: model) else { return nil }
            return ("This model doesn't generate text. Choose a chat model.", true)
        case .unknown:
            return nil
        }
    }

    /// Search can land on a control inside the closed Advanced group, which would otherwise scroll to
    /// nothing. The scaffold scrolls only after a short wait, so opening here is early enough, whether
    /// the pane just appeared or was already open.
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
        endpointAPIModeBinding.wrappedValue == .completions
            && !endpointProfile.supportsTextCompletions(at: endpointBaseURLText)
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
                // Back on the server in use: picks made for the other address no longer have a Connect.
                if !endpointHasUncommittedChanges { endpointModelDrafts = OpenAICompatibleModelDrafts() }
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
        let status = endpointConnectionStatusValue
        return OpenAICompatibleConnectionStatusLabel(status: status, accessibilityDetail: endpointDisplayURL)
            .font(.caption.weight(.medium))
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
    /// which key goes with it. `OpenAICompatibleEndpointConnector` saves the key typed for that server,
    /// approves the server, commits the address and provider together, and only then sends the first
    /// request, with that server's key and never the one shown for another server: list models, choose
    /// one, and send a test generation. Pressing it is the user's confirmation, including for a
    /// plain-HTTP LAN server whose warning says the key is unencrypted.
    func connectEndpoint() {
        // Return in a field reaches here even while the button is disabled; a second Connect would
        // restart model listing or cut off the test the first one is running.
        guard !endpointIsBusy else { return }
        let baseURL = endpointBaseURLText
        let owner = endpointFieldOwner
        // Read the key again: it may have been saved elsewhere since the field first read it, and a
        // key that could not be read before gets another try.
        endpointAPIKeyDrafts.forgetSavedKey(for: owner.provider)
        loadEndpointAPIKey()
        if let problem = endpointProfile.apiKeyProblem(
            endpointAPIKeyDrafts.knownKey(for: owner),
            address: baseURL
        ) {
            endpointAPIKeyDrafts.setError(problem, for: owner)
            return
        }
        let typedAPIKey = endpointAPIKeyDrafts.typedKey(for: owner)
        let choice = endpointModelDrafts.choice
        Task {
            do {
                try await endpointConnector.connect(
                    baseURLString: baseURL,
                    provider: owner.provider,
                    typedAPIKey: typedAPIKey,
                    choice: choice
                ) {
                    endpointBaseURLDraft = nil
                    endpointProviderDraft = nil
                    endpointModelDrafts.finishConnect()
                    endpointAPIKeyDrafts.finishEdit(for: owner)
                    loadEndpointAPIKey()
                }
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

    /// Extra parameters belong to the server being looked at, so the field follows the tiles and address.
    var endpointExtraParametersBinding: Binding<String> {
        Binding(
            get: {
                endpointExtraParametersDraft ?? suggestionSettings.openAICompatibleExtraParameters(for: endpointFieldOwner)
            },
            set: { value in
                let saved = suggestionSettings.openAICompatibleExtraParameters(for: endpointFieldOwner)
                endpointExtraParametersDraft = value == saved ? nil : value
                endpointExtraParametersError = nil
            }
        )
    }

    func saveEndpointExtraParameters() {
        guard let draft = endpointExtraParametersDraft else { return }
        do {
            try suggestionSettings.setOpenAICompatibleExtraParameters(draft, for: endpointFieldOwner)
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
        Task { await endpointConnector.refreshApproved() }
    }

    /// The key field has just read the Keychain, and macOS can ask the user about every read, so the key
    /// it got is used instead of reading it again.
    func refreshEndpointModelsOnAppear() {
        guard suggestionSettings.selectedEngine == .openAICompatible else { return }
        let owner = suggestionSettings.openAICompatibleServerOwner
        let hasReadKey = !endpointAPIKeyDrafts.needsSavedKey(for: owner.provider)
        // A key that could not be read before may be readable now. If it still is not, nothing has changed.
        guard openAICompatibleConnectionModel.state == .idle
                || (openAICompatibleConnectionModel.listingFailure == .keyUnreadable && hasReadKey) else { return }
        guard hasReadKey else { return refreshApprovedEndpointModels() }
        let justRead = JustReadAPIKey(owner: owner, key: endpointAPIKeyDrafts.savedKey(for: owner))
        Task { await endpointConnector.refreshApproved(justRead: justRead) }
    }
}
