import Combine
import Foundation

/// File overview:
/// The endpoint settings as they are being edited. Looking at another provider or typing another address
/// changes nothing until Connect, so until then those live here as drafts, each key tied to its own server.
///
/// The Engine page owns one and drops it with the page. Saved values stay in `SuggestionSettingsModel`,
/// the model list and health in `OpenAICompatibleConnectionModel`, and the order in which a new server is
/// approved and given its key in `OpenAICompatibleEndpointConnector`. This type only calls them.
///
/// Creating one reads nothing and sends nothing. The Keychain is read, and a server asked, only from the
/// methods below: when the user opens the page with Endpoint chosen, or does something on it.
@MainActor
final class EndpointEditor: ObservableObject {
    private let settings: SuggestionSettingsModel
    private let connection: OpenAICompatibleConnectionModel

    /// Each draft is nil while it matches what is saved.
    @Published private var providerDraft: OpenAICompatibleProvider?
    @Published private var addressDraft: String?
    @Published private var parametersDraft: String?
    @Published private(set) var parametersError: String?
    @Published private var keys = OpenAICompatibleAPIKeyDrafts()
    @Published private var modelDrafts = OpenAICompatibleModelDrafts()

    init(settings: SuggestionSettingsModel, connection: OpenAICompatibleConnectionModel) {
        self.settings = settings
        self.connection = connection
    }

    /// Avoids the isolated-deinit crash on macOS 14, like the app's other main-actor models.
    nonisolated deinit {}

    // MARK: - What is on screen

    var provider: OpenAICompatibleProvider { providerDraft ?? settings.openAICompatibleProvider }
    var profile: OpenAICompatibleProviderProfile { provider.profile }
    var address: String { addressDraft ?? settings.openAICompatibleBaseURL }

    /// The server on screen: whose key is shown, and which one Connect saves and sends it to.
    var owner: OpenAICompatibleAPIKeyOwner {
        SuggestionSettingsModel.apiKeyOwner(provider: provider, baseURLString: address)
    }

    /// Another provider or address is on screen than the one in use.
    var isDrafting: Bool { providerDraft != nil || addressDraft != nil }

    var connector: OpenAICompatibleEndpointConnector {
        OpenAICompatibleEndpointConnector(settings: settings, connection: connection)
    }

    /// Where text goes, now and after Connect. Shown beside Connect, because pressing it is the consent.
    var privacy: OpenAICompatiblePrivacyNote {
        OpenAICompatiblePrivacyNote(baseURLString: address, provider: provider, serverInUse: connector.serverInUse)
    }

    var summary: EndpointConnectionSummary {
        EndpointConnectionSummary.resolve(.init(
            hasChanges: hasChanges,
            isApproved: (try? settings.openAICompatibleApprovedConfiguration) != nil,
            configurationError: settings.openAICompatibleConfigurationError,
            state: connection.state,
            health: connection.health,
            lacksModelList: connection.lacksModelList
        ))
    }

    private var hasChanges: Bool { isDrafting || keys.hasUnsavedEdit(for: owner) }

    private var isBusy: Bool {
        OpenAICompatibleConnectionStatus(state: connection.state, health: connection.health).isBusy
    }

    // MARK: - Provider and address

    /// Shows another provider with its usual address and its own key. A custom endpoint keeps what is typed.
    func selectProvider(_ choice: OpenAICompatibleProvider) {
        guard choice != provider else { return }
        if choice == settings.openAICompatibleProvider {
            providerDraft = nil
            addressDraft = nil
        } else {
            providerDraft = choice
            if let usual = choice.profile.defaultBaseURL {
                addressDraft = usual == settings.openAICompatibleBaseURL ? nil : usual
            }
        }
        forgetParametersDraft()
        keys.discardUnaddressedEdits()
        readSavedKeyIfNeeded()
    }

    func setAddress(_ text: String) {
        // SwiftUI can write a field's unchanged text back when it takes focus. That is not an edit.
        guard text != address else { return }
        addressDraft = text == settings.openAICompatibleBaseURL ? nil : text
        // Back on the server in use, so picks made for the other address have nothing to wait for.
        if !isDrafting { modelDrafts = OpenAICompatibleModelDrafts() }
        keys.discardUnaddressedEdits()
        readSavedKeyIfNeeded()
    }

    /// The provider's usual address, when another one is on screen.
    var usualAddress: String? {
        guard let usual = profile.defaultBaseURL, usual != address else { return nil }
        return usual
    }

    /// Said while typing. A half-typed address is no mistake yet, so only a complete one that Cotabby
    /// will refuse is reported.
    var addressProblem: String? {
        do {
            _ = try OpenAICompatibleEndpointConfiguration(baseURLString: address, modelName: "", apiMode: .chatCompletions)
            return nil
        } catch OpenAICompatibleEndpointError.insecurePublicHTTP {
            return OpenAICompatibleEndpointError.insecurePublicHTTP.localizedDescription
        } catch {
            return nil
        }
    }

    /// The server on screen changed, perhaps from the welcome guide. What was picked for the last one must
    /// not be saved for this one.
    func serverChanged() {
        forgetParametersDraft()
        modelDrafts = OpenAICompatibleModelDrafts()
    }

    // MARK: - API key

    var key: String { keys.text(for: owner) }
    var keyError: String? { keys.error(for: owner) }
    var hasReadKey: Bool { !keys.needsSavedKey(for: owner.provider) }
    var requiresKey: Bool { profile.requiresAPIKey(at: address) }

    func setKey(_ text: String) { keys.type(text, for: owner) }

    /// Reads the saved key once for each provider: macOS can ask the user about every read.
    func readSavedKeyIfNeeded() {
        let owner = self.owner
        guard keys.needsSavedKey(for: owner.provider) else { return }
        do {
            keys.setSavedKey(try settings.savedOpenAICompatibleAPIKey(for: owner.provider), for: owner.provider)
        } catch {
            keys.setError(error.localizedDescription, for: owner)
        }
    }

    func removeKey() {
        let owner = self.owner
        do {
            try settings.saveOpenAICompatibleAPIKey(nil, for: owner)
            keys.finishEdit(for: owner)
            readSavedKeyIfNeeded()
            // Removing the key in use drops the model list. The server is still approved and may need no
            // key, so it is asked again.
            if (try? settings.openAICompatibleApprovedConfiguration) != nil { listModelsIfNeeded() }
        } catch {
            keys.setError(error.localizedDescription, for: owner)
        }
    }

    // MARK: - Connecting

    /// The only thing that changes which server receives text, and which key goes with it.
    func connect() {
        // Return in a field lands here too, and a second Connect would cut off the first one's test.
        guard !isBusy else { return }
        // Connect stops after a failed model list. Retry goes on to the test, which is the only way to
        // check a server that has no list. Nothing new is approved: this is the server in use.
        if !hasChanges, connection.lacksModelList {
            Task { await connector.retry() }
            return
        }
        let address = self.address
        let owner = self.owner
        // Read again: the key may have been saved elsewhere, or could not be read before.
        keys.forgetSavedKey(for: owner.provider)
        readSavedKeyIfNeeded()
        if let problem = profile.apiKeyProblem(keys.knownKey(for: owner), address: address) {
            keys.setError(problem, for: owner)
            return
        }
        let typedKey = keys.typedKey(for: owner)
        let choice = modelDrafts.choice
        Task {
            do {
                try await connector.connect(
                    baseURLString: address, provider: owner.provider, typedAPIKey: typedKey, choice: choice
                ) { finishConnect(owner) }
            } catch {
                // Only the steps before the switch throw, so the saved endpoint is still in use.
                keys.setError(error.localizedDescription, for: owner)
            }
        }
    }

    /// The drafts are saved now, and no request has been sent yet.
    private func finishConnect(_ owner: OpenAICompatibleAPIKeyOwner) {
        addressDraft = nil
        providerDraft = nil
        modelDrafts.finishConnect()
        keys.finishEdit(for: owner)
        readSavedKeyIfNeeded()
    }

    /// The user opened the page, chose Endpoint, or opened its list of models. Only the approved server is asked.
    func listModelsIfNeeded() {
        guard settings.selectedEngine == .openAICompatible,
              (try? settings.openAICompatibleApprovedConfiguration) != nil else { return }
        readSavedKeyIfNeeded()
        let inUse = settings.openAICompatibleServerOwner
        let hasKey = !keys.needsSavedKey(for: inUse.provider)
        // A key that could not be read before may be readable now.
        guard connection.state == .idle || (connection.listingFailure == .keyUnreadable && hasKey) else { return }
        let connector = self.connector
        if hasKey {
            let key = keys.savedKey(for: inUse)
            Task { await connector.refreshApproved(readKey: { key }) }
        } else {
            Task { await connector.refreshApproved() }
        }
    }

    // MARK: - Model

    var modelName: String {
        modelDrafts.shownModel(
            saved: settings.openAICompatibleModelName, isSavedServer: owner == settings.openAICompatibleServerOwner
        )
    }

    /// The connected server's models. They say nothing about another server that has not been asked.
    var modelChoices: OpenAICompatibleModelChoices {
        OpenAICompatibleModelChoices(catalog: isDrafting ? [] : connection.models.map(\.id), profile: profile)
    }

    /// Saved at once for the server in use. For another one it waits for Connect.
    func pickModel(_ name: String) {
        if let name = modelDrafts.pickModel(name, isDrafting: isDrafting) {
            settings.setOpenAICompatibleModelName(name)
        }
    }

    /// Why the chosen model will not work, or nil.
    var modelProblem: String? {
        switch profile.guidance(forModel: modelName) {
        case .cannotDisableReasoning:
            return "This model always thinks first, so suggestions come back empty. Choose another one."
        case .notTextGeneration:
            // The name is only a hint. A model that just wrote text writes text.
            return connection.health.provesTextGeneration(by: modelName)
                ? nil : "This model doesn't write text. Choose a chat model."
        case .recommended, .unknown:
            return nil
        }
    }

    // MARK: - Request format

    var apiMode: OpenAICompatibleAPIMode {
        modelDrafts.shownAPIMode(automatic: profile.automaticAPIMode(
            saved: settings.openAICompatibleAPIMode,
            changesServer: owner != settings.openAICompatibleServerOwner,
            address: address
        ))
    }

    func setAPIMode(_ mode: OpenAICompatibleAPIMode) {
        if let mode = modelDrafts.pickAPIMode(mode, isDrafting: isDrafting) {
            settings.setOpenAICompatibleAPIMode(mode)
        }
    }

    var apiModeProblem: String? {
        guard apiMode == .completions, !profile.supportsTextCompletions(at: address) else { return nil }
        return "\(profile.displayName)'s current models don't support text completions. Use Chat."
    }

    /// The text for the server on screen; a request only ever uses the saved, valid one.
    var parameters: String { parametersDraft ?? settings.openAICompatibleExtraParameters(for: owner) }
    var hasUnsavedParameters: Bool { parametersDraft != nil }

    func setParameters(_ text: String) {
        guard text != parameters else { return }
        parametersDraft = text == settings.openAICompatibleExtraParameters(for: owner) ? nil : text
        parametersError = nil
    }

    func saveParameters() {
        guard let parametersDraft else { return }
        do {
            try settings.setOpenAICompatibleExtraParameters(parametersDraft, for: owner)
            forgetParametersDraft()
        } catch {
            parametersError = error.localizedDescription
        }
    }

    private func forgetParametersDraft() {
        parametersDraft = nil
        parametersError = nil
    }
}
