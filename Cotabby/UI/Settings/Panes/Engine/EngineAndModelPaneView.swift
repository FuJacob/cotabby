import SwiftUI

/// File overview:
/// Single pane that hosts everything engine-and-model related. The dropdown at the top is both
/// the active-engine selector and the in-pane switcher: picking Apple Intelligence shows the
/// availability section; picking Open Source shows the local-runtime stack (model picker,
/// downloads, Hugging Face browser, folder controls, installed models); picking Endpoint
/// shows the provider, connection, and model controls. The Power section applies to every engine. One
/// pane keeps the settings sidebar flat and gives users a single place to manage everything
/// model-related.
struct EngineAndModelPaneView: View {
    @ObservedObject var suggestionSettings: SuggestionSettingsModel
    @ObservedObject var openAICompatibleConnectionModel: OpenAICompatibleConnectionModel
    @ObservedObject var foundationModelAvailabilityService: FoundationModelAvailabilityService
    @ObservedObject var runtimeModel: RuntimeBootstrapModel
    @ObservedObject var modelDownloadManager: ModelDownloadManager
    @ObservedObject var huggingFaceSearchService: HuggingFaceSearchService

    /// The setting search was asked for, which may need another engine or power-based switching to be
    /// on screen. The highlighted item below is the row that is on screen instead.
    let searchedItem: SettingsItem?
    /// Scrolls to and highlights a row, as search does.
    let onRevealItem: (SettingsItem) -> Void

    @Environment(\.settingsHighlightedItem) private var highlightedItem
    /// Outlives the brief search highlight, so the explanation can be read.
    @State private var hiddenSearchItem: SettingsItem?
    @State var pendingDeletionModel: RuntimeModelOption?
    /// The Server URL as typed, nil while it matches the saved address. Typing never changes where
    /// Cotabby sends text; only Connect commits this draft (see `connectEndpoint()`).
    @State var endpointBaseURLDraft: String?
    @State var endpointAPIKeyDrafts = OpenAICompatibleAPIKeyDrafts()
    /// The provider being looked at, nil while it is the saved one. Like the address and key drafts,
    /// it changes nothing until Connect commits all three together.
    @State var endpointProviderDraft: OpenAICompatibleProvider?
    @State var endpointShowsAdvanced = false
    /// The extra-parameters text as typed, nil while it matches the saved value for the provider.
    @State var endpointExtraParametersDraft: String?
    @State var endpointExtraParametersError: String?
    /// The model and format picked for a server that is not in use yet, until Connect commits them.
    @State var endpointModelDrafts = OpenAICompatibleModelDrafts()
    /// The LM Studio models directory if it exists, probed once in `onAppear` so the filesystem
    /// `fileExists` check never runs on the SwiftUI render path. Nil disables the LM Studio toggle.
    @State var lmStudioModelsURL: URL?
    /// Whether to also scan the user's LM Studio library. Persisted via the same key the locator
    /// reads, so the toggle and the model scan stay in sync. LM Studio models are an additive,
    /// read-only source; Cotabby's own folder is always scanned and is always the download target.
    @AppStorage(BundledRuntimeLocator.lmStudioSourceEnabledKey) var lmStudioSourceEnabled = false

    private func hiddenExplanation(for item: SettingsItem) -> String? {
        item.hiddenExplanation(
            selectedEngine: suggestionSettings.selectedEngine,
            isPowerSwitchingEnabled: suggestionSettings.isPowerBasedModelSwitchingEnabled
        )
    }

    /// Says why search landed on `control` rather than the row that was asked for, under that control.
    @ViewBuilder
    func hiddenSearchCallout(under control: SettingsItem) -> some View {
        if let item = hiddenSearchItem,
           let explanation = hiddenExplanation(for: item),
           item.visibleItem(
               selectedEngine: suggestionSettings.selectedEngine,
               isPowerSwitchingEnabled: suggestionSettings.isPowerBasedModelSwitchingEnabled
           ) == control {
            SettingsCalloutView(callout: SettingsPaneCallout(tone: .info, message: explanation))
        }
    }

    /// Once the user followed the explanation, shows the row they were looking for. Asking for it again
    /// opens Advanced and scrolls the same way search does, even after the highlight has faded.
    private func revealSearchedItemIfVisible() {
        guard let item = hiddenSearchItem, hiddenExplanation(for: item) == nil else { return }
        hiddenSearchItem = nil
        onRevealItem(item)
    }

    var body: some View {
        SettingsPaneScaffold(callout: callout) {
            Section("Engine") {
                Picker(selection: selectedEngineBinding) {
                    // Match onboarding: an engine this Mac cannot run stays listed (so a stored
                    // selection still renders) but is greyed out and labelled, never selectable.
                    // `selectionDisabled` (macOS 14+) disables just that menu item.
                    ForEach(SuggestionEngineKind.allCases) { engine in
                        Text(
                            SuggestionEngineSelectionPolicy.pickerLabel(
                                for: engine,
                                foundationModelAvailable: foundationModelAvailabilityService.isAvailable
                            )
                        )
                        .tag(engine)
                        .selectionDisabled(!isEngineSelectable(engine))
                    }
                } label: {
                    SettingsRowLabel(
                        title: "Engine",
                        description: "Apple Intelligence runs on-device using macOS's built-in model " +
                            "(newer Apple Silicon Macs only). Open Source runs a downloaded model file. " +
                            "Endpoint uses Ollama, LM Studio, OpenAI, or another service you choose.",
                        systemImage: "cpu"
                    )
                }
                .pickerStyle(.menu)
                .settingsItem(.engine)

                hiddenSearchCallout(under: .engine)
            }

            powerSection

            switch suggestionSettings.selectedEngine {
            case .appleIntelligence:
                appleIntelligenceSections
            case .llamaOpenSource:
                openSourceSections
            case .openAICompatible:
                openAICompatibleSections
            }
        }
        .onAppear {
            foundationModelAvailabilityService.refresh()

            suggestionSettings.initializePowerProfiles(
                currentEngine: suggestionSettings.selectedEngine,
                currentModelFilename: runtimeModel.selectedModelFilename,
                currentEndpointModelName: suggestionSettings.openAICompatibleModelName
            )

            lmStudioModelsURL = BundledRuntimeLocator.lmStudioModelsDirectoryIfAvailable()

            // If LM Studio was uninstalled while the source was enabled, clear the persisted flag so
            // the toggle does not sit checked-but-disabled with no way to turn it off (and so the
            // source does not silently reactivate if LM Studio is later reinstalled).
            if lmStudioModelsURL == nil, lmStudioSourceEnabled {
                lmStudioSourceEnabled = false
            }

            endpointAPIKeyDrafts = OpenAICompatibleAPIKeyDrafts()
            loadEndpointAPIKey()
            // A key that could not be read before may be readable now, so that failure is tried again too.
            if suggestionSettings.selectedEngine == .openAICompatible,
               openAICompatibleConnectionModel.state == .idle
                || openAICompatibleConnectionModel.listingFailure == .keyUnreadable {
                refreshApprovedEndpointModels()
            }
        }
        .onChange(of: highlightedItem, initial: true) { _, item in
            openAdvancedIfNeeded(for: item)
        }
        .onChange(of: searchedItem, initial: true) { _, item in
            // Nil only means the highlight faded; the explanation stays until the next search.
            guard let item else { return }
            hiddenSearchItem = hiddenExplanation(for: item) == nil ? nil : item
        }
        // Extra parameters, a model, and a format belong to the server the pane shows, provider and
        // origin. It can change without a tap here: onboarding's Connect commits another one while this
        // window is open. A draft for the previous server must not be saved, and sent, as the new one's.
        .onChange(of: endpointFieldOwner) {
            endpointExtraParametersDraft = nil
            endpointExtraParametersError = nil
            endpointModelDrafts = OpenAICompatibleModelDrafts()
        }
        .onChange(of: suggestionSettings.isPowerBasedModelSwitchingEnabled) {
            revealSearchedItemIfVisible()
        }
        .onChange(of: suggestionSettings.selectedEngine) { _, engine in
            revealSearchedItemIfVisible()
            if engine == .openAICompatible, openAICompatibleConnectionModel.state == .idle {
                refreshApprovedEndpointModels()
            }
        }
        .alert(
            "Delete Model?",
            isPresented: pendingDeletionAlertBinding,
            presenting: pendingDeletionModel
        ) { model in
            Button("Delete") { deleteModel(model) }
            Button("Cancel", role: .cancel) {}
        } message: { model in
            Text("Remove \(model.displayName) from Cotabby's local models folder?")
        }
    }
}
