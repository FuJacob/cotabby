import Combine
import Foundation

/// File overview:
/// What the redesigned setup remembers while its window is open: the step, the engine and model being
/// chosen, and the rules for writing those choices to the settings. The pages only draw this and call it.
///
/// `WelcomeCoordinator` creates one each time the window opens.
@MainActor
final class SetupModel: ObservableObject {
    struct Services {
        let permissions: PermissionManager
        let guidance: PermissionGuidanceController
        let runtime: RuntimeBootstrapModel
        let downloads: ModelDownloadManager
        let settings: SuggestionSettingsModel
        let appleIntelligence: FoundationModelAvailabilityService
        let connection: OpenAICompatibleConnectionModel
    }

    let services: Services
    /// Someone who finished setup before has tuned Cotabby already, so only what they pick here changes.
    let isReturningUser: Bool
    let hardware: HardwareCapability

    @Published private(set) var step: SetupStep
    @Published private(set) var engine: SuggestionEngineKind
    /// The Open Source model chosen here, as one of the three starting points. Choosing one downloads it.
    @Published private(set) var modelTier: OnboardingTemplate?

    private let onStepChange: (WelcomeStep) -> Void
    private let onFinish: () -> Void

    init(
        services: Services,
        startingAt step: SetupStep,
        isReturningUser: Bool,
        hardware: HardwareCapability = HardwareCapabilityProbe.current(),
        onStepChange: @escaping (WelcomeStep) -> Void,
        onFinish: @escaping () -> Void
    ) {
        self.services = services
        self.step = step
        self.isReturningUser = isReturningUser
        self.hardware = hardware
        self.onStepChange = onStepChange
        self.onFinish = onFinish
        if isReturningUser || step > .engineDetails {
            engine = services.settings.selectedEngine
        } else {
            engine = services.appleIntelligence.isAvailable ? .appleIntelligence : .llamaOpenSource
        }
    }

    // Keeps the runner's back-deployed isolated deinit out of it, as in `EndpointEditor`.
    nonisolated deinit {}

    // MARK: - Moving between steps

    /// Granting Accessibility can need a relaunch, so the first step is recorded as well.
    func windowAppeared() { onStepChange(step.stored) }

    func goForward() {
        if let next = step.next(engine: engine) { go(to: next) }
    }

    func goBack() {
        if let previous = step.previous(engine: engine) { go(to: previous) }
    }

    /// Leaves the engine for Settings: nothing is saved or downloaded.
    func setUpLater() { go(to: .tryIt) }

    func finish() { onFinish() }

    private func go(to step: SetupStep) {
        self.step = step
        onStepChange(step.stored)
    }

    // MARK: - Engine and model

    func chooseEngine(_ engine: SuggestionEngineKind) { self.engine = engine }

    /// Continue on the engine step. Only Apple Intelligence is complete at this point; the others are saved
    /// once they have a model or a connected endpoint.
    func confirmEngine() {
        if engine == .appleIntelligence { apply(.everyday) }
        goForward()
    }

    /// Continue after connecting an endpoint.
    func confirmEndpoint() {
        apply(.everyday)
        goForward()
    }

    /// Picking a model is the user's go-ahead for a download of a gigabyte or more, so this is the only
    /// place setup starts one.
    func chooseModel(_ tier: OnboardingTemplate) {
        modelTier = tier
        apply(tier)
        startDownload()
    }

    func retryDownload() { startDownload() }

    func model(for tier: OnboardingTemplate) -> DownloadableRuntimeModel? {
        OnboardingTemplateRecommender.resolvePlan(for: tier, engine: .llamaOpenSource).modelToDownload
    }

    /// The model picked here or, after a relaunch, one whose download was started here before.
    var chosenModel: DownloadableRuntimeModel? {
        guard engine == .llamaOpenSource else { return nil }
        if let modelTier { return model(for: modelTier) }
        return OnboardingTemplate.curatedTiers.lazy.compactMap(model(for:)).first {
            switch self.services.downloads.state(for: $0) {
            case .downloading, .paused, .failed: true
            case .idle, .downloaded: false
            }
        }
    }

    var downloadState: ModelDownloadState? { chosenModel.map(services.downloads.state(for:)) }

    /// Downloads finish on their own time, so the window reports changes here: first the file has to be
    /// noticed on disk, then the model it holds can be put to use.
    func downloadStateChanged(to state: ModelDownloadState?) {
        guard state == .downloaded else { return }
        services.downloads.refreshModelStates()
        services.runtime.refreshAvailableModels()
        useChosenModelIfAvailable()
    }

    func useChosenModelIfAvailable() {
        guard let modelTier, let filename = model(for: modelTier)?.filename,
              services.runtime.availableModels.contains(where: { $0.filename == filename }),
              services.runtime.selectedModelFilename != filename else { return }
        let runtime = services.runtime
        Task { await runtime.selectModel(filename) }
    }

    private func startDownload() {
        guard let model = chosenModel else { return }
        if services.downloads.isModelInstalled(filename: model.filename) {
            downloadStateChanged(to: .downloaded)
        } else {
            services.downloads.download(model)
        }
    }

    private func apply(_ tier: OnboardingTemplate) {
        let settings = services.settings
        settings.selectEngine(engine)
        guard !isReturningUser else { return }
        let plan = OnboardingTemplateRecommender.resolvePlan(for: tier, engine: engine)
        settings.selectWordCountPreset(plan.wordCountPreset)
        settings.setFastModeEnabled(plan.enablesFastMode)
        settings.setMultiLineEnabled(plan.enablesMultiLine)
        settings.setClipboardContextEnabled(plan.enablesClipboardContext)
    }
}
