import Foundation
@testable import Cotabby

/// The real services behind the settings pages, each pointed at an empty place of its own, so drawing or
/// changing a page in a test cannot touch the developer's settings, models, history or Keychain.
@MainActor
enum SettingsServicesFixture {
    static func make(
        directory: URL,
        accessibility: AccessibilityGrant = .full,
        appleIntelligence: FoundationModelAvailabilityState = .available,
        endpointAnswers: Bool = false
    ) throws -> SettingsServices {
        let defaults = IsolatedUserDefaults.make()
        let settings = SuggestionSettingsModel(configuration: .standard, userDefaults: defaults)
        let permissions = PermissionManager(readAccessibilityGrant: { accessibility }, requestPostEventAccess: {})
        let manager = try GatedModelLoader().makeManager(in: directory, filenames: [])
        let status = CotabbyStatusServices(
            permissionManager: permissions,
            runtimeModel: RuntimeBootstrapModel(runtimeManager: manager, userDefaults: defaults),
            suggestionSettings: settings,
            connectionModel: OpenAICompatibleConnectionModel(client: endpointClient(answers: endpointAnswers)),
            appleIntelligence: FoundationModelAvailabilityService(
                provider: FakeFoundationModelAvailabilityProvider(current: appleIntelligence)
            ),
            lowPowerModeMonitor: LowPowerModeMonitor()
        )
        return TestLifetime.retain(SettingsServices(
            status: status,
            powerSourceMonitor: PowerSourceMonitor(),
            permissionGuidanceController: PermissionGuidanceController(permissionManager: permissions),
            modelDownloadManager: ModelDownloadManager(runtimeDirectoryURL: directory, searchDirectories: [directory]),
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

    /// Opening Engine asks the approved endpoint for its models. Nothing here reaches a network: requests
    /// either fail at once or get a list with one model.
    private static func endpointClient(answers: Bool) -> OpenAICompatibleAPIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [answers ? OneModelURLProtocol.self : OfflineURLProtocol.self]
        return OpenAICompatibleAPIClient(session: URLSession(configuration: configuration))
    }
}

final class OfflineURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost)) }
    override func stopLoading() {}
}

final class OneModelURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(
                  url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"]
              ) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"data":[{"id":"gemma3:4b"}]}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
