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

    /// How far the download had got when it last reported, since a failed one no longer says.
    @Published private(set) var lastDownloadProgress: Double?

    private let preferredLanguages: [String]
    private let onStepChange: (WelcomeStep) -> Void
    private let onFinish: () -> Void
    /// Downloads this setup started, so changing the choice never cancels one begun in Settings.
    private var startedDownloads: Set<DownloadableRuntimeModel.ID> = []
    /// Cancelled here. Stopping takes a moment, and a download ignores a new start until it has stopped.
    private var stoppingDownloads: Set<DownloadableRuntimeModel.ID> = []

    init(
        services: Services,
        startingAt step: SetupStep,
        isReturningUser: Bool,
        hardware: HardwareCapability = HardwareCapabilityProbe.current(),
        preferredLanguages: [String] = Locale.preferredLanguages,
        onStepChange: @escaping (WelcomeStep) -> Void,
        onFinish: @escaping () -> Void
    ) {
        self.services = services
        self.step = step
        self.isReturningUser = isReturningUser
        self.hardware = hardware
        self.preferredLanguages = preferredLanguages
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

    func finish() {
        startWithMacLanguages()
        onFinish()
    }

    /// Someone new who has not chosen languages starts with the Mac's own instead of English alone.
    private func startWithMacLanguages() {
        let settings = services.settings
        guard !isReturningUser, settings.responseLanguages == LanguageCatalog.defaultLanguages else { return }
        settings.setLanguages(MacLanguages.responseLanguages(preferred: preferredLanguages))
    }

    private func go(to step: SetupStep) {
        self.step = step
        onStepChange(step.stored)
    }

    // MARK: - Engine and model

    func chooseEngine(_ engine: SuggestionEngineKind) { self.engine = engine }

    /// Continue on the engine step. Only Apple Intelligence is complete at this point; the others are saved
    /// once they have a model or a connected endpoint.
    func confirmEngine() {
        if engine == .appleIntelligence {
            apply(.everyday)
            dropChosenModel()
        }
        goForward()
    }

    /// Continue after connecting an endpoint.
    func confirmEndpoint() {
        apply(.everyday)
        dropChosenModel()
        goForward()
    }

    /// Picking a model is the user's go-ahead for a download of a gigabyte or more, so this is the only
    /// place setup starts one.
    func chooseModel(_ tier: OnboardingTemplate) {
        modelTier = tier
        apply(tier)
        cancelStartedDownloads(except: chosenModel)
        startDownload()
    }

    func retryDownload() { startDownload() }

    func model(for tier: OnboardingTemplate) -> DownloadableRuntimeModel? {
        OnboardingTemplateRecommender.resolvePlan(for: tier, engine: .llamaOpenSource).modelToDownload
    }

    /// The model picked here or, after a relaunch, one whose download was started here before.
    var chosenModel: DownloadableRuntimeModel? {
        // After the engine pages, what counts is the engine in use: "Set up later" leaves `engine` on one
        // that was looked at but never saved.
        let engineInUse = step >= .tryIt ? services.settings.selectedEngine : engine
        guard engineInUse == .llamaOpenSource else { return nil }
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
        // Chosen again while its cancelled download was still stopping.
        if state == .idle, let model = chosenModel, stoppingDownloads.contains(model.id) { startDownload() }
        if case .downloading = state { lastDownloadProgress = state?.progressFraction }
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
        lastDownloadProgress = nil
        if services.downloads.isModelInstalled(filename: model.filename) {
            downloadStateChanged(to: .downloaded)
            return
        }
        let state = services.downloads.state(for: model)
        // Started by `downloadStateChanged` once it has stopped.
        if stoppingDownloads.contains(model.id), state.isDownloading { return }
        stoppingDownloads.remove(model.id)
        if !state.isDownloading, !state.isPaused { startedDownloads.insert(model.id) }
        services.downloads.download(model)
    }

    /// Another engine is in use now, so a model picked earlier is no longer wanted.
    private func dropChosenModel() {
        modelTier = nil
        cancelStartedDownloads(except: nil)
    }

    /// Another choice was made, so gigabytes of the previous one should not keep coming in.
    private func cancelStartedDownloads(except kept: DownloadableRuntimeModel?) {
        for other in OnboardingTemplate.curatedTiers.compactMap({ model(for: $0) })
        where other.id != kept?.id && startedDownloads.contains(other.id) {
            let state = services.downloads.state(for: other)
            guard state.isDownloading || state.isPaused else { continue }
            startedDownloads.remove(other.id)
            if state.isDownloading { stoppingDownloads.insert(other.id) }
            services.downloads.cancel(other)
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
