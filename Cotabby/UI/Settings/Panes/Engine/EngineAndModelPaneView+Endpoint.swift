import SwiftUI

/// The "Endpoint" engine's controls: choose a provider, connect, pick a model.
///
/// Layout follows how people think about it, not how the request is built: a provider first (which
/// fills in the address, says whether text leaves the Mac, and decides whether a key is needed),
/// then one status line that says whether suggestions work, then a model menu that leads with
/// models known to suit autocomplete. The server address, request format, and a local server's
/// optional key sit under Advanced, because the provider already chose them for almost everyone.
///
/// State ownership: `SuggestionSettingsModel` owns the saved provider, address, model, and keys;
/// `OpenAICompatibleConnectionModel` owns the catalog and health. This view only holds drafts
/// (provider, address, key, model, format) that Connect commits together, so browsing providers never
/// changes where text or a key is sent, or which model the server in use is asked for. Members are
/// internal because Swift extensions in separate files cannot share lexical `private` access; the
/// owning view itself remains module-internal.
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
            OpenAICompatiblePrivacyLabel(note: endpointPrivacy)
                .font(.caption)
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
                Text("Press Connect to use \(endpointProfile.displayName). Until then Cotabby keeps using the saved endpoint.")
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
        OpenAICompatibleProviderPicker(selection: endpointProvider, onSelect: selectEndpointProvider)
            .padding(.vertical, 4)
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
                    "Endpoint address",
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
            Text("Endpoint address")
        }
    }

    private var endpointAPIKeyRow: some View {
        LabeledContent {
            HStack(spacing: 8) {
                SecureField("API key", text: endpointAPIKeyBinding, prompt: Text(endpointAPIKeyPrompt))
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
                Text(endpointProfile.requiresAPIKey(at: endpointBaseURLText) ? "API key" : "API key (optional)")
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
                    Text(endpointModelName.isEmpty ? "Choose a model" : endpointModelName)
                }
                .fixedSize()
                .accessibilityLabel("Model")
            } label: {
                Text("Model")
            }

            if endpointShowsManualModelField {
                TextField(
                    "Model ID",
                    text: endpointModelNameBinding,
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
                    Button(model) { pickEndpointModel(model) }
                }
            }
        }
        if !choices.others.isEmpty {
            Section(choices.recommended.isEmpty ? "Models on this endpoint" : "Other models") {
                ForEach(choices.others, id: \.self) { model in
                    Button(model) { pickEndpointModel(model) }
                }
            }
        }
        if !choices.reasoningOnly.isEmpty {
            Section("Can't turn off reasoning") {
                ForEach(choices.reasoningOnly, id: \.self) { model in
                    Button(model) { pickEndpointModel(model) }
                }
            }
        }
        Divider()
        Button("Enter a Model ID…") { endpointModelDrafts.openManualEntry() }
    }

    // MARK: - Advanced

    /// Free-form JSON fields added to every request for this provider (#820). Saved on Return or
    /// Save once it validates; the saved value is what requests use, never the draft.
    private var endpointExtraParametersRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            // The field's own title is its VoiceOver name (`labelsHidden` only hides it on screen), so
            // the visible caption is hidden from VoiceOver rather than read twice.
            Text("Extra request parameters")
                .accessibilityHidden(true)
            HStack(alignment: .top, spacing: 8) {
                TextField(
                    "Extra request parameters",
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
            Picker("API format", selection: endpointAPIModeBinding) {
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
