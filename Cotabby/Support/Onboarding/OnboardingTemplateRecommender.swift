import Foundation

/// File overview:
/// Pure rules that turn an `OnboardingTemplate` into a concrete plan and decide which templates to
/// recommend, warn about, or disable on a given Mac. All functions are deterministic over their
/// inputs (`HardwareCapability`, Apple Intelligence availability) so the onboarding UI can stay a
/// thin renderer and the decisions can be unit-tested without a host.
enum OnboardingTemplateRecommender {
    /// Below this much memory, the Powerful tier's model leaves too little headroom and is disabled
    /// rather than offered as a trap. The base-model tiers are far smaller than the old ~5 GB models,
    /// so the floor is 8: only sub-8 GB Macs (effectively pre-Apple-Silicon) are excluded, while every
    /// 8 GB+ machine may run it. Sizes for the copy are read from the catalog, not hardcoded here.
    static let powerfulDisableBelowGigabytes = 8.0
    /// Between the disable floor and this ceiling, Powerful is allowed but flagged as potentially slow
    /// under memory pressure from other apps. 16 GB and up is treated as comfortable.
    static let powerfulWarnBelowGigabytes = 16.0
    /// Below this, the Everyday open-source tier is flagged as potentially slow, and it is also the
    /// cutoff below which Quick becomes the recommended default. Only relevant when Apple Intelligence
    /// is unavailable; the Apple Intelligence path has no per-tier memory cost.
    static let everydayWarnBelowGigabytes = 8.0

    /// Resolves the model and behavior flags for a template under an explicitly chosen engine.
    ///
    /// The user picks the engine at the top of the onboarding step, independently of the tier, so a
    /// tier only contributes its behavior flags. Only Open Source maps a tier to a local GGUF:
    /// Apple Intelligence uses the system model and "Server or API" uses whatever the connected
    /// server serves, so neither downloads anything. Gating on Open Source (rather than "not Apple")
    /// matters: picking a tier for a server must never start a multi-gigabyte download.
    static func resolvePlan(
        for template: OnboardingTemplate,
        engine: SuggestionEngineKind
    ) -> ResolvedTemplatePlan {
        let model: DownloadableRuntimeModel? =
            engine == .llamaOpenSource
            ? downloadableModel(filename: template.openSourceModelFilename)
            : nil

        return ResolvedTemplatePlan(
            engine: engine,
            modelToDownload: model,
            wordCountPreset: template.wordCountPreset,
            enablesFastMode: template.enablesFastMode,
            enablesMultiLine: template.enablesMultiLine,
            enablesClipboardContext: template.enablesClipboardContext
        )
    }

    /// The plan the wizard actually applies, which differs from the template's own plan in one case:
    /// a returning user on the Custom path with the Open Source engine keeps the local model they
    /// already selected instead of the template default. The wizard deliberately writes no settings
    /// for that user, so the plan has to describe what they keep, or the done-step status and model
    /// activation would talk about a model that was never chosen. A current model that is not in
    /// the catalog (a manually added GGUF) cannot be expressed as a download, so it falls back to
    /// the template's plan.
    static func resolvePlan(
        for template: OnboardingTemplate,
        engine: SuggestionEngineKind,
        isReturningUser: Bool,
        currentModelFilename: String?
    ) -> ResolvedTemplatePlan {
        let base = resolvePlan(for: template, engine: engine)
        guard
            template == .custom,
            isReturningUser,
            engine == .llamaOpenSource,
            let currentModelFilename,
            currentModelFilename != base.modelToDownload?.filename,
            let currentModel = downloadableModel(filename: currentModelFilename)
        else {
            return base
        }
        return ResolvedTemplatePlan(
            engine: base.engine,
            modelToDownload: currentModel,
            wordCountPreset: base.wordCountPreset,
            enablesFastMode: base.enablesFastMode,
            enablesMultiLine: base.enablesMultiLine,
            enablesClipboardContext: base.enablesClipboardContext
        )
    }

    /// Whether the template step's primary button is enabled. With no tier chosen (`selectedPlan`
    /// is nil) it always is: the button reads "Set up later" and applies the neutral Custom path.
    /// With a tier chosen, Apple Intelligence is immediately ready; Open Source waits until that
    /// tier's model download is at least underway (it finishes in the background); and "Server or
    /// API" waits until a provider is connected with a model chosen (`endpointIsReady`, from
    /// `OnboardingEndpointSetupRules.isEndpointReady`). Either way the user cannot reach the end of
    /// onboarding with an engine that has nothing to generate with.
    static func canContinueFromTemplateStep(
        selectedPlan: ResolvedTemplatePlan?,
        modelDownloadState: ModelDownloadState?,
        endpointIsReady: Bool
    ) -> Bool {
        guard let selectedPlan else {
            return true
        }
        switch selectedPlan.engine {
        case .appleIntelligence:
            return true
        case .openAICompatible:
            return endpointIsReady
        case .llamaOpenSource:
            guard let modelDownloadState else {
                return false
            }
            return modelDownloadState == .downloaded || modelDownloadState.isDownloading
        }
    }

    /// Why the template step's Continue is disabled, shown under the button. Only reachable with a
    /// tier chosen whose engine is not ready yet, so the copy names the one thing left to do.
    static func templateStepBlockedHint(engine: SuggestionEngineKind) -> String {
        switch engine {
        case .openAICompatible:
            return "Connect a provider to continue."
        case .appleIntelligence, .llamaOpenSource:
            return "Hang on while your model starts downloading."
        }
    }

    /// Whether a template should be recommended, disabled, or warned about under the chosen engine.
    ///
    /// Apple Intelligence and "Server or API" have no per-tier download, so every tier is available
    /// there. The hardware disable/warn rules only apply to the Open Source engine, where each tier
    /// is a local model of a specific size.
    static func availability(
        for template: OnboardingTemplate,
        hardware: HardwareCapability,
        engine: SuggestionEngineKind
    ) -> OnboardingTemplateAvailability {
        let gigabytes = hardware.physicalMemoryGigabytes
        let recommended = recommendedTemplate(hardware: hardware, engine: engine)

        var isDisabled = false
        var warning: String?

        if engine == .llamaOpenSource {
            switch template {
            case .quick:
                break
            case .everyday, .custom:
                if gigabytes < everydayWarnBelowGigabytes {
                    warning = "Uses a \(modelSizeLabel(for: template)) model, which may run slowly on this Mac."
                }
            case .powerful:
                if gigabytes < powerfulDisableBelowGigabytes {
                    isDisabled = true
                    warning = "Needs more memory than this Mac has (uses a \(modelSizeLabel(for: template)) model)."
                } else if gigabytes < powerfulWarnBelowGigabytes {
                    warning = "Uses a \(modelSizeLabel(for: template)) model; may run slowly with less than 16 GB of memory."
                }
            }
        }

        return OnboardingTemplateAvailability(
            isRecommended: template == recommended,
            isDisabled: isDisabled,
            warning: warning
        )
    }

    /// The single tier to highlight as the safe default under the chosen engine. Apple Intelligence
    /// and "Server or API" have no local size cost (the model runs in the OS or on the server), so
    /// Everyday is the obvious balance; on Open Source we keep low-memory Macs on Quick and everyone
    /// else on Everyday. Powerful is never the default — it is an opt-in for users who deliberately
    /// want the big model.
    static func recommendedTemplate(
        hardware: HardwareCapability,
        engine: SuggestionEngineKind
    ) -> OnboardingTemplate {
        if engine != .llamaOpenSource {
            return .everyday
        }
        if hardware.physicalMemoryGigabytes < everydayWarnBelowGigabytes {
            return .quick
        }
        return .everyday
    }

    private static func downloadableModel(filename: String) -> DownloadableRuntimeModel? {
        RuntimeModelCatalog.downloadableModels.first { $0.filename == filename }
    }

    /// Human-readable size of the GGUF a template installs, read from the catalog so warning copy stays
    /// in sync with the actual model instead of a hardcoded number. Falls back to a generic phrase if
    /// the filename is missing from the catalog.
    private static func modelSizeLabel(for template: OnboardingTemplate) -> String {
        downloadableModel(filename: template.openSourceModelFilename)?.approximateSizeLabel ?? "local"
    }
}
