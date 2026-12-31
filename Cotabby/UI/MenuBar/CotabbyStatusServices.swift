import Foundation

/// File overview:
/// What decides whether Cotabby works at all, wherever the user types: permission, engine and power. The
/// menu adds the app and field in use; the settings window's Home shows it as it is. Sharing it is what
/// keeps the two from disagreeing about whether something is wrong.
@MainActor
struct CotabbyStatusServices {
    let permissionManager: PermissionManager
    let runtimeModel: RuntimeBootstrapModel
    let suggestionSettings: SuggestionSettingsModel
    let connectionModel: OpenAICompatibleConnectionModel
    let appleIntelligence: FoundationModelAvailabilityService
    let lowPowerModeMonitor: LowPowerModeMonitor

    var everywhereInput: MenuBarStatusInput {
        MenuBarStatusInput(
            isGloballyEnabled: suggestionSettings.isGloballyEnabled,
            pauseState: suggestionSettings.pauseState,
            accessibility: .init(permissionManager.accessibilityGrant),
            accessibilityPaneName: AccessibilitySettingsPane.current.title,
            selectedEngine: suggestionSettings.selectedEngine,
            appleIntelligence: appleIntelligence.state,
            hasInstalledModel: !runtimeModel.availableModels.isEmpty,
            modelState: runtimeModel.state,
            endpoint: .init(
                configurationError: suggestionSettings.openAICompatibleConfigurationError,
                // Without a model list a finished connection attempt says nothing about suggestions, and a
                // failed one is over once the endpoint has written text.
                connection: connectionModel.lacksModelList || connectionModel.hasWorkedSinceListing
                    ? .idle : connectionModel.state,
                listingFailure: connectionModel.listingFailure,
                health: connectionModel.health
            ),
            isPausedForLowPowerMode: lowPowerModeMonitor.isLowPowerModeEnabled
                && suggestionSettings.isLowPowerModeAutoDisableEnabled,
            isTerminalApp: false,
            isDisabledIntegratedTerminal: false,
            field: .available
        )
    }

    /// Loads the chosen model again, or the first one there is.
    func retryModel() {
        guard let filename = runtimeModel.selectedModelFilename ?? runtimeModel.availableModels.first?.filename else {
            return
        }
        Task { await runtimeModel.selectModel(filename) }
    }

    func retryEndpoint() {
        let connector = OpenAICompatibleEndpointConnector(settings: suggestionSettings, connection: connectionModel)
        Task { await connector.retry() }
    }
}
