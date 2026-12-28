import SwiftUI

/// File overview:
/// The "Server or API" setup inside the onboarding engine step: choose a provider, paste a key if
/// the provider needs one, press Connect, and see which model was chosen and whether a test
/// suggestion worked, without leaving the welcome flow for Settings.
///
/// Why its own view: the template step's job is choosing an engine and a tier. Connecting to a
/// server is a small form with drafts, an async action, and a status, which would swamp that file.
/// It is a sibling of the Settings pane's endpoint section, not a copy: both render the shared
/// `OpenAICompatibleProviderPicker` and status/privacy labels, and both connect through
/// `OpenAICompatibleEndpointConnector`, so the approval order and model choice cannot drift.
///
/// State ownership: `SuggestionSettingsModel` owns the saved provider, address, model, and keys;
/// `OpenAICompatibleConnectionModel` owns the catalog and health (both app-lifetime objects from
/// `CotabbyAppEnvironment`, passed down by `WelcomeView`). This view holds only drafts, the provider
/// being looked at, the address, and the key, which nothing reads until Connect commits them. That
/// is the approval rule from #921: browsing tiles and typing a key send nothing; Connect is consent.
/// `@State` keeps the drafts for as long as the "Server or API" card stays selected.
struct WelcomeEndpointSetupView: View {
    @ObservedObject var suggestionSettings: SuggestionSettingsModel
    @ObservedObject var connectionModel: OpenAICompatibleConnectionModel

    @State private var provider: OpenAICompatibleProvider
    @State private var address: String
    /// The key field's content and problems, kept per server, so a key typed or saved for one address
    /// never shows beside, or is sent to, another. A problem here is why Connect did not go ahead or
    /// failed before the switch (a bad address, a Keychain error); server answers appear in the shared
    /// status line instead.
    @State private var keyDrafts = OpenAICompatibleAPIKeyDrafts()
    /// Set once a Connect here has switched to the server, so the status line stays quiet until they ask.
    @State private var hasPressedConnect = false

    init(suggestionSettings: SuggestionSettingsModel, connectionModel: OpenAICompatibleConnectionModel) {
        _suggestionSettings = ObservedObject(wrappedValue: suggestionSettings)
        _connectionModel = ObservedObject(wrappedValue: connectionModel)
        // Start on the saved provider and its saved address, so a returning user sees their setup
        // and a new user sees the default (Ollama on this Mac). Neither is sent anywhere yet.
        let savedProvider = suggestionSettings.openAICompatibleProvider
        _provider = State(initialValue: savedProvider)
        _address = State(initialValue: OnboardingEndpointSetupRules.initialAddress(
            for: savedProvider,
            savedProvider: savedProvider,
            savedBaseURL: suggestionSettings.openAICompatibleBaseURL
        ))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            OpenAICompatibleProviderPicker(selection: provider, onSelect: select, minimumTileWidth: 120)
                .font(.system(size: 12))

            if OnboardingEndpointSetupRules.showsAddressField(for: provider) {
                addressField
            } else {
                Text("Connects to \(address). You can change the address later in Settings.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if OnboardingEndpointSetupRules.showsAPIKeyField(for: provider) {
                apiKeyField
            }

            OpenAICompatiblePrivacyLabel(note: OpenAICompatiblePrivacyNote(baseURLString: address, provider: provider))
                .font(.system(size: 11))

            Divider().opacity(0.4)

            connectRow

            if let problem = keyDrafts.error(for: keyOwner) {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if showsLiveStatus, case .ready = connectionModel.state {
                modelRow
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onboardingCard(cornerRadius: 14)
        .onAppear(perform: loadKey)
        .onChange(of: address) {
            keyDrafts.discardUnaddressedEdits()
            loadKey()
        }
    }

    // MARK: - Fields

    private var addressField: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Server address")
                .font(.system(size: 12, weight: .medium))
            TextField("", text: $address, prompt: Text("https://models.example.com/v1"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .onSubmit(connect)
        }
    }

    private var apiKeyField: some View {
        let profile = provider.profile
        return VStack(alignment: .leading, spacing: 4) {
            Text(profile.requiresAPIKey ? "API key" : "API key (optional)")
                .font(.system(size: 12, weight: .medium))
            SecureField("", text: keyBinding, prompt: Text(provider == .openAI ? "sk-…" : "Paste API key"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .onSubmit(connect)
            HStack(spacing: 4) {
                Text("Saved in your Keychain for \(profile.displayName) only.")
                if let keyPage = profile.apiKeyPageURL {
                    Link("Get a key", destination: keyPage)
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        }
    }

    // MARK: - Connect

    private var connectRow: some View {
        let status = OpenAICompatibleConnectionStatus(state: connectionModel.state, health: connectionModel.health)
        return HStack(alignment: .center, spacing: 10) {
            if showsLiveStatus {
                OpenAICompatibleConnectionStatusLabel(status: status)
                    .font(.system(size: 12, weight: .medium))
            } else {
                Text(idleHint)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            Button(showsTestAgain ? "Test Again" : "Connect", action: connect)
                .buttonStyle(.borderedProminent)
                .tint(CotabbyBrand.accent)
                .controlSize(.regular)
                .disabled(status.isBusy)
        }
    }

    /// What the status area says while it does not show the live connection.
    private var idleHint: String {
        if hasUncommittedChanges, case .ready = connectionModel.state {
            return "Press Connect to use \(provider.profile.displayName). " +
                "Until then Cotabby keeps using \(suggestionSettings.openAICompatibleProvider.profile.displayName)."
        }
        return "Cotabby sends nothing until you press Connect."
    }

    private var hasUncommittedChanges: Bool {
        OnboardingEndpointSetupRules.hasUncommittedChanges(
            provider: provider,
            address: address,
            savedProvider: suggestionSettings.openAICompatibleProvider,
            savedBaseURL: suggestionSettings.openAICompatibleBaseURL
        )
    }

    private var showsLiveStatus: Bool {
        OnboardingEndpointSetupRules.showsLiveStatus(
            hasUncommittedChanges: hasUncommittedChanges,
            hasPressedConnect: hasPressedConnect,
            state: connectionModel.state
        )
    }

    /// Once connected and unchanged, the button re-runs the check (for example after picking
    /// another model) instead of reconnecting.
    private var showsTestAgain: Bool {
        guard showsLiveStatus, case .ready = connectionModel.state else { return false }
        return true
    }

    // MARK: - Model

    /// The model Connect chose, with a menu to pick another. The choice is saved at once; the status
    /// then reads "Connected" again until Test Again checks the new model, because the environment
    /// resets health whenever the model changes.
    private var modelRow: some View {
        let choices = OpenAICompatibleModelChoices(
            catalog: connectionModel.models.map(\.id),
            profile: suggestionSettings.openAICompatibleProvider.profile
        )
        let current = suggestionSettings.openAICompatibleModelName
        return HStack(spacing: 8) {
            Text("Model")
                .font(.system(size: 12, weight: .medium))
            Menu {
                modelSection("Recommended", models: choices.recommended)
                modelSection(
                    choices.recommended.isEmpty ? "Models on this server" : "Other models",
                    models: choices.others
                )
                modelSection("Can't turn off reasoning", models: choices.reasoningOnly)
            } label: {
                Text(current.isEmpty ? "Choose a model" : current)
            }
            .fixedSize()
            .accessibilityLabel("Model")
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func modelSection(_ title: String, models: [String]) -> some View {
        if !models.isEmpty {
            Section(title) {
                ForEach(models, id: \.self) { model in
                    Button(model) { suggestionSettings.setOpenAICompatibleModelName(model) }
                }
            }
        }
    }

    // MARK: - Actions

    /// Looks at another provider without committing it: its starting address and its saved key.
    /// Reading the Keychain is local; nothing is sent.
    private func select(_ newProvider: OpenAICompatibleProvider) {
        guard newProvider != provider else { return }
        provider = newProvider
        address = OnboardingEndpointSetupRules.initialAddress(
            for: newProvider,
            savedProvider: suggestionSettings.openAICompatibleProvider,
            savedBaseURL: suggestionSettings.openAICompatibleBaseURL
        )
        keyDrafts.discardUnaddressedEdits()
        loadKey()
    }

    /// The server Connect would use, which is the one whose key the field shows.
    private var keyOwner: OpenAICompatibleAPIKeyOwner {
        SuggestionSettingsModel.apiKeyOwner(provider: provider, baseURLString: address)
    }

    private var keyBinding: Binding<String> {
        Binding(
            get: { keyDrafts.text(for: keyOwner) },
            set: { keyDrafts.type($0, for: keyOwner) }
        )
    }

    /// Runs on every address edit, so it reads the Keychain only the first time each provider comes up.
    private func loadKey() {
        guard keyDrafts.needsSavedKey(for: provider) else { return }
        do {
            keyDrafts.setSavedKey(try suggestionSettings.savedOpenAICompatibleAPIKey(for: provider), for: provider)
        } catch {
            keyDrafts.setError(error.localizedDescription, for: keyOwner)
        }
    }

    /// The only place this view sends anything. The connector saves the key for this server, approves
    /// it, commits the provider and address, lists models, picks one with the provider's guidance, and
    /// runs the test generation; the shared status line then shows the result.
    private func connect() {
        address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseURL = address
        let owner = keyOwner
        // Retries a key that could not be read before.
        loadKey()
        if let blocker = OnboardingEndpointSetupRules.connectProblem(
            provider: provider,
            address: baseURL,
            apiKey: keyDrafts.knownKey(for: owner)
        ) {
            keyDrafts.setError(blocker, for: owner)
            return
        }
        let typedAPIKey = keyDrafts.typedKey(for: owner)
        let connector = OpenAICompatibleEndpointConnector(settings: suggestionSettings, connection: connectionModel)
        Task {
            do {
                try await connector.connect(
                    baseURLString: baseURL,
                    provider: owner.provider,
                    typedAPIKey: typedAPIKey
                ) {
                    hasPressedConnect = true
                    keyDrafts.finishEdit(for: owner)
                    loadKey()
                }
            } catch {
                keyDrafts.setError(error.localizedDescription, for: owner)
            }
        }
    }
}
