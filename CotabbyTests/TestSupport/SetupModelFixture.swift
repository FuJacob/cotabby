import Foundation
@testable import Cotabby

/// Setup on top of `SettingsServicesFixture`, so no test touches real settings, models or permissions.
@MainActor
enum SetupModelFixture {
    static func make(
        directory: URL,
        step: SetupStep = .hello,
        isReturningUser: Bool = false,
        accessibility: AccessibilityGrant = .full,
        appleIntelligence: FoundationModelAvailabilityState = .available,
        endpointAnswers: Bool = false,
        memoryGigabytes: UInt64 = 16,
        onStepChange: @escaping (WelcomeStep) -> Void = { _ in },
        onFinish: @escaping () -> Void = {}
    ) throws -> SetupModel {
        let services = try SettingsServicesFixture.make(
            directory: directory, accessibility: accessibility,
            appleIntelligence: appleIntelligence, endpointAnswers: endpointAnswers
        )
        return TestLifetime.retain(SetupModel(
            services: .init(
                permissions: services.permissions, guidance: services.permissionGuidanceController,
                runtime: services.runtime, downloads: services.modelDownloadManager,
                settings: services.settings, appleIntelligence: services.appleIntelligence,
                connection: services.connection, powerSource: services.powerSourceMonitor
            ),
            startingAt: step,
            isReturningUser: isReturningUser,
            hardware: HardwareCapability(physicalMemoryBytes: memoryGigabytes * 1_073_741_824),
            onStepChange: onStepChange,
            onFinish: onFinish
        ))
    }
}
