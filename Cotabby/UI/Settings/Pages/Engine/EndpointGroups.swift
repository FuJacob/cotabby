import SwiftUI

/// File overview:
/// The Endpoint engine's part of the Engine page: which server, whether it works, and which model it uses.
/// `EndpointEditor` holds what is being edited and carries out every action; this draws it.
struct EndpointGroups: View {
    @ObservedObject var editor: EndpointEditor
    // Observed so the page follows them; the editor reads both.
    @ObservedObject var settings: SuggestionSettingsModel
    @ObservedObject var connection: OpenAICompatibleConnectionModel
    /// The box at the top already has the page's one filled button.
    let hasFilledButtonAbove: Bool

    @Environment(\.openURL) private var openURL

    var body: some View {
        SettingsGroup(title: "Connection") {
            statusRow
            providerRow
            addressRow
            keyRow
            privacyNote
        }
        .confirmationDialog(
            "Remove the API key for \(editor.profile.displayName)?",
            isPresented: $editor.isConfirmingKeyRemoval, titleVisibility: .visible
        ) {
            Button("Remove Key", role: .destructive, action: editor.removeKey)
            Button("Cancel", role: .cancel, action: editor.keepKey)
        } message: {
            Text("It is deleted from your Keychain. To use this endpoint with a key again, paste it here.")
        }
        SettingsGroup(title: "Model") {
            modelRow
            formatRow
            parametersRow
        }
    }

    // MARK: - Connection

    @ViewBuilder
    private var statusRow: some View {
        let summary = editor.summary
        SettingsRow(item: .endpointStatus, note: summary.note) {
            HStack(spacing: DesignSpacing.medium) {
                Text(summary.word).foregroundStyle(color(summary.tone))
                if let action = summary.action {
                    let button = Button(action.title, action: editor.connect)
                    if action == .connect, !hasFilledButtonAbove {
                        button.buttonStyle(.designPrimary)
                    } else {
                        button.buttonStyle(.designPlain)
                    }
                } else {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                }
            }
            .fixedSize()
        }
        if let problem = summary.problem { EngineProblemText(text: problem) }
    }

    private func color(_ tone: EndpointConnectionSummary.Tone) -> Color {
        switch tone {
        case .neutral: return DesignColor.textSecondary
        case .good: return DesignColor.positive
        case .attention: return DesignColor.attentionText
        }
    }

    private var providerRow: some View {
        SettingsRow(item: .endpointProvider) {
            DesignDropdown(accessibilityName: "Provider", value: editor.profile.displayName) {
                Picker("Provider", selection: Binding(get: { editor.provider }, set: editor.selectProvider)) {
                    ForEach(OpenAICompatibleProviderGroup.all, id: \.title) { group in
                        Section(group.title) {
                            ForEach(group.providers) { provider in
                                Text(provider.profile.displayName).tag(provider)
                            }
                        }
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        }
    }

    @ViewBuilder
    private var addressRow: some View {
        SettingsRow(item: .endpointBaseURL) {
            HStack(spacing: DesignSpacing.medium) {
                if let usual = editor.usualAddress {
                    Button("Use default") { editor.setAddress(usual) }
                        .buttonStyle(.designQuiet)
                        .accessibilityLabel("Use the default address")
                }
                DesignTextField(
                    accessibilityName: "Endpoint address",
                    text: Binding(get: { editor.address }, set: editor.setAddress),
                    prompt: editor.profile.defaultBaseURL ?? "https://models.example.com/v1",
                    onSubmit: editor.connect
                )
            }
        }
        if let problem = editor.addressProblem { EngineProblemText(text: problem) }
    }

    @ViewBuilder
    private var keyRow: some View {
        SettingsRow(item: .endpointAPIKey, note: "Kept in your Keychain, for this endpoint only") {
            HStack(spacing: DesignSpacing.medium) {
                keyActions
                DesignTextField(
                    accessibilityName: "API key",
                    text: Binding(get: { editor.key }, set: editor.setKey),
                    prompt: keyPrompt, isSecure: true, width: 180,
                    onSubmit: editor.connect
                )
            }
        }
        if let error = editor.keyError { EngineProblemText(text: error) }
    }

    @ViewBuilder
    private var keyActions: some View {
        if !editor.key.isEmpty {
            Button("Remove…", action: editor.askToRemoveKey)
                .buttonStyle(.designQuiet)
                .accessibilityLabel("Remove API key")
        } else if !editor.hasReadKey {
            // Opening the page does not read the Keychain, so a saved key shows only when asked for.
            Button("Show saved key", action: editor.readSavedKeyIfNeeded).buttonStyle(.designQuiet)
        }
        if editor.key.isEmpty, let page = editor.profile.apiKeyPageURL {
            Button("Get a key") { openURL(page) }
                .buttonStyle(.designPlain)
                .accessibilityHint("Opens a web page")
        }
    }

    private var keyPrompt: String { editor.requiresKey ? "Paste API key" : "Not needed for most" }

    /// Read before pressing Connect, which is what allows text to be sent there.
    private var privacyNote: some View {
        let privacy = editor.privacy
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: privacy.isLocal ? "lock" : "globe").accessibilityHidden(true)
            Text(privacy.text).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
        }
        .font(DesignFont.caption)
        .foregroundStyle(DesignColor.textSecondary)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Model

    @ViewBuilder
    private var modelRow: some View {
        let menu = editor.modelMenu
        let entry = editor.modelEntry(menu)
        SettingsRow(item: .endpointModel, note: editor.modelNote) {
            if entry == .field { modelField } else { modelDropdown(menu) }
        }
        if entry == .menuAndField {
            SettingsRow(item: .endpointModel, title: "Model name", isNested: true) { modelField }
        }
        if let problem = editor.modelProblem { EngineProblemText(text: problem) }
    }

    private func modelDropdown(_ menu: EndpointModelMenu) -> some View {
        DesignDropdown(
            accessibilityName: "Endpoint model", value: editor.modelName.isEmpty ? "Choose…" : editor.modelName
        ) {
            EndpointModelMenuItems(
                menu: menu, chosen: editor.modelName,
                choose: editor.pickModel, typeName: editor.openModelField
            )
        }
    }

    private var modelField: some View {
        HStack(spacing: DesignSpacing.medium) {
            DesignTextField(
                accessibilityName: "Model name",
                text: Binding(get: { editor.typedModelName }, set: editor.typeModel),
                prompt: "Type a name, like qwen3.5:2b", width: 230,
                onSubmit: editor.useTypedModel
            )
            if editor.hasUnusedTypedModel {
                Button("Use", action: editor.useTypedModel)
                    .buttonStyle(.designPlain)
                    .accessibilityLabel("Use this model")
            }
        }
    }

    private static let formats: [DesignChoices<OpenAICompatibleAPIMode>.Option] = [
        .init(value: .chatCompletions, title: "Chat"),
        .init(value: .completions, title: "Text completions")
    ]

    @ViewBuilder
    private var formatRow: some View {
        SettingsRow(item: .endpointAPIMode) {
            DesignChoices(
                accessibilityName: "API format",
                options: Self.formats,
                selection: Binding(get: { editor.apiMode }, set: editor.setAPIMode)
            )
        }
        if let problem = editor.apiModeProblem { EngineProblemText(text: problem) }
    }

    @ViewBuilder
    private var parametersRow: some View {
        SettingsRow(
            item: .endpointExtraParameters,
            note: editor.hasUnsavedParameters ? "Not saved yet" : nil
        ) {
            HStack(spacing: DesignSpacing.medium) {
                DesignTextField(
                    accessibilityName: "Extra request parameters",
                    text: Binding(get: { editor.parameters }, set: editor.setParameters),
                    prompt: #"JSON, for example {"think": false}"#, width: 230,
                    onSubmit: editor.saveParameters
                )
                if editor.hasUnsavedParameters {
                    Button("Save", action: editor.saveParameters)
                        .buttonStyle(.designPlain)
                        .accessibilityLabel("Save extra request parameters")
                }
            }
        }
        if let error = editor.parametersError { EngineProblemText(text: error) }
    }
}
