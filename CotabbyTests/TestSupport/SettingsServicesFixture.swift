import Foundation
@testable import Cotabby

/// The real services behind the settings pages, each pointed at an empty place of its own, so drawing or
/// changing a page in a test cannot touch the developer's settings, models, history or Keychain.
@MainActor
enum SettingsServicesFixture {
    static func make(
        directory: URL,
        accessibility: AccessibilityGrant = .full,
        appleIntelligence: FoundationModelAvailabilityState = .available
    ) throws -> SettingsServices {
        let defaults = IsolatedUserDefaults.make()
        let settings = SuggestionSettingsModel(configuration: .standard, userDefaults: defaults)
        let permissions = PermissionManager(readAccessibilityGrant: { accessibility }, requestPostEventAccess: {})
        let manager = try GatedModelLoader().makeManager(in: directory, filenames: [])
        let status = CotabbyStatusServices(
            permissionManager: permissions,
            runtimeModel: RuntimeBootstrapModel(runtimeManager: manager, userDefaults: defaults),
            suggestionSettings: settings,
            connectionModel: OpenAICompatibleConnectionModel(client: OpenAICompatibleAPIClient()),
            appleIntelligence: FoundationModelAvailabilityService(
                provider: FakeFoundationModelAvailabilityProvider(current: appleIntelligence)
            ),
            lowPowerModeMonitor: LowPowerModeMonitor()
        )
        return TestLifetime.retain(SettingsServices(
            status: status,
            permissionGuidanceController: PermissionGuidanceController(permissionManager: permissions),
            modelDownloadManager: ModelDownloadManager(runtimeDirectoryURL: directory),
            huggingFaceSearchService: HuggingFaceSearchService(
                searchModels: { _, _, _ in throw CancellationError() },
                fetchRepoFiles: { _ in throw CancellationError() }
            ),
            performanceMetricsStore: PerformanceMetricsStore(userDefaults: defaults),
            qualityMetricsStore: SuggestionQualityMetricsStore(userDefaults: defaults),
            systemMetricsStore: SystemMetricsStore(sampler: { SystemResourceSampler.sample() }, gpuSampler: { .unavailable }),
            typingHistoryStore: TypingHistoryStore(userDefaults: defaults, loadsArchive: false),
            checkForUpdates: {}, showWelcome: {}, clearEmojiHistory: {}, quit: {}
        ))
    }
}
