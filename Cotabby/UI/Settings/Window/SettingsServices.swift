import Foundation

/// File overview:
/// Everything the redesigned settings pages read and change. `SettingsCoordinator` builds it once from
/// the app's dependency graph and each page takes the parts it needs, so adding a page does not mean
/// threading another service through the window.
@MainActor
struct SettingsServices {
    let status: CotabbyStatusServices
    let powerSourceMonitor: PowerSourceMonitor
    let permissionGuidanceController: PermissionGuidanceController
    let modelDownloadManager: ModelDownloadManager
    let huggingFaceSearchService: HuggingFaceSearchService
    let performanceMetricsStore: PerformanceMetricsStore
    let qualityMetricsStore: SuggestionQualityMetricsStore
    let systemMetricsStore: SystemMetricsStore
    let typingHistoryStore: TypingHistoryStore
    let checkForUpdates: () -> Void
    let showWelcome: () -> Void
    let clearEmojiHistory: () -> Void
    let quit: () -> Void

    var settings: SuggestionSettingsModel { status.suggestionSettings }
    var permissions: PermissionManager { status.permissionManager }
    var runtime: RuntimeBootstrapModel { status.runtimeModel }
    var connection: OpenAICompatibleConnectionModel { status.connectionModel }
    var appleIntelligence: FoundationModelAvailabilityService { status.appleIntelligence }
}
