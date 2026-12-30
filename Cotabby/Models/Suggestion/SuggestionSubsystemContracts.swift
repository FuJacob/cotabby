import Combine
import CoreGraphics
import Foundation

/// File overview:
/// Defines the behavior-shaped contracts that `SuggestionCoordinator` depends on.
///
/// These protocols are intentionally narrow. The goal is not "abstract everything"; the goal is
/// to describe the coordinator's collaborators by the capabilities it actually needs:
/// permission reads, focus snapshots, input events, suggestion generation, text insertion, and
/// legacy visual-context lifecycle callbacks.
///
/// This is a high-leverage maintainability move because `SuggestionCoordinator` is the app's
/// largest orchestration type. Depending on contracts instead of concrete classes makes the data
/// flow easier to understand today and gives a natural seam for tests later without changing
/// runtime behavior now.
@MainActor
protocol SuggestionPermissionProviding: AnyObject {
    var accessibilityGranted: Bool { get }
    var screenRecordingGranted: Bool { get }
    var accessibilityGrantedPublisher: AnyPublisher<Bool, Never> { get }
    var screenRecordingGrantedPublisher: AnyPublisher<Bool, Never> { get }
}

/// Supplies the initial Low Power Mode value separately from its changes-only stream.
@MainActor
protocol SuggestionLowPowerModeProviding: AnyObject {
    var isLowPowerModeEnabled: Bool { get }
    var lowPowerModeChanges: AnyPublisher<Bool, Never> { get }
}

@MainActor
protocol SuggestionFocusProviding: AnyObject {
    var snapshot: FocusSnapshot { get }
    var snapshotPublisher: AnyPublisher<FocusSnapshot, Never> { get }
    /// Milliseconds since the provider last completed a full AX capture, or `nil` when unknown.
    /// Each capture is a synchronous multi-IPC Accessibility walk, so hot-path consumers use this
    /// to skip a redundant capture that another caller performed moments earlier.
    var millisecondsSinceLastCapture: Int? { get }

    func refreshNow()

    /// Hint that Cotabby just mutated the focused field itself (synthetic insert or replace), so
    /// provider-side caches built from pre-mutation reads must not serve the next capture.
    /// Providers without such caches use the default no-op.
    func invalidateTransientCaretCaches()
}

extension SuggestionFocusProviding {
    /// Conservative default: age unknown, so `refreshIfStale` always refreshes. Production
    /// providers report a real age; test fakes can ignore freshness entirely.
    var millisecondsSinceLastCapture: Int? { nil }

    /// Default: nothing cached, nothing to invalidate.
    func invalidateTransientCaretCaches() {}

    /// Refreshes only when the last capture is older than `maxAgeMilliseconds`. The suggestion
    /// pipeline performs several captures per keystroke (host-publish poll, post-debounce check,
    /// result apply); when two of those land within one debounce window the second read cannot
    /// observe anything the first missed, so paying another synchronous AX walk buys nothing.
    func refreshIfStale(maxAgeMilliseconds: Int) {
        if let age = millisecondsSinceLastCapture, age <= maxAgeMilliseconds {
            return
        }

        refreshNow()
    }
}

@MainActor
protocol SuggestionInputMonitoring: AnyObject {
    var onEvent: ((CapturedInputEvent) -> Bool)? { get set }
    var onSuppressedSyntheticInput: (() -> Void)? { get set }

    /// Fail-open preflight for the active accept tap. The tap only routes a matching key into the
    /// coordinator when this closure returns `true` at event time. The coordinator still performs
    /// full session validation before the tap consumes the original key.
    var shouldConsumeAcceptKeyProvider: @MainActor @Sendable () -> Bool { get set }

    /// Drives the lifecycle of the active accept-key tap. The coordinator turns this on while
    /// a suggestion overlay is visible and off otherwise, so Cotabby only sits in the synchronous
    /// keystroke path during the brief windows it actually needs to consume the accept key.
    func setAcceptInterceptionActive(_ active: Bool)
}

/// The inline-command features' (emoji picker and macro preview) slice of the input monitor. Kept
/// separate from `SuggestionInputMonitoring` so the suggestion coordinator stays unaware of inline
/// command concerns and vice versa, even though one `InputMonitor` satisfies both.
@MainActor
protocol InlineCommandInputIntercepting: AnyObject {
    /// Per-key consume decision consulted by the active tap while an inline capture is open. The
    /// owning controller computes the decision during the observer pass and this closure returns
    /// it. A single slot: `InlineCommandCoordinator` installs it and routes between features.
    var inlineCommandKeyDecider: (@MainActor (InputMonitorKeyEvent) -> InputMonitorAcceptTapDecision)? { get set }

    /// Keeps the active tap installed while an inline capture is open (parallel to the suggestion
    /// overlay's `setAcceptInterceptionActive`).
    func setCaptureInterceptionActive(_ active: Bool)

    /// True when the key matches the user's configured word-accept binding. Inline captures commit
    /// on this key so their commit stays consistent with accepting a suggestion word.
    func isWordAcceptKey(_ keyEvent: InputMonitorKeyEvent) -> Bool
}

/// Read-only access to the user's typing history for the suggestion pipeline.
///
/// Both answers are empty for the endpoint engine: history stays on this Mac, so it may only shape
/// requests handled by Apple Intelligence or the in-process model. Implementations also return
/// nothing while the user has history turned off, so callers never need to check settings.
@MainActor
protocol SuggestionHistoryProviding: AnyObject {
    /// Short passages of the user's past writing that resemble the current field, best first.
    func historyExamples(for context: FocusedInputContext, engine: SuggestionEngineKind) -> [String]
    /// Exact text to insert when history is confident how the current phrase ends, else nil.
    func phraseContinuation(for request: SuggestionRequest, engine: SuggestionEngineKind) -> String?
}

@MainActor
protocol SuggestionGenerating: AnyObject {
    func generateSuggestion(for request: SuggestionRequest) async throws -> SuggestionResult
    /// Streaming variant: `onPartial` receives cumulative, already-normalized partial results on
    /// the main actor while the engine decodes, so ghost text can render after the first words
    /// instead of waiting for the full completion. The returned result remains the authoritative
    /// final answer; partials are best-effort hints the renderer may coalesce or drop. Engines
    /// that cannot stream rely on the default, which degrades to the single-shot path.
    func generateSuggestion(
        for request: SuggestionRequest,
        onPartial: (@MainActor (SuggestionResult) -> Void)?
    ) async throws -> SuggestionResult
    /// Clears backend-local continuation state when the focused editing context is no longer
    /// continuous. Stateless engines may implement this as a no-op.
    func resetCachedGenerationContext() async
    /// Called instead of `resetCachedGenerationContext` when the user moved to another field or the
    /// current one is briefly unusable (text is selected), so the same text may well come next.
    /// Drops what must not cross editing contexts and may keep what is checked before every reuse.
    /// Defaults to a full reset.
    func leaveEditingContext() async
    /// Best-effort warmup hook the coordinator calls after focus arrives on an editable surface.
    /// Apple Foundation Models primes its session here, and the llama engine prefills the new
    /// field's prompt KV (the native cache holds one prompt, so another field's replaces it and without
    /// this the first suggestion in every field pays the full cold prompt decode). Failures are
    /// intentionally swallowed by implementations because prewarming is opportunistic.
    func prewarm(for request: SuggestionRequest) async
}

extension SuggestionGenerating {
    func leaveEditingContext() async {
        await resetCachedGenerationContext()
    }

    func prewarm(for request: SuggestionRequest) async {}

    func generateSuggestion(
        for request: SuggestionRequest,
        onPartial: (@MainActor (SuggestionResult) -> Void)?
    ) async throws -> SuggestionResult {
        try await generateSuggestion(for: request)
    }
}

/// Behavior-shaped view of the llama runtime that `LlamaSuggestionEngine` depends on: generate,
/// prefill, and drop the native KV cache. Extracted so the engine's failure handling — in
/// particular the invariant that a *cancelled* generation must NOT reset the cache, because
/// resetting it on every superseded keystroke forces each keystroke to re-decode the whole prompt —
/// can be unit-tested against a fake runtime instead of loading a real model.
/// `LlamaRuntimeManager` is the production conformer.
@MainActor
protocol LlamaRuntimeGenerating: AnyObject {
    /// `onPartialRawText`, when non-nil, receives the cumulative raw completion after each sampled
    /// token, called from the decode thread (hence `@Sendable`); callers own hopping to their actor.
    /// The returned output's text is still the authoritative final completion, and its confidence
    /// fields describe the whole generation (partials are pre-gate by nature).
    func generate(
        prompt: String,
        options: LlamaGenerationOptions,
        onPartialRawText: (@Sendable (String) -> Void)?
    ) async throws -> LlamaGenerationOutput
    func resetPromptCache()
    /// Decodes `prompt` into the native prompt cache without sampling any tokens, so the next
    /// `generate` whose prompt extends this one only decodes the typed delta. Best-effort warmup:
    /// callers treat failures as "no cache primed", never as a user-facing error.
    func prefill(prompt: String, options: LlamaGenerationOptions) async throws
}

@MainActor
protocol SuggestionSettingsProviding: AnyObject {
    var snapshot: SuggestionSettingsSnapshot { get }
    var snapshotPublisher: AnyPublisher<SuggestionSettingsSnapshot, Never> { get }
    /// Remembers a word the user took back from an automatic fix, so it no longer counts as a typo.
    func keepSpelling(_ word: String)
}

@MainActor
protocol ClipboardContextProviding: AnyObject {
    func currentContext() -> String?
    var currentChangeCount: Int { get }
}

@MainActor
protocol ClipboardRelevanceFiltering: AnyObject {
    /// Returns `clipboard` when it should be injected into the prompt, or `nil` to drop it.
    ///
    /// `precedingText` should be the same bounded window the downstream distiller will see,
    /// so the relevance gate and per-line distillation evaluate overlap consistently.
    func filter(
        clipboard: String?,
        pasteboardChangeCount: Int,
        precedingText: String
    ) -> String?
}

@MainActor
protocol SuggestionInserting: AnyObject {
    var lastErrorMessage: String? { get }

    /// Types `suggestion` into the focused field. `target` is the app whose field the caller just
    /// validated; the inserter re-checks it immediately before posting and returns false, having
    /// posted nothing, when keyboard focus has moved away or a secure field has taken it.
    func insert(_ suggestion: String, into target: InsertionTarget) -> Bool

    /// Deletes `deletingUTF16Count` already-typed units and types `text` in one suppressed synthetic
    /// burst. The correction-acceptance path uses this to swap a typo'd word for the corrected word.
    /// `SuggestionInserter` already implements it (the emoji picker shares the same primitive).
    /// `target` is re-checked before posting exactly as in `insert(_:into:)`.
    func replace(deletingUTF16Count: Int, with text: String, in target: InsertionTarget) -> Bool
}

/// The inline-command features' slice of the inserter: replace a run of already-typed characters
/// (the literal `:query` or `/query`) with the chosen text in one suppressed synthetic burst.
/// `target` is the app whose field held the capture, taken when the commit key arrived, not after
/// the deferred hop.
@MainActor
protocol InlineCommandTextInserting: AnyObject {
    func replace(deletingUTF16Count: Int, with text: String, in target: InsertionTarget) -> Bool
}

/// The emoji picker's slice of its floating panel: present/move/hide the match list. Behind a
/// protocol so `EmojiPickerController` can be unit-tested without constructing a real `NSPanel`.
@MainActor
protocol EmojiPickerPanelPresenting: AnyObject {
    var onSelectIndex: ((Int) -> Void)? { get set }
    var onClickOutside: (() -> Void)? { get set }

    func show(query: String, matches: [EmojiMatch], selectedIndex: Int, caretRect: CGRect)
    func setSelectedIndex(_ index: Int)
    func hide()
}

@MainActor
protocol SuggestionOverlayControlling: AnyObject {
    var state: OverlayState { get }
    var onStateChange: ((OverlayState) -> Void)? { get set }

    /// Text the last `showSuggestion` call asked for but that the controller is still holding off
    /// screen (waiting for a pixel caret read, or for a host caret that lags its published text).
    /// `state` is not updated until the held present lands, so it keeps describing the previous
    /// presentation; acceptance consults this to tell "our own present is in flight" apart from a
    /// genuinely stale ghost. Nil whenever nothing is held.
    var heldPresentationText: String? { get }

    /// The head of `state`'s text that is actually painted, when the inline ghost stopped short of
    /// all of it: a host that offers one row shows only what fits and stops at a newline, a
    /// multi-row ghost stops at the field's bottom edge, and the rest is revealed as the user
    /// accepts. Nil when every character is on screen, when nothing
    /// is visible, and in card mode (the card shows its own ellipsis, and SwiftUI places it, so its
    /// painted extent is not known exactly). Acceptance never inserts past this head in one press,
    /// so the accept key only types text the user has been shown.
    var truncatedDisplayText: String? { get }

    func showSuggestion(_ text: String, geometry: SuggestionOverlayGeometry)
    func hide(reason: String)

    /// Advances a visible single-line inline ghost to `remainingText` by sliding the panel right
    /// by the caret's travel for `insertedText` (the text that just landed in the host, whether
    /// Cotabby typed it or the user did). The slide reads the held overlay state, never a fresh AX
    /// caret, so it cannot jitter against AX noise. Returns `false` when the controller cannot
    /// safely slide (hidden, mirror mode, RTL, multi-line, or nothing rendered to measure
    /// against); callers then fall back to a caret-anchored present.
    func advanceInline(to remainingText: String, insertedText: String) -> Bool

    /// Called when generation starts for `context`, so the controller can do the slow parts of an
    /// inline presentation (measuring the host's painted baseline) before the suggestion arrives.
    func prepareInlinePresentation(for context: FocusedInputContext)
}

extension SuggestionOverlayControlling {
    /// Default: presentations are applied synchronously, so nothing is ever held.
    var heldPresentationText: String? { nil }

    /// Default: conformers that paint no inline layout never cut the text short.
    var truncatedDisplayText: String? { nil }

    /// Default: not supported, so conformers that do not render an inline panel (e.g. test doubles)
    /// transparently fall back to the caret-anchored present path.
    func advanceInline(to remainingText: String, insertedText: String) -> Bool { false }

    /// Default: nothing to prepare.
    func prepareInlinePresentation(for context: FocusedInputContext) {}
}

@MainActor
protocol VisualContextCoordinating: AnyObject {
    var status: VisualContextStatus { get }
    var latestExcerpt: String? { get }
    var onStateChange: ((VisualContextStatus, String?) -> Void)? { get set }
    var onInjectedContextReady: ((FocusedInputIdentity) -> Void)? { get set }
    /// Rechecks live eligibility and focus before each background capture, without owning AX.
    var refreshContextProvider: (() -> FocusedInputSnapshot?)? { get set }

    func startSessionIfNeeded(for snapshotContext: FocusedInputSnapshot, configuration: VisualContextConfiguration)
    func cancel()
    func excerpt(for context: FocusedInputContext) -> String?
}
