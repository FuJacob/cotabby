import SwiftUI

/// Connects an endpoint. `EndpointEditor`, shared with Settings, holds what is typed and carries out every
/// action: nothing is sent or saved before Connect. Connect saves the server but not the choice of engine,
/// which waits for Continue.
struct SetupEndpointPage: View {
    @ObservedObject var model: SetupModel
    // Observed so the page follows them; the editor reads both.
    @ObservedObject private var settings: SuggestionSettingsModel
    @ObservedObject private var connection: OpenAICompatibleConnectionModel
    @StateObject private var editor: EndpointEditor
    /// Clearing the field to paste another key must not take the field away.
    @State private var hasShownKey = false
    @Environment(\.openURL) private var openURL

    /// `editor` is made by the page, except in tests that draw one with changes in it.
    init(model: SetupModel, editor: EndpointEditor? = nil) {
        self.model = model
        settings = model.services.settings
        connection = model.services.connection
        _editor = StateObject(wrappedValue: editor ?? EndpointEditor(
            settings: model.services.settings, connection: model.services.connection,
            powerSource: model.services.powerSource, choosesEngine: false
        ))
    }

    var body: some View {
        let problem = self.problem
        SetupPageLayout(title: title, message: message) {
            SetupSection {
                providerRow
                addressRow
                if showsKey { keyRow }
                statusRow
                if let problem { problemText(problem) }
                if showsModel { modelRow }
            }
        } footer: {
            SetupFooter(
                model: model, canContinue: canContinue,
                setUpLater: setUpLater, onContinue: model.confirmEndpoint
            )
        }
        // However long an address or a message is, the buttons stay in the window.
        .lineLimit(3)
        // Connect asks this when a saved key was cleared from the field, and does nothing until it is answered.
        .confirmationDialog(
            "Remove the API key for \(editor.profile.displayName)?",
            isPresented: $editor.isConfirmingKeyRemoval, titleVisibility: .visible
        ) {
            Button("Remove Key", role: .destructive, action: editor.removeKey)
            Button("Cancel", role: .cancel, action: editor.keepKey)
        } message: {
            Text("It is deleted from your Keychain. To use this endpoint with a key again, paste it here.")
        }
        .onAppear {
            if showsKey { editor.readSavedKeyIfNeeded() }
            // Asks only a server that receives the user's text already; see `EndpointEditor`.
            editor.listModelsIfNeeded()
        }
        .onChange(of: editor.owner) {
            editor.serverChanged()
            hasShownKey = !editor.key.isEmpty
        }
        .onChange(of: editor.key.isEmpty) { _, isEmpty in
            if !isEmpty { hasShownKey = true }
        }
    }

    // MARK: - State

    private enum Status { case busy, needsConnect, failed, connected }

    private var status: Status {
        // The editor offers no action exactly while a request is running.
        guard let action = editor.summary.action else { return .busy }
        if action == .connect { return .needsConnect }
        // Without a usable model the test cannot succeed either, and choosing one is the way on.
        if modelProblem != nil { return .connected }
        if failure != nil || (connection.lacksModelList && !isReady) { return .failed }
        if connection.state == .idle, connection.health == .unknown { return .needsConnect }
        return .connected
    }

    private var failure: OpenAICompatibleEndpointFailure.Kind? {
        connection.lacksModelList ? connection.health.failure?.kind
            : listingFailure ?? connection.health.failure?.kind
    }

    /// A list that could not be had is no problem once the endpoint has written text since.
    private var listingFailure: OpenAICompatibleEndpointFailure.Kind? {
        connection.hasWorkedSinceListing ? nil : connection.listingFailure
    }

    private var modelProblem: String? {
        guard case .ready = connection.state else { return nil }
        return OnboardingEndpointSetupRules.modelProblem(
            catalog: connection.models.map(\.id), modelName: settings.openAICompatibleModelName,
            profile: settings.openAICompatibleProvider.profile, health: connection.health
        )
    }

    /// The server gave no answer at all, not only none to the test.
    private var isUnreachable: Bool { status == .failed && listingFailure == .unavailable }

    private var isReady: Bool {
        OnboardingEndpointSetupRules.isEndpointReady(
            state: connection.state, catalog: connection.models.map(\.id),
            modelName: settings.openAICompatibleModelName,
            profile: settings.openAICompatibleProvider.profile, health: connection.health,
            hasWorkedSinceListing: connection.hasWorkedSinceListing
        )
    }

    /// Continue uses the saved server, so it is not offered while another one is on screen.
    private var canContinue: Bool { isReady && !editor.hasChanges && editor.summary.action != .connect }

    /// Not offered once the page can be finished.
    private var setUpLater: (() -> Void)? {
        if canContinue { return nil }
        return { model.setUpLater() }
    }

    // MARK: - Header

    private var title: String { isUnreachable ? "Can't reach your endpoint" : "Connect your endpoint" }

    private var message: Text {
        let phase: SetupEndpointCopy.Phase = switch status {
        case .needsConnect: .notConnected
        case .busy: .tried
        case .failed: isUnreachable ? .unreachable : .tried
        case .connected: .connected
        }
        let copy = SetupEndpointCopy(
            address: editor.address, provider: editor.provider,
            serverInUse: editor.connector.serverInUse, phase: phase
        )
        return copy.parts.reduce(Text("")) { line, part in
            line + (part.isServer ? Text(part.text).foregroundColor(DesignColor.text) : Text(part.text))
        }
    }

    // MARK: - Rows

    private var showsModel: Bool {
        guard !editor.isDrafting else { return false }
        if case .ready = connection.state { return true }
        // Stays while the same server is asked again.
        return connection.state == .connecting && !connection.models.isEmpty
    }

    /// Most servers on this Mac need no key, so theirs shows only once there is one or a request was refused.
    private var showsKey: Bool {
        OnboardingEndpointSetupRules.showsAPIKeyField(for: editor.provider)
            || !editor.key.isEmpty || hasShownKey
            || (status == .failed && failure == .rejected)
    }

    /// The page has to fit its window, so rows move closer together when there are more of them.
    private var rowHeight: CGFloat {
        if showsKey, showsModel { return 32 }
        return problem == nil ? 40 : 36
    }

    private func row<Control: View>(_ title: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: DesignSpacing.medium) {
            Text(title).foregroundStyle(DesignColor.text).fixedSize().accessibilityHidden(true)
            Spacer(minLength: DesignSpacing.medium)
            control()
        }
        .font(DesignFont.body)
        .lineLimit(1)
        .frame(height: rowHeight)
    }

    private var providerRow: some View {
        row("Provider") {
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

    private var addressRow: some View {
        row("Address") {
            if let usual = editor.usualAddress {
                Button("Use default") { editor.setAddress(usual) }
                    .buttonStyle(.designQuiet)
                    .accessibilityLabel("Use the default address")
            }
            DesignTextField(
                accessibilityName: "Endpoint address",
                text: Binding(get: { editor.address }, set: editor.setAddress),
                prompt: editor.profile.defaultBaseURL ?? "https://models.example.com/v1",
                width: 300, onSubmit: submit
            )
        }
    }

    private var keyRow: some View {
        row("API key") {
            if editor.key.isEmpty, let page = editor.profile.apiKeyPageURL {
                Button("Get a key") { openURL(page) }
                    .buttonStyle(.designQuiet)
                    .accessibilityHint("Opens a web page")
            }
            DesignTextField(
                accessibilityName: "API key",
                text: Binding(get: { editor.key }, set: editor.setKey),
                prompt: editor.requiresKey ? "Paste your key" : "Only if it needs one",
                isSecure: true, width: 200, onSubmit: submit
            )
            .help("Kept in your Keychain, for this endpoint only")
        }
    }

    private var statusRow: some View {
        row("Status") {
            switch status {
            case .busy:
                statusWord(editor.summary.word, DesignColor.textSecondary)
                ProgressView().controlSize(.small).accessibilityHidden(true)
            case .needsConnect:
                connectButton("Connect").buttonStyle(.setupPrimary)
            case .failed:
                statusWord(
                    isUnreachable ? "Can't connect" : connection.lacksModelList ? "Can't list models" : "Not working",
                    DesignColor.attentionText
                )
                // A failed test does not block Continue, and only one button is filled.
                if canContinue {
                    connectButton("Retry").buttonStyle(.designPlain)
                } else {
                    connectButton("Retry").buttonStyle(.setupPrimary)
                }
            case .connected:
                let isWorking = editor.summary.tone == .good
                statusWord(
                    isWorking ? editor.summary.word : "Connected",
                    isWorking ? DesignColor.positive : DesignColor.textSecondary
                )
                if canContinue {
                    connectButton("Test again").buttonStyle(.designQuiet)
                } else {
                    connectButton("Connect").buttonStyle(.setupPrimary)
                }
            }
        }
    }

    private func statusWord(_ word: String, _ color: Color) -> some View {
        Text(word).foregroundStyle(color).accessibilityLabel("Status: \(word)")
    }

    private func connectButton(_ title: String) -> some View {
        Button(title, action: editor.connect)
            .disabled(hasNoAddress)
    }

    private var hasNoAddress: Bool { editor.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Return in a field. Once Continue is available Return belongs to it, so it does not also reconnect.
    private func submit() {
        if !canContinue, !hasNoAddress { editor.connect() }
    }

    // MARK: - Problem

    /// The one thing to fix next. An endpoint that does not answer is described under the title instead.
    private var problem: String? {
        if let error = editor.keyError ?? editor.addressProblem { return error }
        switch status {
        case .busy, .needsConnect:
            return nil
        case .failed:
            // First, because without a list there is no way on from this page, whatever else failed.
            if connection.lacksModelList {
                return "This endpoint doesn't list its models. You can set it up later in Settings."
            }
            return isUnreachable ? nil : failure.map(SetupEndpointCopy.problem)
        case .connected:
            return modelProblem ?? editor.modelProblem
        }
    }

    private func problemText(_ text: String) -> some View {
        Text(text)
            .font(DesignFont.caption)
            .foregroundStyle(DesignColor.attentionText)
            .lineLimit(1)
            .frame(height: 16)
            .help(text)
    }

    // MARK: - Model

    private var modelRow: some View {
        row("Model") {
            DesignDropdown(
                accessibilityName: "Model", value: editor.modelName.isEmpty ? "Choose a model" : editor.modelName
            ) {
                EndpointModelMenuItems(
                    menu: editor.modelMenu, chosen: editor.modelName, choose: editor.pickModel, typeName: nil
                )
            }
        }
    }
}
