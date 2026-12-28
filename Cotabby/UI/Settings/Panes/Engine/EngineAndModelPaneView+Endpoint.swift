import SwiftUI

/// The "Server or API" engine's controls: choose a provider, connect, pick a model.
///
/// Layout follows how people think about it, not how the request is built: a provider first (which
/// fills in the address, says whether text leaves the Mac, and decides whether a key is needed),
/// then one status line that says whether suggestions work, then a model menu that leads with
/// models known to suit autocomplete. The server address, request format, and a local server's
/// optional key sit under Advanced, because the provider already chose them for almost everyone.
///
/// State ownership: `SuggestionSettingsModel` owns the saved provider, address, model, and keys;
/// `OpenAICompatibleConnectionModel` owns the catalog and health. This view only holds drafts
/// (provider, address, key) that Connect commits together, so browsing providers never changes
/// where text or a key is sent. Members are internal because Swift extensions in separate files
/// cannot share lexical `private` access; the owning view itself remains module-internal.
extension EngineAndModelPaneView {
    // MARK: - Sections

    @ViewBuilder
    var openAICompatibleSections: some View {
        Section {
            endpointProviderGrid
                .settingsItem(.endpointProvider)
        } header: {
            Text("Provider")
        } footer: {
            endpointPrivacyNote
        }

        Section("Connection") {
            endpointStatusRow
                .settingsItem(.endpointStatus)

            if endpointProvider == .custom {
                endpointServerAddressRow
                    .settingsItem(.endpointBaseURL)
            }

            if endpointShowsAPIKeyInConnection {
                endpointAPIKeyRow
                    .settingsItem(.endpointAPIKey)
            }

            if endpointHasUncommittedChanges {
                Text("Press Connect to use \(endpointProfile.displayName). Until then Cotabby keeps using the saved server.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let endpointCredentialError = endpointAPIKeyDrafts.error(for: endpointFieldOwner) {
                SettingsCalloutView(
                    callout: SettingsPaneCallout(tone: .warning, message: endpointCredentialError)
                )
            }
        }

        Section("Model") {
            endpointModelRow
                .settingsItem(.endpointModel)
        }

        Section {
            DisclosureGroup("Advanced", isExpanded: $endpointShowsAdvanced) {
                VStack(alignment: .leading, spacing: 14) {
                    if endpointProvider != .custom {
                        endpointServerAddressRow
                            .settingsItem(.endpointBaseURL)
                    }
                    endpointAPIFormatRow
                        .settingsItem(.endpointAPIMode)
                    if !endpointShowsAPIKeyInConnection {
                        endpointAPIKeyRow
                            .settingsItem(.endpointAPIKey)
                    }
                    endpointExtraParametersRow
                        .settingsItem(.endpointExtraParameters)
                }
                .padding(.top, 8)
            }
        }
    }

    // MARK: - Provider

    private var endpointProviderGrid: some View {
        VStack(alignment: .leading, spacing: 10) {
            endpointProviderGroup("On this Mac", providers: OpenAICompatibleProvider.allCases.filter(\.isLocal))
            endpointProviderGroup(
                "Cloud",
                providers: OpenAICompatibleProvider.allCases.filter { !$0.isLocal }
            )
        }
        .padding(.vertical, 4)
    }

    private func endpointProviderGroup(_ title: String, providers: [OpenAICompatibleProvider]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], spacing: 8) {
                ForEach(providers) { provider in
                    EndpointProviderTile(
                        provider: provider,
                        isSelected: provider == endpointProvider,
                        action: { selectEndpointProvider(provider) }
                    )
                }
            }
        }
    }

    /// Says where typed text goes for the address that Connect would use, not the provider's label,
    /// so a local provider pointed at another machine is described honestly.
    private var endpointPrivacyNote: some View {
        Label {
            Text(endpointPrivacyText)
        } icon: {
            Image(systemName: endpointPrivacyIsLocal ? "lock" : "globe")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    // MARK: - Connection

    private var endpointStatusRow: some View {
        HStack(spacing: 10) {
            endpointConnectionStatus
            Spacer(minLength: 8)
            if endpointShowsTestAgain {
                Button("Test Again", action: connectEndpoint)
                    .disabled(endpointIsBusy)
            } else {
                Button("Connect", action: connectEndpoint)
                    .buttonStyle(.borderedProminent)
                    .disabled(endpointIsBusy)
            }
        }
    }

    private var endpointServerAddressRow: some View {
        LabeledContent {
            HStack(spacing: 8) {
                TextField(
                    "",
                    text: endpointBaseURLBinding,
                    prompt: Text(endpointProfile.defaultBaseURL ?? "https://models.example.com/v1")
                )
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 220, idealWidth: 280, maxWidth: 320)
                .onSubmit(connectEndpoint)

                if let defaultURL = endpointProfile.defaultBaseURL, endpointBaseURLText != defaultURL {
                    Button("Use Default") {
                        // Through the binding, so the key field moves to the new address's own key.
                        endpointBaseURLBinding.wrappedValue = defaultURL
                    }
                }
            }
        } label: {
            Text("Server address")
        }
    }

    private var endpointAPIKeyRow: some View {
        LabeledContent {
            HStack(spacing: 8) {
                SecureField("", text: endpointAPIKeyBinding, prompt: Text(endpointAPIKeyPrompt))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 200, idealWidth: 260, maxWidth: 300)
                    .onSubmit(connectEndpoint)

                if !endpointAPIKeyBinding.wrappedValue.isEmpty {
                    Button("Clear", action: clearEndpointAPIKey)
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(endpointProfile.requiresAPIKey ? "API key" : "API key (optional)")
                HStack(spacing: 4) {
                    Text("Saved in your Keychain for \(endpointProfile.displayName) only.")
                    if let keyPage = endpointProfile.apiKeyPageURL {
                        Link("Get a key", destination: keyPage)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Model

    private var endpointModelRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent {
                Menu {
                    endpointModelMenuContent
                } label: {
                    Text(suggestionSettings.openAICompatibleModelName.isEmpty
                        ? "Choose a model"
                        : suggestionSettings.openAICompatibleModelName)
                }
                .fixedSize()
                .accessibilityLabel("Model")
            } label: {
                Text("Model")
            }

            if endpointShowsManualModelField {
                TextField(
                    "",
                    text: suggestionSettings.binding(\.openAICompatibleModelName) { $0.setOpenAICompatibleModelName($1) },
                    prompt: Text("Model ID, for example qwen3.5:2b")
                )
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
            }

            if let guidance = endpointModelGuidanceText {
                Text(guidance.text)
                    .font(.caption)
                    .foregroundStyle(guidance.isWarning ? Color.orange : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var endpointModelMenuContent: some View {
        let choices = endpointModelChoices
        if !choices.recommended.isEmpty {
            Section("Recommended") {
                ForEach(choices.recommended, id: \.self) { model in
                    Button(model) { suggestionSettings.setOpenAICompatibleModelName(model) }
                }
            }
        }
        if !choices.others.isEmpty {
            Section(choices.recommended.isEmpty ? "Models on this server" : "Other models") {
                ForEach(choices.others, id: \.self) { model in
                    Button(model) { suggestionSettings.setOpenAICompatibleModelName(model) }
                }
            }
        }
        if !choices.reasoningOnly.isEmpty {
            Section("Can't turn off reasoning") {
                ForEach(choices.reasoningOnly, id: \.self) { model in
                    Button(model) { suggestionSettings.setOpenAICompatibleModelName(model) }
                }
            }
        }
        Divider()
        Button("Enter a Model ID…") { endpointEntersModelManually = true }
    }

    // MARK: - Advanced

    /// Free-form JSON fields added to every request for this provider (#820). Saved on Return or
    /// Save once it validates; the saved value is what requests use, never the draft.
    private var endpointExtraParametersRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Extra request parameters")
            HStack(alignment: .top, spacing: 8) {
                TextField(
                    "",
                    text: endpointExtraParametersBinding,
                    prompt: Text(#"{"thinking": {"type": "disabled"}}"#),
                    axis: .vertical
                )
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .lineLimit(1...4)
                .onSubmit(saveEndpointExtraParameters)

                if endpointExtraParametersDraft != nil {
                    Button("Save", action: saveEndpointExtraParameters)
                }
            }
            Text(endpointExtraParametersError
                ?? "JSON added to every request to \(endpointProfile.displayName), for switches Cotabby doesn't set, " +
                    "such as turning off a model's thinking.")
                .font(.caption)
                .foregroundStyle(endpointExtraParametersError == nil ? Color.secondary : Color.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var endpointAPIFormatRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("API format", selection: suggestionSettings.binding(\.openAICompatibleAPIMode) {
                $0.setOpenAICompatibleAPIMode($1)
            }) {
                Text("Chat (recommended)").tag(OpenAICompatibleAPIMode.chatCompletions)
                Text("Text completions").tag(OpenAICompatibleAPIMode.completions)
            }
            .pickerStyle(.menu)

            Text(endpointAPIFormatCaption)
                .font(.caption)
                .foregroundStyle(endpointAPIFormatIsUnsupported ? Color.orange : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// One selectable provider in the grid: an icon that says where it runs, and its name.
///
/// Its own type so the grid stays readable and the selected look is defined once. It owns no state;
/// the pane passes whether it is selected and what tapping it does.
private struct EndpointProviderTile: View {
    let provider: OpenAICompatibleProvider
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .frame(width: 18)
                Text(provider.profile.displayName)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.accentColor : Color(nsColor: .separatorColor),
                        lineWidth: isSelected ? 1.5 : 0.5
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var symbol: String {
        switch provider.profile.location {
        case .thisMac: return "desktopcomputer"
        case .cloud: return "cloud"
        case .userDefined: return "slider.horizontal.3"
        }
    }
}
