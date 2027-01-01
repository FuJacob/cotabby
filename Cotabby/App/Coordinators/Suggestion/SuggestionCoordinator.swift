import Combine
import Foundation

/// File overview:
/// Declares the shared state and dependency graph for Cotabby's inline-completion orchestrator.
/// The behavior lives in `SuggestionCoordinator+*.swift` files so maintainers can read the state
/// machine by concern instead of scrolling through one monolithic source file.
///
/// Swift does not offer a "type-private across multiple files" access level. Because this
/// coordinator is split across extension files, coordinator-owned mutable state uses module
/// visibility and is protected by convention: other types should observe these properties, not
/// mutate them.
@MainActor
final class SuggestionCoordinator: ObservableObject {
    /// Coordinator-owned state machine values. Tests inspect these directly, but no UI subscribes
    /// to them, so keeping them as plain properties avoids unrelated menu re-renders.
    var state: SuggestionPipelinePhase = .idle
    var overlayState: OverlayState = .hidden(reason: "Overlay idle.")
    var latestGenerationNumber: UInt64?
    /// True while the latest focus snapshot carried host-owned marked text (system inline
    /// prediction or IME composition); see `SuggestionCoordinator+HostMarkedText.swift`.
    var isHoldingForHostMarkedText = false
    @Published var visualContextStatus: VisualContextStatus = .idle
    @Published var latestVisualContextText: String?
    /// Lifetime accepted-word total, shown by the menu-bar badge when its period is All Time.
    @Published var totalTabAcceptedWordCount: Int = 0
    /// Words accepted today, shown by the badge when its period is Today. Both totals are kept
    /// current whichever period is selected, so switching shows the right number at once. Mirrors
    /// `dailyAcceptedWordCount.count` as a plain `Int` so the label view observes one value.
    @Published var todayTabAcceptedWordCount: Int = 0
    /// The day-stamped source of truth behind `todayTabAcceptedWordCount`; see `DailyWordCount`.
    var dailyAcceptedWordCount: DailyWordCount
    /// Clock for the daily rollover. A `var` so tests can cross midnight without waiting.
    var now: () -> Date

    // Core collaborators. The coordinator depends on capability-shaped protocols here so its
    // orchestration logic stays separated from concrete service implementations.
    let permissionManager: any SuggestionPermissionProviding
    /// Provides the initial Low Power Mode state and subsequent transitions.
    let lowPowerModeProvider: any SuggestionLowPowerModeProviding
    let focusModel: any SuggestionFocusProviding
    let inputMonitor: any SuggestionInputMonitoring
    let overlayController: any SuggestionOverlayControlling
    let suggestionInserter: any SuggestionInserting
    let suggestionEngine: any SuggestionGenerating
    let suggestionSettings: any SuggestionSettingsProviding
    let clipboardContextProvider: any ClipboardContextProviding
    let clipboardRelevanceFilter: any ClipboardRelevanceFiltering
    let visualContextCoordinator: any VisualContextCoordinating
    let interactionState: SuggestionInteractionState
    let workController: SuggestionWorkController
    let configuration: SuggestionConfiguration
    let userDefaults: UserDefaults
    let overlayPresenter: SuggestionOverlayPresenter
    let logger: SuggestionDebugLogger
    /// Drives the typo gate before each prediction. Owned at app scope (constructed once in
    /// `CotabbyAppEnvironment`) so the underlying `NSSpellChecker` document tag persists across the
    /// coordinator's lifetime instead of churning per keystroke.
    let spellChecker: CurrentWordSpellChecker
    /// Always-on quality counters (shown / suppressed / accepted). The router counts generation
    /// outcomes; the coordinator owns the display-time and acceptance events only it can see.
    let qualityMetricsStore: SuggestionQualityMetricsStore
    /// Frequency-ranked correction source (SymSpell). Used first for the correction word, with
    /// `spellChecker` as the fallback while its index is still loading or when it has no suggestion.
    let symSpellCorrector: SymSpellCorrector
    /// Chooses at most one enabled SymSpell language from the text surrounding the typo. Ambiguous
    /// contexts return nil so correction ranking falls back to the system spell checker.
    let spellingLanguageResolver: SpellingLanguageResolver

    /// Optional first-look hook for the inline-command features (emoji picker, macro preview) to
    /// observe the keystroke stream. Called at the very top of `handleInputEvent`, before any
    /// suggestion logic. Returns `true` when an inline capture is involved with this key, in which
    /// case the coordinator stands down so ghost text does not compete with the capture's panel. It
    /// never consumes keys here (the listen-only observer cannot);
    /// consumption happens through `InputMonitor.inlineCommandKeyDecider`.
    var inlineCommandObserver: ((CapturedInputEvent) -> Bool)?

    /// Whether an inline command capture (emoji picker or macro preview) owns the keys. While it does, a
    /// suggestion could be shown but not accepted.
    var isInlineCaptureOpen: () -> Bool = { false }

    /// Told what an accept put on a terminal's line. `TerminalCursorTracker` reads that line again
    /// before it gives another caret, and has to know what the line should end with.
    var onTerminalTextInserted: ((String) -> Void)?

    static let totalTabAcceptedWordCountDefaultsKey = "cotabbyTotalAcceptedWordCount"
    static let dailyAcceptedWordCountDefaultsKey = "cotabbyDailyAcceptedWordCount"
    static let dailyAcceptedWordCountDayDefaultsKey = "cotabbyDailyAcceptedWordCountDay"

    // Mutable coordinator state from here down. The session and the debounce/generation tasks
    // live in `interactionState` and `workController`; what remains is grouped by concern:
    // request bookkeeping, streaming and typing lookahead, acceptance follow-up, and caches.
    var cancellables = Set<AnyCancellable>()
    var settingsSnapshot: SuggestionSettingsSnapshot
    /// Per-backend latency memory that sizes the next debounce; see `EngineLatencyTracker`.
    var engineLatency = EngineLatencyTracker()
    // Synchronous input/focus callbacks cannot directly `await`, so a reset is represented as a
    // barrier task that the next generation must cross before it can ask the runtime for output.
    var pendingCacheReset: Task<Void, Never>?
    /// Whether the reset still waiting in `pendingCacheReset` also drops the decoded prompt. A newer
    /// reset supersedes a waiting one, so it must not lose that part.
    var pendingCacheResetDropsPrompt = false
    /// Whether the newest reset left the decoded prompt in place, so a teardown that finds the
    /// pipeline already disabled still knows there may be a prompt to drop.
    var lastCacheResetKeptPrompt = false
    /// One accepted clipboard-relevance verdict per (field session, pasteboard state). The verdict
    /// used to be re-evaluated against the live prefix on every request, and because the clipboard
    /// section precedes the typed prefix in the prompt, every flip rewrote the prompt HEAD and
    /// collapsed the engine's reusable common prefix back to zero (a full re-prefill). A pinned
    /// non-nil verdict keeps the prompt head stable for the field session; a nil verdict keeps
    /// re-evaluating because adding nothing to the prompt cannot destabilize the head, and the
    /// clipboard may only become relevant once more text is typed. A new copy (change count) or a
    /// field switch (focus sequence) always re-evaluates. See `pinnedClipboardContext`.
    struct ClipboardPrefaceMemo {
        let focusSequence: UInt64
        let changeCount: Int
        let value: String?
    }

    var clipboardPrefaceMemo: ClipboardPrefaceMemo?
    /// Coalescing and monotonic-render state for engine partials. The coordinator owns scheduling
    /// and presentation; the value owns the stream's pure state transitions.
    var suggestionStreamingState = SuggestionStreamingState()

    /// Debug-only, text-free input-to-presentation timing; no separate persistent metrics store.
    var suggestionPresentationTiming = SuggestionPresentationTiming()

    /// Pure interaction policies live for the coordinator's lifetime; the only extra task owns a
    /// delayed stream presentation. Work IDs and cancellation protect it when typing resumes.
    var typingCadence = TypingCadence()
    var dismissalMemory = SuggestionDismissalMemory()
    var automaticCorrectionMemory = AutomaticCorrectionMemory()
    var automaticCorrectionUndo = AutomaticCorrectionUndo()
    /// Replaced in tests, which must not depend on what the person at the machine is typing.
    var keyboardStateProvider: @MainActor () -> AutomaticCorrectionUndo.Keyboard = { KeyboardStateReader.current() }
    var delayedStreamPresentation: Task<Void, Never>?

    /// One ordinary on-device request may survive matching keys before it becomes visible.
    /// The value owns text reconciliation; this timer bounds how long the model/AX may lag.
    var typingPrediction: TypingPredictionCandidate?
    var typingPredictionExpiry: Task<Void, Never>?

    /// Monotonic cancellation token for the "wait until the host publishes typed text to AX" loop.
    ///
    /// Keystrokes can arrive faster than Chromium publishes contenteditable updates. Without this
    /// token, every key starts its own delayed polling chain and those chains stack up, each doing
    /// synchronous `refreshNow()` calls on the main actor. `cancelHostPublishPoll()` bumps the
    /// token, which makes older chains no-op before they can perform another expensive AX read.
    var hostPublishPollGeneration: UInt64 = 0
    /// Suppresses single-poll `Supported → Blocked → Supported` flicker on the same focused element
    /// so the overlay does not tear down and rebuild on every transient AX redraw. See
    /// `FocusCapabilityFlickerGate` for the rationale and the reproduction (Apple Calendar event
    /// editor).
    var capabilityFlickerGate = FocusCapabilityFlickerGate()
    /// Correlation ID for the most recently built `SuggestionRequest`. Stamped onto every
    /// state-transition log line so all events tied to one suggestion (debounce → generating →
    /// ready → accepted/rejected) can be joined with a single `jq` filter on `request_id`.
    /// `nil` between sessions; replaced when `+Prediction` builds the next request.
    var latestRequestID: String?
    /// The text before the caret the request now in flight was built from. A base model's
    /// completion is exact text following it, so `GhostSpaceBoundary` reads the model's own word
    /// boundary against it (see `SuggestionResult.spacingIsExact`). Kept beside `latestRequestID`
    /// because both describe the in-flight request, and every reader is already guarded by the
    /// work-id check that makes "in flight" meaningful.
    var latestRequestPrecedingText: String?
    /// True once the continuation of the active suggestion has been prefetched, so the extra
    /// generation happens at most once per suggestion however many characters are typed through it.
    /// Cleared whenever the session is torn down or replaced.
    var hasPrefetchedContinuation = false
    /// Set when a full acceptance commits its final chunk; consumed by the next `apply`. Lets the
    /// coordinator drop a regeneration that only re-proposes the just-accepted tail before the host
    /// publishes the insert, the Chromium AX-publish race that otherwise loops accept/regenerate/
    /// accept on the last word. See `SuggestionSessionReconciler.isStaleAcceptanceEcho`.
    var lastAcceptedTail: AcceptedSuggestionTail?

    /// `ProcessInfo.systemUptime` of the most recent committed acceptance. Monotonic, so a clock
    /// change cannot stretch either window keyed on its age. The stability gate uses it to scope
    /// the backward-drift hold: only geometry read shortly after our own insert can be the
    /// stale-frame kind, so older backward corrections stay re-anchorable. The post-accept hold
    /// uses it to defer screen-context retirement while the user is still accepting.
    var lastAcceptanceAt: TimeInterval?

    /// The pending re-check of a screen-context change deferred by the post-accept hold. Replaced
    /// by each newer change and cancelled on stop, so at most one retirement is ever owed.
    var deferredScreenContextRetirement: Task<Void, Never>?

    /// The post-accept hold (`SuggestionAvailabilityEvaluator.postAcceptHoldMilliseconds`). Fixed
    /// product policy; stored here only so tests can shorten it.
    var postAcceptHoldMilliseconds = SuggestionAvailabilityEvaluator.postAcceptHoldMilliseconds

    /// Bounded string-only memory of recent suggestions for instant re-show on rollback and
    /// re-entry (see `SuggestionAnchorCache`). `cotabbyAnchorReuseDisabled` is the kill switch.
    var suggestionAnchorCache = SuggestionAnchorCache()
    static let anchorReuseDisabledDefaultsKey = "cotabbyAnchorReuseDisabled"
    static let speculativePrefetchDisabledDefaultsKey = "cotabbySpeculativePrefetchDisabled"
    static let continuationPrefetchDisabledDefaultsKey = "cotabbyContinuationPrefetchDisabled"

    /// The outstanding bet on text the host has not published yet; `apply` and the host-publish
    /// poll both validate results against it. See `SpeculativeBet`.
    var speculativeBet = SpeculativeBet.idle

    /// One bounded next-word request can outlive consumption of its source word. It has its own
    /// work identity so accepting a correction does not cancel the answer being prepared for it.
    /// Normal edits, dismissal, focus changes, and settings changes cancel both work controllers.
    let continuationWorkController = SuggestionWorkController()
    var preparedContinuation: PreparedContinuation?

    /// Pure state for the bounded "keep owning Tab" window after a final-chunk acceptance. The
    /// coordinator continues to own the timer and input-monitor effects around these transitions.
    var postExhaustionAcceptanceState = PostExhaustionAcceptanceState()

    /// Pure state for recognizing a quick second press of the Accept Word key. Only real key presses
    /// that reach a live session feed it; a press swallowed during post-exhaustion regeneration does not.
    var doubleTapAcceptanceState = DoubleTapAcceptanceState()

    /// Clock for double-tap timing, in seconds of system uptime. Tests substitute a manual clock so
    /// a busy runner cannot stretch two back-to-back presses past the window.
    var doubleTapUptimeProvider: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    /// The user's typing history, when the app has one. Optional so test rigs and previews run
    /// without it; the provider itself returns nothing while history is turned off.
    let historyProvider: (any SuggestionHistoryProviding)?

    /// Examples of the user's past writing for this field, for every request built from it.
    /// Every request kind (ordinary, speculative, continuation, prewarm) passes the same examples so
    /// their prompts share one head and the llama KV cache stays reusable between them.
    func historyExamples(for context: FocusedInputContext) -> [String] {
        historyProvider?.historyExamples(for: context, engine: settingsSnapshot.selectedEngine) ?? []
    }

    init(
        permissionManager: any SuggestionPermissionProviding,
        lowPowerModeProvider: any SuggestionLowPowerModeProviding,
        focusModel: any SuggestionFocusProviding,
        inputMonitor: any SuggestionInputMonitoring,
        overlayController: any SuggestionOverlayControlling,
        suggestionInserter: any SuggestionInserting,
        suggestionEngine: any SuggestionGenerating,
        suggestionSettings: any SuggestionSettingsProviding,
        clipboardContextProvider: any ClipboardContextProviding,
        clipboardRelevanceFilter: any ClipboardRelevanceFiltering,
        visualContextCoordinator: any VisualContextCoordinating,
        interactionState: SuggestionInteractionState,
        workController: SuggestionWorkController,
        configuration: SuggestionConfiguration,
        spellChecker: CurrentWordSpellChecker,
        symSpellCorrector: SymSpellCorrector,
        spellingLanguageResolver: SpellingLanguageResolver = SpellingLanguageResolver(),
        qualityMetricsStore: SuggestionQualityMetricsStore,
        historyProvider: (any SuggestionHistoryProviding)? = nil,
        userDefaults: UserDefaults = .standard,
        now: @escaping () -> Date = Date.init
    ) {
        let storedTotalTabAcceptedWordCount = userDefaults.integer(
            forKey: Self.totalTabAcceptedWordCountDefaultsKey)

        self.permissionManager = permissionManager
        self.lowPowerModeProvider = lowPowerModeProvider
        self.focusModel = focusModel
        self.inputMonitor = inputMonitor
        self.overlayController = overlayController
        self.suggestionInserter = suggestionInserter
        self.suggestionEngine = suggestionEngine
        self.suggestionSettings = suggestionSettings
        self.clipboardContextProvider = clipboardContextProvider
        self.clipboardRelevanceFilter = clipboardRelevanceFilter
        self.visualContextCoordinator = visualContextCoordinator
        self.interactionState = interactionState
        self.workController = workController
        self.configuration = configuration
        self.spellChecker = spellChecker
        self.symSpellCorrector = symSpellCorrector
        self.spellingLanguageResolver = spellingLanguageResolver
        self.qualityMetricsStore = qualityMetricsStore
        self.historyProvider = historyProvider
        self.userDefaults = userDefaults
        self.now = now
        // A count stored on an earlier day (the app was quit overnight) rolls to zero here, and
        // the reset is written back at once. Left only in memory, a launch that accepts nothing
        // would keep the old day's count on disk, and a clock or time-zone change back to that
        // day before the next launch would bring the stale count back.
        let storedDailyAcceptedWordCount = DailyWordCount(
            dayStamp: userDefaults.string(forKey: Self.dailyAcceptedWordCountDayDefaultsKey) ?? "",
            count: userDefaults.integer(forKey: Self.dailyAcceptedWordCountDefaultsKey)
        )
        dailyAcceptedWordCount = storedDailyAcceptedWordCount.rolled(to: now())
        if dailyAcceptedWordCount != storedDailyAcceptedWordCount {
            userDefaults.set(dailyAcceptedWordCount.count, forKey: Self.dailyAcceptedWordCountDefaultsKey)
            userDefaults.set(dailyAcceptedWordCount.dayStamp, forKey: Self.dailyAcceptedWordCountDayDefaultsKey)
        }
        settingsSnapshot = suggestionSettings.snapshot
        // These collaborators isolate "how overlay/logging works" from "when the coordinator
        // wants to show state," which keeps the coordinator closer to orchestration code.
        overlayPresenter = SuggestionOverlayPresenter(overlayController: overlayController)
        logger = SuggestionDebugLogger()
        totalTabAcceptedWordCount = max(storedTotalTabAcceptedWordCount, 0)
        todayTabAcceptedWordCount = dailyAcceptedWordCount.count
        visualContextStatus = visualContextCoordinator.status
        latestVisualContextText = visualContextCoordinator.latestExcerpt

        overlayState = overlayController.state

        focusModel.snapshotPublisher
            .sink { [weak self] snapshot in
                self?.handleFocusSnapshotChange(snapshot)
            }
            .store(in: &cancellables)

        permissionManager.accessibilityGrantedPublisher
            .sink { [weak self] _ in
                self?.handlePermissionChange()
            }
            .store(in: &cancellables)

        permissionManager.screenRecordingGrantedPublisher
            .sink { [weak self] _ in
                self?.handlePermissionChange()
            }
            .store(in: &cancellables)

        // Without this a Today badge would keep showing yesterday's number until the next accepted
        // word. macOS posts the notification at local midnight, or on wake when the Mac slept
        // through it, and on an arbitrary thread, hence the hop to the main queue.
        NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.rollDailyAcceptedWordCountIfDayChanged()
            }
            .store(in: &cancellables)

        lowPowerModeProvider.lowPowerModeChanges
            .sink { [weak self] _ in
                self?.handleLowPowerModeChange()
            }
            .store(in: &cancellables)

        // The monitor and overlay controller are callback-driven. The coordinator translates those
        // callbacks back into its state-machine methods.
        inputMonitor.onEvent = { [weak self] event in
            self?.handleInputEvent(event) ?? false
        }

        inputMonitor.onSuppressedSyntheticInput = { [weak self] in
            self?.handleSuppressedSyntheticInput()
        }

        // Fail-open preflight for the active accept tap. The tap should only route a matching key
        // into the coordinator while there is visible suggestion UI. We deliberately do not require
        // `.ready` or even an active session here: a background refresh can move `state`, and if the
        // session has gone stale the coordinator still needs one chance to hide the stale overlay
        // before the tap passes the original key through.
        inputMonitor.shouldConsumeAcceptKeyProvider = { [weak self] in
            guard let self else { return false }
            // Keep owning the accept key through the brief post-acceptance regeneration window too,
            // even though the overlay is hidden then. Otherwise a fast follow-up Tab in that gap
            // falls through to the host app as a real Tab and focus jumps out of the field — the
            // "rapid Tab breaks, slow Tab is fine" report. See `armPostExhaustionAcceptance`.
            guard self.overlayState.isVisible || self.postExhaustionAcceptanceState.isArmed else { return false }
            return true
        }

        overlayController.onStateChange = { [weak self] state in
            guard let self else { return }
            self.overlayState = state
            // Only sit in the synchronous keystroke critical path while a suggestion is actually
            // visible. With the overlay hidden, Cotabby observes via a listen-only tap that does
            // not gate event delivery to other apps (issue #328).
            switch state {
            case .visible:
                self.inputMonitor.setAcceptInterceptionActive(true)
            case .hidden:
                self.inputMonitor.setAcceptInterceptionActive(false)
                // A hidden overlay ends any post-exhaustion Tab-ownership window. Every teardown and
                // abort path hides the overlay, so ending the window here is the single catch-all
                // that returns the accept key to the host (and cancels the backstop timer) once the
                // window is genuinely over. The `.exhausted` accept re-arms *after* its own
                // `hideOverlay` call, so this never cancels a window that was just opened.
                self.clearPostExhaustionAcceptanceWindow()
            }
        }

        visualContextCoordinator.onStateChange = { [weak self] status, excerpt in
            guard let self else { return }
            let lostContext = self.latestVisualContextText != nil && excerpt == nil
            self.visualContextStatus = status
            self.latestVisualContextText = excerpt
            // Expired or invalidated screen text must not survive indirectly in a visible tail,
            // cached completion, or late result. New requests can use the live draft immediately.
            if lostContext {
                self.suggestionAnchorCache = SuggestionAnchorCache()
                self.cancelPredictionWork()
                self.clearSuggestion()
                self.hideOverlay(reason: "Overlay hidden because screen context was invalidated.")
                self.state.settle()
            }
        }

        visualContextCoordinator.onInjectedContextReady = { [weak self] identity in
            self?.handleInjectedContextReady(identity)
        }
        visualContextCoordinator.refreshContextProvider = { [weak self] in
            self?.currentVisualRefreshContext()
        }

        suggestionSettings.snapshotPublisher
            .dropFirst()
            .sink { [weak self] snapshot in
                self?.handleSuggestionSettingsChange(snapshot)
            }
            .store(in: &cancellables)
    }

    /// Exposes the latest cancellation token for the split extension files.
    var currentWorkID: UInt64 {
        workController.currentWorkID
    }
}
