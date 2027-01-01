import SwiftUI

/// Watches everything that decides whether real suggestions can appear, and hands the answer to a page.
/// Try it and Done both need it, and neither should have to observe six services itself.
struct SetupReadinessReader<Content: View>: View {
    @ObservedObject private var model: SetupModel
    @ObservedObject private var permissions: PermissionManager
    @ObservedObject private var runtime: RuntimeBootstrapModel
    @ObservedObject private var downloads: ModelDownloadManager
    @ObservedObject private var settings: SuggestionSettingsModel
    @ObservedObject private var appleIntelligence: FoundationModelAvailabilityService
    @ObservedObject private var connection: OpenAICompatibleConnectionModel
    @StateObject private var lowPower = LowPowerModeMonitor()
    private let content: (SetupReadiness) -> Content

    init(model: SetupModel, @ViewBuilder content: @escaping (SetupReadiness) -> Content) {
        self.model = model
        permissions = model.services.permissions
        runtime = model.services.runtime
        downloads = model.services.downloads
        settings = model.services.settings
        appleIntelligence = model.services.appleIntelligence
        connection = model.services.connection
        self.content = content
    }

    var body: some View {
        let status = CotabbyStatusServices(
            permissionManager: permissions, runtimeModel: runtime, suggestionSettings: settings,
            connectionModel: connection, appleIntelligence: appleIntelligence, lowPowerModeMonitor: lowPower
        )
        content(SetupReadiness(input: status.everywhereInput, download: model.downloadState))
    }
}

extension SuggestionSettingsModel {
    var setupTryItKeys: SetupTryItKeys {
        SetupTryItKeys(
            shortcuts: .init(acceptWord: acceptanceBinding, acceptEntireSuggestion: fullAcceptanceShortcut),
            granularity: acceptanceGranularity,
            addsSpace: addSpaceAfterAccept
        )
    }

    /// Resetting skips the recorder's check, so it is not offered while the key that turns Cotabby on and off
    /// has the default: that key would win. The two accept keys sort out a clash between themselves.
    var canResetAcceptWordInSetup: Bool {
        !isAcceptanceShortcutDefault && !isToggleKey(.defaultAcceptWord)
    }

    var canResetAcceptAllInSetup: Bool {
        !isFullAcceptanceShortcutDefault && !isToggleKey(.defaultAcceptEntireSuggestion)
    }

    private func isToggleKey(_ binding: SuggestionShortcutBindingSettings) -> Bool {
        globalToggleBinding.matches(keyCode: binding.keyCode, modifiers: binding.modifiers)
    }
}
