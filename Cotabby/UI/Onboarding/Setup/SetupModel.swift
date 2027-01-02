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
        /// Says whose battery setting a choice made here belongs to.
        let powerSource: PowerSourceMonitor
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

    /// Where "Set up later" was pressed. Back from Try it goes there, not to a page that was never shown.
    private var postponedFrom: SetupStep?
    /// The step an unfinished setup had reached when it had to open on Permissions instead. Continue goes back
    /// there, so nobody chooses an engine twice.
    private var interruptedStep: SetupStep?
    /// The engine in use before a model was chosen here, to go back to if that model never arrives.
    private var engineBeforeModel: EngineBeforeModel?

    private struct EngineBeforeModel {
        let engine: SuggestionEngineKind
        let powerSource: PowerSource
        /// What was saved for that power source, which counts with a separate engine on battery.
        let profile: PowerProfile
    }
    /// Keeps asking for the chosen model until the runtime takes it.
    private var activation: Task<Void, Never>?
    /// What applied when the model was chosen, until the model is in use. From then on another download
    /// finishing must not bring it back.
    private var modelChoice: ModelChoice?

    /// Compared once the download ends, to tell whether the user has chosen something else in Settings since.
    private struct ModelChoice {
        let powerSource: PowerSource
        var profile: PowerProfile
        /// Requests rather than the selected model: with none installed, the runtime takes the first one that
        /// arrives, and nobody chose that one.
        let requests: Int
    }
    /// A closed window waiting for its download. Shared, so that a choice in a newer window ends the wait.
    private static var afterClosing: AnyCancellable?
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
        interruptedAt interruptedStep: SetupStep? = nil,
        isReturningUser: Bool,
        hardware: HardwareCapability = HardwareCapabilityProbe.current(),
        preferredLanguages: [String] = Locale.preferredLanguages,
        onStepChange: @escaping (WelcomeStep) -> Void,
        onFinish: @escaping () -> Void
    ) {
        self.services = services
        self.step = step
        // Setup that opens where it was left was not interrupted, so its steps follow each other as usual.
        self.interruptedStep = interruptedStep.flatMap { $0 > step ? $0 : nil }
        self.isReturningUser = isReturningUser
        self.hardware = hardware
        self.preferredLanguages = preferredLanguages
        self.onStepChange = onStepChange
        self.onFinish = onFinish
        if isReturningUser || max(step, interruptedStep ?? step) > .engineDetails {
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
        if step < .tryIt { postponedFrom = nil }
        if step == .permissions, let interruptedStep {
            self.interruptedStep = nil
            go(to: interruptedStep)
            return
        }
        if let next = step.next(engine: engine) { go(to: next) }
    }

    func goBack() {
        let skippedFrom = step == .tryIt ? postponedFrom : nil
        if let previous = skippedFrom ?? step.previous(engine: engine) { go(to: previous) }
    }

    /// Leaves the engine for Settings. Nothing is downloaded, and an engine that works is never replaced.
    func setUpLater() {
        restoreEngineIfModelIsMissing()
        useAppleIntelligenceIfNothingWorks()
        postponedFrom = step
        go(to: .tryIt)
    }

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
        activation?.cancel()
        Self.afterClosing = nil
        rememberEngine()
        modelTier = tier
        apply(tier)
        rememberModelChoice()
        cancelStartedDownloads(except: chosenModel)
        startDownload()
    }

    /// Goes on with a download that Settings began, without changing whether it runs: one the user paused
    /// there stays paused.
    func adoptDownload(_ tier: OnboardingTemplate) {
        activation?.cancel()
        Self.afterClosing = nil
        rememberEngine()
        modelTier = tier
        apply(tier)
        rememberModelChoice()
    }

    /// Open Source itself is remembered only the first time: after that, choosing a model is what selected it.
    private func rememberEngine() {
        let current = services.settings.selectedEngine
        let source = services.powerSource.source
        // With a separate engine on battery, the other power source had an engine of its own.
        let isOtherProfile = services.settings.isPowerBasedModelSwitchingEnabled && engineBeforeModel?.powerSource != source
        guard engineBeforeModel == nil || current != .llamaOpenSource || isOtherProfile else { return }
        engineBeforeModel = EngineBeforeModel(
            engine: current, powerSource: source, profile: services.settings.powerProfile(for: source)
        )
    }

    /// Choosing a model saves Open Source at once. If its download failed or was cancelled, putting setup off
    /// must not leave someone without the engine that worked before.
    private func restoreEngineIfModelIsMissing() {
        guard let engineBeforeModel, let modelTier else { return }
        switch model(for: modelTier).map(services.downloads.state(for:)) {
        case .downloading, .paused, .downloaded: return
        case .idle, .failed, nil: break
        }
        let choice = modelChoice
        // Something chosen in Settings meanwhile is the newer choice, be it an engine or a model. Requests count
        // here even with a separate engine on battery: picking the model already saved leaves the profile as it
        // was, and staying with a model that is installed does no harm.
        let isStillWanted = choice.map { isNewest($0) && services.runtime.selectionRequestCount == $0.requests } ?? false
        dropChosenModel()
        guard let choice, isStillWanted else { return }
        let settings = services.settings
        if settings.isPowerBasedModelSwitchingEnabled {
            settings.setPowerProfile(engineBeforeModel.profile, for: choice.powerSource)
            // Plugged in or unplugged since: the other profile says what runs now, and setup never changed it.
            guard services.powerSource.source == choice.powerSource else { return }
        }
        guard settings.selectedEngine == .llamaOpenSource else { return }
        settings.selectEngine(engineBeforeModel.engine)
    }

    /// A new install starts on Open Source without a model, which cannot write anything. Someone who skips this
    /// gets Apple Intelligence where it works, since it needs nothing else. Elsewhere the menu asks for a model:
    /// one is a download of a gigabyte or more, which skipping is no go-ahead for.
    private func useAppleIntelligenceIfNothingWorks() {
        // `engine` stays as it is, so Back shows the page that was left.
        guard !isReturningUser, services.appleIntelligence.isAvailable,
              services.settings.selectedEngine == .llamaOpenSource, services.runtime.availableModels.isEmpty,
              !isAModelOnItsWay else { return }
        apply(.everyday, engine: .appleIntelligence)
    }

    /// Whether a model chosen here, before a relaunch or in Settings is still coming in.
    private var isAModelOnItsWay: Bool {
        modelTier != nil || services.downloads.models.contains {
            let state = services.downloads.state(for: $0)
            return state.isDownloading || state.isPaused
        }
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
        // Someone with a working model may have another download in Settings that setup knows nothing about.
        guard services.runtime.availableModels.isEmpty else { return nil }
        return tierBeingDownloaded { tier in
            self.model(for: tier).map(self.services.downloads.state(for:)) ?? .idle
        }.flatMap(model(for:))
    }

    /// The download to go on with when none was chosen in this window: one that is running before one that
    /// is paused or has failed, and never a model this Mac cannot run.
    func tierBeingDownloaded(state: (OnboardingTemplate) -> ModelDownloadState) -> OnboardingTemplate? {
        let tiers = OnboardingTemplate.curatedTiers.filter {
            !OnboardingTemplateRecommender.availability(
                for: $0, hardware: hardware, engine: .llamaOpenSource
            ).isDisabled
        }
        return tiers.first { state($0).isDownloading } ?? tiers.first { state($0).isPaused } ?? tiers.first {
            if case .failed = state($0) { return true }
            return false
        }
    }

    var downloadState: ModelDownloadState? { chosenModel.map(services.downloads.state(for:)) }

    /// Downloads finish on their own time, so the window reports changes here: first the file has to be
    /// noticed on disk, then the model it holds can be put to use.
    func downloadStateChanged(to state: ModelDownloadState?) {
        if case .downloading = state {
            lastDownloadProgress = state?.progressFraction
        }
        // Read again rather than taken from `state`, which can arrive after the download was restarted.
        if let model = chosenModel, !services.downloads.state(for: model).isDownloading,
           !services.downloads.state(for: model).isPaused {
            // It ended. If Settings starts it again, that one is not setup's to cancel.
            startedDownloads.remove(model.id)
        }
        guard state == .downloaded else { return }
        services.downloads.refreshModelStates()
        services.runtime.refreshAvailableModels()
        useChosenModelIfAvailable()
    }

    /// The window is gone, and with it what reports changes here. A download begun in it goes on, so this
    /// listens until that ends and then puts the model to use, unless the user has chosen another since.
    /// Listening costs nothing while a download stays paused, however long that is.
    func windowClosed() {
        guard modelTier != nil, services.settings.selectedEngine == .llamaOpenSource, isDownloadUnfinished else { return }
        Self.afterClosing = services.downloads.objectWillChange
            // The change is announced before it is made.
            .receive(on: DispatchQueue.main)
            .sink { [self] _ in
                guard !isDownloadUnfinished else { return }
                Self.afterClosing = nil
                guard services.settings.selectedEngine == .llamaOpenSource else { return }
                downloadStateChanged(to: downloadState)
            }
    }

    private var isDownloadUnfinished: Bool {
        downloadState?.isDownloading == true || downloadState?.isPaused == true
            // Stopped to be started again, which is about to happen.
            || chosenModel.map { stoppingDownloads.contains($0.id) } == true
    }

    func useChosenModelIfAvailable() {
        guard let modelTier, let modelChoice, let filename = model(for: modelTier)?.filename,
              services.runtime.availableModels.contains(where: { $0.filename == filename }) else { return }
        guard isNewest(modelChoice), saveForPowerSource(filename, modelChoice.powerSource) else { return }
        guard services.runtime.selectedModelFilename != filename else {
            self.modelChoice = nil
            return
        }
        let runtime = services.runtime
        let settings = services.settings
        activation?.cancel()
        // The runtime ignores a choice while it is starting, and choosing Open Source is what starts it, with
        // the model used before. A minute is longer than any model takes to load.
        let requestsBefore = runtime.selectionRequestCount
        activation = Task {
            for _ in 0..<240 {
                // The runtime took a choice, this one or a newer one from Settings. Either way this is done.
                if runtime.selectionRequestCount != requestsBefore {
                    if !Task.isCancelled { self.modelChoice = nil }
                    return
                }
                // Checked first: cancelling wakes the sleep below, and another engine wants no model loaded.
                if Task.isCancelled || settings.selectedEngine != .llamaOpenSource { return }
                await runtime.selectModel(filename)
                if runtime.selectedModelFilename == filename {
                    if !Task.isCancelled { self.modelChoice = nil }
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    private func rememberModelChoice() {
        let source = services.powerSource.source
        modelChoice = ModelChoice(
            powerSource: source, profile: services.settings.powerProfile(for: source),
            requests: services.runtime.selectionRequestCount
        )
    }

    /// With a separate engine on battery the profile tells. Requests do not then: plugging in makes one too.
    private func isNewest(_ choice: ModelChoice) -> Bool {
        let isNewest = services.settings.isPowerBasedModelSwitchingEnabled
            ? services.settings.powerProfile(for: choice.powerSource) == choice.profile
            : services.runtime.selectionRequestCount == choice.requests
        if !isNewest { modelChoice = nil }
        return isNewest
    }

    /// With a separate engine on battery, a finished model belongs to the power source it was chosen on.
    /// Returns whether the model is the one to use now.
    private func saveForPowerSource(_ filename: String, _ source: PowerSource) -> Bool {
        let settings = services.settings
        guard settings.isPowerBasedModelSwitchingEnabled else { return true }
        settings.setPowerProfile(.llama(filename: filename), for: source)
        modelChoice?.profile = settings.powerProfile(for: source)
        // Plugged in or unplugged since: the other profile says what runs now.
        guard services.powerSource.source == source else {
            modelChoice = nil
            return false
        }
        return true
    }

    private func startDownload() {
        guard let model = chosenModel else { return }
        lastDownloadProgress = nil
        if services.downloads.isModelInstalled(filename: model.filename) {
            downloadStateChanged(to: .downloaded)
            return
        }
        let state = services.downloads.state(for: model)
        // Started by `startAgainOnceStopped`.
        if stoppingDownloads.contains(model.id) { return }
        if !state.isDownloading, !state.isPaused { startedDownloads.insert(model.id) }
        services.downloads.download(model)
    }

    /// Another engine is in use now, so a model picked earlier is no longer wanted.
    private func dropChosenModel() {
        modelTier = nil
        modelChoice = nil
        engineBeforeModel = nil
        activation?.cancel()
        cancelStartedDownloads(except: nil)
    }

    /// Another choice was made, so gigabytes of the previous one should not keep coming in.
    private func cancelStartedDownloads(except kept: DownloadableRuntimeModel?) {
        for other in OnboardingTemplate.curatedTiers.compactMap({ model(for: $0) })
        where other.id != kept?.id && startedDownloads.contains(other.id) {
            let state = services.downloads.state(for: other)
            guard state.isDownloading || state.isPaused else { continue }
            startedDownloads.remove(other.id)
            services.downloads.cancel(other)
            if state.isDownloading { startAgainOnceStopped(other) }
        }
    }

    /// Starts a cancelled download again if it was chosen again before it had stopped.
    private func startAgainOnceStopped(_ model: DownloadableRuntimeModel) {
        stoppingDownloads.insert(model.id)
        Task {
            while services.downloads.state(for: model).isDownloading {
                try? await Task.sleep(for: .milliseconds(20))
            }
            stoppingDownloads.remove(model.id)
            if chosenModel?.id == model.id { startDownload() }
        }
    }

    /// With a separate engine on battery, a choice that is not saved for the power source in use is undone.
    private func useEngine(_ engine: SuggestionEngineKind) {
        services.settings.chooseEngine(
            engine, localModel: services.runtime.selectedModelFilename, on: services.powerSource.source
        )
    }

    private func apply(_ tier: OnboardingTemplate) { apply(tier, engine: engine) }

    private func apply(_ tier: OnboardingTemplate, engine: SuggestionEngineKind) {
        let settings = services.settings
        useEngine(engine)
        guard !isReturningUser else { return }
        let plan = OnboardingTemplateRecommender.resolvePlan(for: tier, engine: engine)
        settings.selectWordCountPreset(plan.wordCountPreset)
        settings.setFastModeEnabled(plan.enablesFastMode)
        settings.setMultiLineEnabled(plan.enablesMultiLine)
        settings.setClipboardContextEnabled(plan.enablesClipboardContext)
    }
}
