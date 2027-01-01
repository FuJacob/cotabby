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
    /// Says whose battery setting a chosen model belongs to.
    private let powerSource: PowerSourceMonitor
    /// False in setup, where the engine waits for Continue. A model saved for the power source in use would
    /// switch to the endpoint at once.
    private let choosesEngine: Bool

    /// Each draft is nil while it matches what is saved.
    @Published private var providerDraft: OpenAICompatibleProvider?
    @Published private var addressDraft: String?
    @Published private var parametersDraft: String?
    @Published private(set) var parametersError: String?
    @Published private var keys = OpenAICompatibleAPIKeyDrafts()
    @Published private var modelDrafts = OpenAICompatibleModelDrafts()
    /// A model name being typed. Used on Return, Use or Connect, so no request asks for half a name.
    @Published private var typedModel: String?
    /// The question before a saved key is deleted. Nothing here deletes one without it.
    @Published var isConfirmingKeyRemoval = false
    /// Whose key the question is about, and whether Connect asked it. Another server can be connected in the
    /// welcome guide while it is open, and that one's key is not what the answer is for.
    private var keyRemoval: (owner: OpenAICompatibleAPIKeyOwner, connects: Bool)?

    init(
        settings: SuggestionSettingsModel, connection: OpenAICompatibleConnectionModel, powerSource: PowerSourceMonitor,
        choosesEngine: Bool = true
    ) {
        self.settings = settings
        self.connection = connection
        self.powerSource = powerSource
        self.choosesEngine = choosesEngine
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
            isApproved: isApproved,
            configurationError: settings.openAICompatibleConfigurationError,
            state: connection.state,
            health: connection.health,
            lacksModelList: connection.lacksModelList,
            hasWorkedSinceListing: connection.hasWorkedSinceListing
        ))
    }

    var hasChanges: Bool { isDrafting || keys.hasUnsavedEdit(for: owner) }

    private var isApproved: Bool { (try? settings.openAICompatibleApprovedConfiguration) != nil }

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
        if !isDrafting { forgetModelDrafts() }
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
        forgetModelDrafts()
        if let keyRemoval, keyRemoval.owner != owner {
            isConfirmingKeyRemoval = false
            keepKey()
        }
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

    func askToRemoveKey() {
        askToRemoveKey(connects: false)
    }

    private func askToRemoveKey(connects: Bool) {
        keyRemoval = (owner, connects)
        isConfirmingKeyRemoval = true
    }

    /// The answer was no. A field emptied before Connect shows the key again, since it is still saved.
    func keepKey() {
        if let keyRemoval, keyRemoval.connects { keys.discardEdit(for: keyRemoval.owner) }
        keyRemoval = nil
    }

    func removeKey() {
        guard let (owner, connects) = keyRemoval, owner == self.owner else { return keepKey() }
        keyRemoval = nil
        do {
            try settings.saveOpenAICompatibleAPIKey(nil, for: owner)
            keys.finishEdit(for: owner)
            readSavedKeyIfNeeded()
        } catch {
            keys.setError(error.localizedDescription, for: owner)
            return
        }
        if connects {
            connect()
        } else {
            // Removing the key in use drops the model list. The server is still approved and may need no
            // key, so it is asked again.
            listModelsIfNeeded()
        }
    }

    /// The key just read for `owner`, for a request to use instead of reading it once more. Nil when it
    /// has not been read or could not be.
    private func justReadKey(for owner: OpenAICompatibleAPIKeyOwner) -> JustReadAPIKey? {
        guard !keys.needsSavedKey(for: owner.provider) else { return nil }
        return JustReadAPIKey(owner: owner, key: keys.savedKey(for: owner))
    }

    // MARK: - Connecting

    /// The only thing that changes which server receives text, and which key goes with it.
    func connect() {
        // Return in a field lands here too, and a second Connect would cut off the first one's test.
        guard !isBusy else { return }
        let address = self.address
        let owner = self.owner
        // Read again: the key may have been saved elsewhere, or could not be read before.
        keys.forgetSavedKey(for: owner.provider)
        readSavedKeyIfNeeded()
        if let problem = profile.apiKeyProblem(keys.knownKey(for: owner), address: address) {
            keys.setError(problem, for: owner)
            return
        }
        // An emptied field deletes the saved key only if the user says so. If that key could not be read,
        // nothing is passed on, and Connect reports the Keychain's error instead of replacing it.
        var typedKey = keys.typedKey(for: owner)
        if typedKey?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
            if keys.savedKey(for: owner) != nil {
                askToRemoveKey(connects: true)
                return
            }
            typedKey = nil
        }
        // Only now, so saying no to the question above changes nothing.
        useTypedModel()
        let connector = self.connector
        // Nothing to approve or save, so this is a check of the server in use. Unlike Connect it goes on
        // to the test when the models cannot be listed: such a server may still write suggestions.
        if !hasChanges, isApproved {
            let justRead = justReadKey(for: owner)
            Task { await connector.retry(justRead: justRead) }
            return
        }
        let choice = modelDrafts.choice
        Task {
            do {
                try await connector.connect(
                    baseURLString: address, provider: owner.provider, typedAPIKey: typedKey, choice: choice
                ) { finishConnect(owner, model: choice.modelName) }
            } catch {
                // Only the steps before the switch throw, so the saved endpoint is still in use.
                keys.setError(error.localizedDescription, for: owner)
            }
        }
    }

    /// The drafts are saved now, and no request has been sent yet.
    private func finishConnect(_ owner: OpenAICompatibleAPIKeyOwner, model: String?) {
        if let model, !model.isEmpty { saveModel(model) }
        addressDraft = nil
        providerDraft = nil
        modelDrafts.finishConnect()
        keys.finishEdit(for: owner)
        readSavedKeyIfNeeded()
    }

    /// The user opened the page or chose Endpoint. Only the approved server is asked.
    func listModelsIfNeeded() {
        guard settings.selectedEngine == .openAICompatible, isApproved else { return }
        readSavedKeyIfNeeded()
        let justRead = justReadKey(for: settings.openAICompatibleServerOwner)
        // A key that could not be read before may be readable now.
        guard connection.state == .idle || (connection.listingFailure == .keyUnreadable && justRead != nil) else { return }
        let connector = self.connector
        Task { await connector.refreshApproved(justRead: justRead) }
    }

    // MARK: - Model

    var modelName: String {
        modelDrafts.shownModel(
            saved: settings.openAICompatibleModelName, isSavedServer: owner == settings.openAICompatibleServerOwner
        )
    }

    /// The connected server's models. They say nothing about another server that has not been asked.
    private var catalog: [String] { isDrafting ? [] : connection.models.map(\.id) }

    var modelMenu: EndpointModelMenu {
        EndpointModelMenu(choices: .init(catalog: catalog, profile: profile), chosen: modelName)
    }

    /// Saved at once for the server in use. For another one it waits for Connect.
    func pickModel(_ name: String) {
        typedModel = nil
        if let name = modelDrafts.pickModel(name, isDrafting: isDrafting) {
            saveModel(name)
        }
    }

    private func saveModel(_ name: String) {
        if choosesEngine || settings.selectedEngine == .openAICompatible {
            settings.chooseEndpointModel(name, on: powerSource.source)
        } else {
            settings.setOpenAICompatibleModelName(name)
        }
    }

    /// How the model is chosen: from the menu, by typing its name, or either.
    enum ModelEntry { case menu, field, menuAndField }

    func modelEntry(_ menu: EndpointModelMenu) -> ModelEntry {
        // The list may be on its way, and a field that turns into a menu would only be in the way.
        let awaitsList = !isDrafting && (connection.state == .connecting || (connection.state == .idle && isApproved))
        if menu.sections.isEmpty, !awaitsList { return .field }
        let lacksList = !isDrafting && connection.lacksModelList
        return modelDrafts.entersModelManually || lacksList ? .menuAndField : .menu
    }

    var modelNote: String? {
        if isDrafting || !isApproved {
            return modelName.isEmpty ? "Connect to see this endpoint's models" : "Used once you connect"
        }
        // Some servers list only part of what they serve, so this is no problem until a suggestion fails.
        guard !modelName.isEmpty, !catalog.isEmpty, !catalog.contains(modelName),
              !connection.health.provesTextGeneration(by: modelName) else { return nil }
        return "Not in this endpoint's list"
    }

    var typedModelName: String { typedModel ?? modelName }

    var hasUnusedTypedModel: Bool {
        let name = typedModelName.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && name != modelName
    }

    func openModelField() {
        modelDrafts.openManualEntry()
        typedModel = ""
    }

    func typeModel(_ text: String) {
        guard text != typedModelName else { return }
        // Keeps the field when a list arrives, or the unfinished name would be used without being seen.
        modelDrafts.openManualEntry()
        typedModel = text
    }

    /// An emptied field is no choice, so it goes back to the model there was.
    func useTypedModel() {
        guard let name = typedModel?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        pickModel(name.isEmpty ? modelName : name)
    }

    private func forgetModelDrafts() {
        modelDrafts = OpenAICompatibleModelDrafts()
        typedModel = nil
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
