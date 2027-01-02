import Foundation
import Logging

/// File overview:
/// Routes generation requests to the currently selected autocomplete engine.
/// This keeps engine selection in the composition/runtime layer instead of forcing
/// `SuggestionCoordinator` to know about concrete backend types.
@MainActor
final class SuggestionEngineRouter {
    private let suggestionSettings: SuggestionSettingsModel
    private let foundationModelEngine: any SuggestionGenerating
    private let llamaEngine: any SuggestionGenerating
    private let openAICompatibleEngine: any SuggestionGenerating
    private let performanceMetricsStore: PerformanceMetricsStore
    private let qualityMetricsStore: SuggestionQualityMetricsStore
    /// Closure that returns the currently selected llama model filename (e.g. `gemma-4-E2B.i1-Q6_K.gguf`).
    /// A closure instead of a direct `LlamaRuntimeManager` reference keeps the router from depending
    /// on the concrete runtime type — useful for tests that want to fake the model label.
    private let llamaModelNameProvider: @MainActor () -> String?
    private let endpointModelNameProvider: @MainActor () -> String?

    init(
        suggestionSettings: SuggestionSettingsModel,
        foundationModelEngine: any SuggestionGenerating,
        llamaEngine: any SuggestionGenerating,
        performanceMetricsStore: PerformanceMetricsStore,
        qualityMetricsStore: SuggestionQualityMetricsStore,
        llamaModelNameProvider: @escaping @MainActor () -> String?,
        openAICompatibleEngine: (any SuggestionGenerating)? = nil,
        endpointModelNameProvider: @escaping @MainActor () -> String? = { nil }
    ) {
        self.suggestionSettings = suggestionSettings
        self.foundationModelEngine = foundationModelEngine
        self.llamaEngine = llamaEngine
        self.openAICompatibleEngine = openAICompatibleEngine ?? UnavailableSuggestionEngine(
            message: "Configure a local OpenAI-compatible endpoint in Settings."
        )
        self.performanceMetricsStore = performanceMetricsStore
        self.qualityMetricsStore = qualityMetricsStore
        self.llamaModelNameProvider = llamaModelNameProvider
        self.endpointModelNameProvider = endpointModelNameProvider
    }

    func generateSuggestion(for request: SuggestionRequest) async throws -> SuggestionResult {
        try await generateSuggestion(for: request, onPartial: nil)
    }

    func generateSuggestion(
        for request: SuggestionRequest,
        onPartial: (@MainActor (SuggestionResult) -> Void)?
    ) async throws -> SuggestionResult {
        let metadata: Logger.Metadata = [
            "request_id": .string(request.requestID),
            "engine": .string(suggestionSettings.selectedEngine.logLabel)
        ]
        switch suggestionSettings.selectedEngine {
        case .appleIntelligence:
            CotabbyLogger.suggestion.debug("Routing to Apple Intelligence engine", metadata: metadata)
            do {
                let result = try await foundationModelEngine.generateSuggestion(for: request, onPartial: onPartial)
                return finish(result, modelName: "Apple Intelligence")
            } catch SuggestionClientError.unsupportedLanguageOrLocale(let message) {
                // The user can turn the fallback off (Engine & Model → Apple Intelligence). Then an
                // unsupported language simply gets no suggestion, and the local model never loads.
                guard suggestionSettings.isAppleLanguageFallbackEnabled else {
                    CotabbyLogger.suggestion.info(
                        "Apple Intelligence unsupported for locale; fallback is turned off",
                        metadata: metadata.merging(["reason": .string(message)]) { _, new in new }
                    )
                    let result = SuggestionResult(
                        generation: request.generation, rawText: "", text: "", latency: 0,
                        suppressionReason: "appleLanguageUnsupported"
                    )
                    // The coordinator leaves results that carry a suppression reason to the router,
                    // so this is the only place the withheld request can be counted.
                    recordQualityOutcome(result)
                    return result
                }
                CotabbyLogger.suggestion.info(
                    "Apple Intelligence unsupported for locale, falling back to open-source: \(message)",
                    metadata: metadata.merging([
                        "fallback_engine": .string(SuggestionEngineKind.llamaOpenSource.logLabel),
                        "reason": .string(message)
                    ]) { _, new in new }
                )
                return try await generateOpenSourceFallback(
                    for: request,
                    appleFailureMessage: message,
                    onPartial: onPartial
                )
            }
        case .llamaOpenSource:
            CotabbyLogger.suggestion.debug("Routing to open-source llama engine", metadata: metadata)
            return try await generateWithLlama(for: request, onPartial: onPartial)
        case .openAICompatible:
            // The request was built from a settings snapshot; power-source switching can move the
            // live engine to the endpoint in between. Typing history must never leave this Mac, so
            // a request that carries it is dropped rather than sent.
            guard request.historyExamples.isEmpty else {
                CotabbyLogger.suggestion.info("Withheld a request carrying typing history from the endpoint", metadata: metadata)
                return SuggestionResult(
                    generation: request.generation, rawText: "", text: "", latency: 0,
                    suppressionReason: "historyWithheldFromEndpoint"
                )
            }
            CotabbyLogger.suggestion.debug("Routing to OpenAI-compatible endpoint", metadata: metadata)
            let result = try await openAICompatibleEngine.generateSuggestion(for: request, onPartial: onPartial)
            return finish(result, modelName: endpointModelNameProvider() ?? SuggestionEngineKind.openAICompatible.displayLabel)
        }
    }

    /// The llama path shared by the Open Source engine and the Apple Intelligence language
    /// fallback, so both label their metrics with the same loaded model.
    private func generateWithLlama(
        for request: SuggestionRequest,
        onPartial: (@MainActor (SuggestionResult) -> Void)?
    ) async throws -> SuggestionResult {
        let result = try await llamaEngine.generateSuggestion(for: request, onPartial: onPartial)
        return finish(result, modelName: llamaModelNameProvider() ?? "Llama")
    }

    /// Every result an engine actually produced leaves through here, which is what keeps the
    /// performance and quality counters complete regardless of engine or fallback.
    private func finish(_ result: SuggestionResult, modelName: String) -> SuggestionResult {
        recordPerformanceMetric(modelName: modelName, latency: result.latency)
        recordQualityOutcome(result)
        return result
    }

    /// Counts every finished generation plus the engine-attributed suppression reason when the
    /// pipeline emptied the text. The router is the single point that sees every finished result
    /// regardless of engine or fallback, which keeps these counters complete by construction.
    /// Display-time outcomes (shown, seam-guard suppressions, acceptance) are recorded by the
    /// coordinator, the only layer that knows them.
    private func recordQualityOutcome(_ result: SuggestionResult) {
        qualityMetricsStore.recordGenerated()
        if let reason = result.suppressionReason {
            qualityMetricsStore.recordSuppressed(reason: reason)
        }
    }

    /// Persists one (timestamp, model, latency) triple into the rolling ring buffer when the
    /// performance sheet toggle is on. The router is the right home for this seam because it is
    /// the single point that sees a finished `SuggestionResult` and knows which engine produced
    /// it — every backend would otherwise need to take a dependency on the metrics store.
    private func recordPerformanceMetric(modelName: String, latency: TimeInterval) {
        guard suggestionSettings.isPerformanceTrackingEnabled else { return }
        let latencyMs = Int((latency * 1000).rounded())
        performanceMetricsStore.record(modelName: modelName, latencyMs: latencyMs)
    }

    /// Clears backend-local continuation state when the coordinator knows the editing context is
    /// no longer continuous. The router fans this out so switching engines cannot leave stale
    /// state behind.
    func resetCachedGenerationContext() async {
        await foundationModelEngine.resetCachedGenerationContext()
        await llamaEngine.resetCachedGenerationContext()
        await openAICompatibleEngine.resetCachedGenerationContext()
    }

    /// Fans out like the reset, so each backend decides what may outlive the editing context.
    func leaveEditingContext() async {
        await foundationModelEngine.leaveEditingContext()
        await llamaEngine.leaveEditingContext()
        await openAICompatibleEngine.leaveEditingContext()
    }

    /// Forwards the warmup hook only to the currently selected engine. The inactive backend has
    /// no benefit from warming caches the user is not about to hit, and the FM path specifically
    /// allocates a session as a side effect, so we keep that work out of the llama-selected path.
    func prewarm(for request: SuggestionRequest) async {
        switch suggestionSettings.selectedEngine {
        case .appleIntelligence:
            await foundationModelEngine.prewarm(for: request)
        case .llamaOpenSource:
            await llamaEngine.prewarm(for: request)
        case .openAICompatible:
            await openAICompatibleEngine.prewarm(for: request)
        }
    }

    /// Apple Intelligence can reject a request after global availability reports success because
    /// language support is checked against the active request/locale. Falling back here keeps the
    /// coordinator backend-agnostic while giving local models a chance to handle that text.
    private func generateOpenSourceFallback(
        for request: SuggestionRequest,
        appleFailureMessage: String,
        onPartial: (@MainActor (SuggestionResult) -> Void)? = nil
    ) async throws -> SuggestionResult {
        do {
            return try await generateWithLlama(for: request, onPartial: onPartial)
        } catch SuggestionClientError.cancelled {
            throw SuggestionClientError.cancelled
        } catch {
            throw SuggestionClientError.unavailable(
                "\(appleFailureMessage) Open Source fallback also failed: \(error.localizedDescription)"
            )
        }
    }
}

extension SuggestionEngineRouter: SuggestionGenerating {}

extension SuggestionEngineKind {
    /// The `engine` value stamped on log lines. Log filters and the documented `jq` recipes match
    /// on these strings, so they are a contract independent of the persisted `rawValue`.
    var logLabel: String {
        switch self {
        case .appleIntelligence:
            return "apple_intelligence"
        case .llamaOpenSource:
            return "llama"
        case .openAICompatible:
            return "openai_compatible"
        }
    }
}

/// A tiny runtime boundary used when an engine is a product option but not available in the
/// current process. Keeping this as a `SuggestionGenerating` implementation lets app composition
/// pass the same router dependencies on macOS versions that cannot load Apple Intelligence APIs.
@MainActor
final class UnavailableSuggestionEngine: SuggestionGenerating {
    let message: String

    init(message: String) {
        self.message = message
    }

    func generateSuggestion(for request: SuggestionRequest) async throws -> SuggestionResult {
        CotabbyLogger.suggestion.warning("Engine unavailable: \(self.message)")
        throw SuggestionClientError.unavailable(message)
    }

    func resetCachedGenerationContext() async {}
}
