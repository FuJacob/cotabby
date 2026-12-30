import SwiftUI

// File overview:
// The parts of the Engine page about models that run on this Mac: Apple's, with the model that helps out
// in other languages, and the ones the user downloads. Both use the same downloaded model, because
// Cotabby keeps one in memory at a time.

/// Picks one of the downloaded models.
private struct LocalModelRow: View {
    let item: SettingsItem
    var isNested = false
    let services: SettingsServices
    @ObservedObject var settings: SuggestionSettingsModel
    @ObservedObject var runtime: RuntimeBootstrapModel
    let browse: () -> Void

    var body: some View {
        // The battery settings choose the model while they are on, and would undo a choice made here.
        let isAutomatic = settings.isPowerBasedModelSwitchingEnabled
        SettingsRow(
            item: item, note: isAutomatic ? "Changes with your battery. Set under Battery, below" : nil, isNested: isNested
        ) {
            if runtime.availableModels.isEmpty {
                Button("Get a model…", action: browse).buttonStyle(.designPlain)
            } else {
                DesignDropdown(accessibilityName: item.row.title, value: selectedName) {
                    Picker(item.row.title, selection: selection) {
                        ForEach(runtime.availableModels) { model in Text(model.displayName).tag(model.filename) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                .disabled(isAutomatic)
            }
        }
    }

    private var selectedFilename: String {
        runtime.selectedModelFilename ?? runtime.availableModels.first?.filename ?? ""
    }

    private var selectedName: String { RuntimeModelCatalog.displayName(for: selectedFilename) }

    private var selection: Binding<String> {
        Binding(get: { selectedFilename }, set: { EngineModelActions.use($0, services: services) })
    }
}

struct AppleIntelligenceGroup: View {
    let services: SettingsServices
    @ObservedObject var settings: SuggestionSettingsModel
    @ObservedObject var runtime: RuntimeBootstrapModel
    @ObservedObject var availability: FoundationModelAvailabilityService
    let browse: () -> Void

    var body: some View {
        SettingsGroup(title: "Apple Intelligence") {
            SettingsRow(item: .appleIntelligenceAvailability) {
                Text(availability.isAvailable ? "Ready" : "Unavailable")
                    .foregroundStyle(availability.isAvailable ? DesignColor.textSecondary : DesignColor.attentionText)
            }
            if !availability.isAvailable { EngineProblemText(text: availability.userVisibleMessage) }
            SettingsSwitchRow(
                item: .appleLanguageFallback,
                isOn: settings.binding(\.isAppleLanguageFallbackEnabled) { $0.setAppleLanguageFallbackEnabled($1) }
            )
            if settings.isAppleLanguageFallbackEnabled {
                LocalModelRow(
                    item: .appleLanguageFallbackModel, isNested: true,
                    services: services, settings: settings, runtime: runtime, browse: browse
                )
                if runtime.availableModels.isEmpty {
                    EngineProblemText(text: "Without a model, there are no suggestions in those languages.")
                        .padding(.leading, SettingsRowMetrics.nestedInset)
                }
                SettingsSwitchRow(
                    item: .keepFallbackModelLoaded, isNested: true,
                    isOn: settings.binding(\.keepsFallbackModelLoaded) { $0.setKeepsFallbackModelLoaded($1) }
                )
            }
        }
    }
}

struct OpenSourceGroup: View {
    let services: SettingsServices
    @ObservedObject var settings: SuggestionSettingsModel
    @ObservedObject var runtime: RuntimeBootstrapModel
    @ObservedObject var downloads: ModelDownloadManager
    let diskUse: EngineDiskUse
    let browse: () -> Void

    /// The model scan reads this same key, so the switch and the list of models agree.
    @AppStorage(BundledRuntimeLocator.lmStudioSourceEnabledKey) private var includesLMStudio = false
    /// Looked up once when the group appears, not on every redraw.
    @State private var hasLMStudio = false

    var body: some View {
        SettingsGroup(title: "Model on this Mac") {
            LocalModelRow(item: .selectedModel, services: services, settings: settings, runtime: runtime, browse: browse)
            statusRow
            SettingsRow(item: .downloadModels) {
                Button("Browse…", action: browse)
                    .buttonStyle(.designQuiet)
                    .accessibilityLabel("Browse models")
            }
            EngineRow(title: "Downloaded models", note: diskUse.freeLabel) { Text(diskUse.downloaded) }
            SettingsRow(item: .modelsFolder, note: folder) {
                HStack(spacing: DesignSpacing.medium) {
                    Button("Refresh") { EngineModelActions.refresh(services) }
                        .accessibilityLabel("Look for models again")
                    Button("Open", action: downloads.openModelsDirectory)
                        .accessibilityLabel("Open model folder")
                }
                .buttonStyle(.designQuiet)
            }
            SettingsSwitchRow(
                item: .lmStudio, note: hasLMStudio ? nil : "LM Studio isn't installed", isOn: $includesLMStudio
            )
            .disabled(!hasLMStudio)
        }
        .onAppear {
            hasLMStudio = BundledRuntimeLocator.lmStudioModelsDirectoryIfAvailable() != nil
            // LM Studio was removed while this was on. Left on, the switch could not be turned off, and
            // would quietly take effect again if LM Studio came back.
            if !hasLMStudio, includesLMStudio { includesLMStudio = false }
        }
        .onChange(of: includesLMStudio) {
            downloads.refreshSearchDirectories()
            EngineModelActions.refresh(services)
        }
    }

    @ViewBuilder
    private var statusRow: some View {
        let hasModel = !runtime.availableModels.isEmpty
        let failure = hasModel ? runtime.state.failureDetail : nil
        SettingsRow(item: .modelStatus) {
            HStack(spacing: DesignSpacing.medium) {
                Text(hasModel ? EngineModelText.status(runtime.state) : "No model yet")
                    .foregroundStyle(failure == nil ? DesignColor.textSecondary : DesignColor.attentionText)
                if failure != nil {
                    Button("Try again", action: services.status.retryModel).buttonStyle(.designPlain)
                }
            }
        }
        if let failure { EngineProblemText(text: failure) }
    }

    private var folder: String { (downloads.modelsDirectoryPath as NSString).abbreviatingWithTildeInPath }
}
