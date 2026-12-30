import SwiftUI

/// File overview:
/// Engine answers "what writes my suggestions, and where does my text go?" It holds the choice of engine,
/// what the chosen one needs, how that follows the battery, and the way to the numbers. Each engine's
/// settings are a view of their own in `Engine/`; this page decides which are on screen.
struct EnginePage: View {
    /// The screens behind the page's buttons.
    private enum Screen: String, Identifiable {
        case models, endpointModel, performance

        var id: String { rawValue }
    }

    private let services: SettingsServices

    @ObservedObject private var settings: SuggestionSettingsModel
    @ObservedObject private var runtime: RuntimeBootstrapModel
    @ObservedObject private var connection: OpenAICompatibleConnectionModel
    @ObservedObject private var appleIntelligence: FoundationModelAvailabilityService
    /// Lives as long as the page, so half-made endpoint changes are dropped by leaving it.
    @StateObject private var editor: EndpointEditor

    @State private var screen: Screen?
    @State private var diskUse = EngineDiskUse()

    init(services: SettingsServices) {
        self.services = services
        settings = services.settings
        runtime = services.runtime
        connection = services.connection
        appleIntelligence = services.appleIntelligence
        _editor = StateObject(wrappedValue: EndpointEditor(settings: services.settings, connection: services.connection))
    }

    var body: some View {
        let status = EnginePageStatus.resolve(services.status.everywhereInput)
        SettingsPageLayout(page: .engine, sentence: EngineSentence(services: services).parts) {
            summary(status)
        } groups: {
            engineGroup
            chosenEngine(status)
            BatteryGroup(settings: settings, runtime: runtime, connection: connection, availability: appleIntelligence)
            performanceGroup
        }
        .onAppear {
            appleIntelligence.refresh()
            // Gives both power sources a first choice. It leaves alone whatever the user has chosen.
            settings.initializePowerProfiles(
                currentEngine: settings.selectedEngine,
                currentModelFilename: runtime.selectedModelFilename,
                currentEndpointModelName: settings.openAICompatibleModelName
            )
            // Whether the endpoint in use still answers is what people open this page to see. Only a
            // server they already approved is asked.
            editor.listModelsIfNeeded()
        }
        .onChange(of: runtime.availableModels, initial: true) { _, models in
            diskUse = EngineDiskUse.measure(models, directoryPath: services.modelDownloadManager.modelsDirectoryPath)
        }
        .onChange(of: editor.owner) { editor.serverChanged() }
        .sheet(item: $screen, content: sheet)
    }

    // MARK: - Top

    /// An example while the engine works, and what is wrong when it does not.
    @ViewBuilder
    private func summary(_ status: MenuBarStatus) -> some View {
        if status.tone == .working {
            SettingsExample(typed: "I'll", suggestion: "have the draft ready")
        } else {
            Text(status.message)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            if let action = summaryAction(status) {
                let button = Button(action.title, action: action.perform)
                if isSummaryFilled(status) {
                    button.buttonStyle(.designPrimary)
                } else {
                    button.buttonStyle(.designPlain).padding(.trailing, DesignSpacing.tight)
                }
            }
        }
    }

    /// Only what this page cannot already fix a few rows down with a button of its own.
    private func summaryAction(_ status: MenuBarStatus) -> (title: String, perform: @MainActor () -> Void)? {
        guard let action = status.action else { return nil }
        switch action {
        case .getModel: return (action.title, { screen = .models })
        case .retryModel: return (action.title, { services.status.retryModel() })
        case .retryEndpoint: return (action.title, { services.status.retryEndpoint() })
        default: return nil
        }
    }

    /// Connect takes the page's one filled button while there is something to connect to.
    private func isSummaryFilled(_ status: MenuBarStatus) -> Bool {
        guard summaryAction(status) != nil else { return false }
        return settings.selectedEngine != .openAICompatible || editor.summary.action != .connect
    }

    // MARK: - Groups

    private var engineGroup: some View {
        SettingsGroup(title: "Suggestions come from", isFirst: true) {
            SettingsRow(item: .engine) {
                DesignChoices(
                    accessibilityName: "Engine",
                    options: engineOptions,
                    selection: Binding(get: { settings.selectedEngine }, set: select)
                )
            }
            // With Apple Intelligence chosen, its own group says this.
            if !appleIntelligence.isAvailable, settings.selectedEngine != .appleIntelligence {
                EngineNote(text: appleIntelligence.userVisibleMessage)
            }
        }
    }

    private var engineOptions: [DesignChoices<SuggestionEngineKind>.Option] {
        SuggestionEngineKind.allCases.map { engine in
            DesignChoices.Option(value: engine, title: engine.displayLabel, isAvailable: isSelectable(engine))
        }
    }

    private func isSelectable(_ engine: SuggestionEngineKind) -> Bool {
        SuggestionEngineSelectionPolicy.isSelectable(engine, foundationModelAvailable: appleIntelligence.isAvailable)
    }

    private func select(_ engine: SuggestionEngineKind) {
        guard isSelectable(engine) else { return }
        settings.selectEngine(engine)
        if engine == .openAICompatible { editor.listModelsIfNeeded() }
    }

    @ViewBuilder
    private func chosenEngine(_ status: MenuBarStatus) -> some View {
        switch settings.selectedEngine {
        case .appleIntelligence:
            AppleIntelligenceGroup(
                services: services, settings: settings, runtime: runtime, availability: appleIntelligence
            ) { screen = .models }
        case .llamaOpenSource:
            OpenSourceGroup(
                services: services, settings: settings, runtime: runtime,
                downloads: services.modelDownloadManager, diskUse: diskUse
            ) { screen = .models }
        case .openAICompatible:
            EndpointGroups(
                editor: editor, settings: settings, connection: connection,
                hasFilledButtonAbove: isSummaryFilled(status)
            ) {
                editor.listModelsIfNeeded()
                screen = .endpointModel
            }
        }
    }

    private var performanceGroup: some View {
        SettingsGroup(title: "Performance") {
            SettingsSwitchRow(
                item: .performanceTracking,
                isOn: settings.binding(\.isPerformanceTrackingEnabled) { $0.setPerformanceTrackingEnabled($1) }
            )
            SettingsRow(item: .resourceUsage) {
                Button("View") { screen = .performance }
                    .buttonStyle(.designQuiet)
                    .accessibilityLabel("View speed, memory and accepted suggestions")
            }
        }
    }

    // MARK: - Screens

    @ViewBuilder
    private func sheet(_ screen: Screen) -> some View {
        switch screen {
        case .models:
            ModelBrowserSheet(services: services, diskUse: diskUse)
        case .endpointModel:
            EndpointModelSheet(editor: editor, settings: settings, connection: connection)
        case .performance:
            PerformanceSheet(
                settings: settings, system: services.systemMetricsStore,
                quality: services.qualityMetricsStore, requests: services.performanceMetricsStore
            )
        }
    }
}
