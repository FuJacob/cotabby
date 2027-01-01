import Combine
import Foundation
import Logging

/// File overview:
/// Builds Cotabby's long-lived dependency graph in one place. This is the app's composition model:
/// services are constructed once here, then handed to `AppDelegate` and the UI as shared owners.
///
/// In frontend terms, this plays the role of a top-level dependency container or provider tree.
/// The important architectural idea is that creation happens in one place, while usage happens
/// elsewhere. That keeps lifecycle ownership easy to follow.
@MainActor
final class CotabbyAppEnvironment {
    // `private` members are graph-internal: nothing outside the initializer reads them, but they
    // stay stored because several are only weakly captured by the closures wired below and would
    // otherwise deallocate as soon as `init` returns.
    let permissionManager: PermissionManager
    let runtimeModel: RuntimeBootstrapModel
    let modelDownloadManager: ModelDownloadManager
    let focusModel: FocusTrackingModel
    /// Remembers the app in front before Cotabby, for per-app controls in Cotabby's own UI.
    let externalApplicationMonitor: ExternalApplicationMonitor
    /// Remembers the text field in use before Cotabby, for the menu's status.
    private let externalFieldMonitor: ExternalFieldMonitor
    let inputMonitor: InputMonitor
    /// Temporarily pauses Calendar AX traversal only while its date/time editor is active.
    private let calendarAccessibilityCaptureGuard: CalendarAccessibilityCaptureGuard
    let appUpdateManager: AppUpdateManager
    let permissionGuidanceController: PermissionGuidanceController
    let suggestionSettings: SuggestionSettingsModel
    private let openAICompatibleConnectionModel: OpenAICompatibleConnectionModel
    let foundationModelAvailabilityService: FoundationModelAvailabilityService
    let powerSourceMonitor: PowerSourceMonitor
    /// Process-lifetime Low Power Mode observer shared with suggestion orchestration.
    private let lowPowerModeMonitor: LowPowerModeMonitor
    /// Detects when a composing input method (Japanese kana, Chinese pinyin, Korean hangul, ...) is
    /// active so `SuggestionInserter` commits accepted text through an IME-safe path instead of a
    /// synthetic keystroke the input method would swallow. See `KeyboardInputSourceMonitor`.
    private let keyboardInputSourceMonitor: KeyboardInputSourceMonitor
    private let clipboardContextProvider: ClipboardContextProvider
    let suggestionCoordinator: SuggestionCoordinator
    private let emojiPickerController: EmojiPickerController
    private let macroController: MacroController
    let inlineCommandCoordinator: InlineCommandCoordinator
    private let emojiUsageStore: EmojiUsageStore
    let welcomeCoordinator: WelcomeCoordinator
    private let huggingFaceSearchService: HuggingFaceSearchService
    private let performanceMetricsStore: PerformanceMetricsStore
    private let qualityMetricsStore: SuggestionQualityMetricsStore
    let typingHistoryStore: TypingHistoryStore
    let settingsCoordinator: SettingsCoordinator
    let activationIndicatorController: ActivationIndicatorController
    let focusDebugOverlayController: FocusDebugOverlayController?

    /// What the redesigned menu reads and calls.
    private(set) lazy var menuPanelServices = MenuPanelServices(
        permissionManager: permissionManager,
        permissionGuidanceController: permissionGuidanceController,
        runtimeModel: runtimeModel,
        suggestionSettings: suggestionSettings,
        connectionModel: openAICompatibleConnectionModel,
        appleIntelligence: foundationModelAvailabilityService,
        powerSourceMonitor: powerSourceMonitor,
        lowPowerModeMonitor: lowPowerModeMonitor,
        applicationMonitor: externalApplicationMonitor,
        fieldMonitor: externalFieldMonitor,
        checkForUpdates: { [appUpdateManager] in appUpdateManager.checkForUpdates() },
        openSettings: { [settingsCoordinator] in settingsCoordinator.showSettings(revealing: $0) },
        reportBug: BugReportPage.open
    )

    private var cancellables = Set<AnyCancellable>()

    /// Xcode's app-hosted unit tests launch the real menu-bar app binary before loading the test
    /// bundle. Those tests build the services they need directly, so the host process must not touch
    /// user data or start global taps, focus polling, update checks, or the llama runtime: that only
    /// adds side effects and can crash before a test assertion runs. XCTest alone sets this variable.
    static var isRunningUnderXCTest: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    init() {
        CotabbyLogger.app.info("Building dependency graph")
        let configuration = SuggestionConfiguration.standard
        let permissionManager = PermissionManager()
        let permissionGuidanceController = PermissionGuidanceController(
            permissionManager: permissionManager
        )
        let runtimeManager = LlamaRuntimeManager()
        let runtimeModel = RuntimeBootstrapModel(runtimeManager: runtimeManager)
        let modelDownloadManager = ModelDownloadManager()
        let endpointCredentialStore = KeychainOpenAICompatibleCredentialStore()
        let suggestionSettings = SuggestionSettingsModel(
            configuration: configuration,
            endpointCredentialStore: endpointCredentialStore
        )
        let openAICompatibleClient = OpenAICompatibleAPIClient()
        let openAICompatibleConnectionModel = OpenAICompatibleConnectionModel(
            client: openAICompatibleClient
        )
        let foundationModelAvailabilityService = FoundationModelAvailabilityService()
        let powerSourceMonitor = PowerSourceMonitor()
        let lowPowerModeMonitor = LowPowerModeMonitor()
        let keyboardInputSourceMonitor = KeyboardInputSourceMonitor()
        let suppressionController = InputSuppressionController()
        // Accessibility authorizes both listen-only and active taps. Gating on it also keeps a
        // listen-only tap from being created early, which would make macOS prompt for Input Monitoring.
        let inputMonitor = InputMonitor(
            permissionProvider: { permissionManager.accessibilityGranted },
            suppressionController: suppressionController
        )
        let calendarAccessibilityCaptureGuard = CalendarAccessibilityCaptureGuard()
        inputMonitor.globalToggleKeyCodeProvider = { suggestionSettings.globalToggleKeyCode }
        inputMonitor.globalToggleKeyModifiersProvider = { suggestionSettings.globalToggleKeyModifiers }
        inputMonitor.onGlobalToggleHotkey = { [weak suggestionSettings] in
            suggestionSettings?.toggleGloballyEnabled()
        }
        // Finds the caret of Ghostty, which reports none, while the user has that turned on and
        // suggestions are not off or paused. It lives as long as focus tracking, which holds it through
        // the resolver.
        let terminalCursorTracker = TerminalCursorTracker(isTurnedOn: {
            suggestionSettings.looksForGhosttyCursor(isLowPowerModeEnabled: lowPowerModeMonitor.isLowPowerModeEnabled)
        })
        // Stop the deep AX walk when Cotabby is disabled for the focused app or while Calendar's
        // fragile date/time editor is active. The latter is interaction-scoped: Calendar text fields
        // still resolve normally, unlike the old app-wide suppression workaround for #544.
        let focusModel = FocusTrackingModel(
            permissionProvider: { permissionManager.accessibilityGranted },
            ignoredBundleIdentifier: Bundle.main.bundleIdentifier,
            // The Context pane's live-preview field is the single sanctioned spot where Cotabby may
            // complete inside its own UI; the focus tracker recognises it by this AX identifier.
            selfCaptureAllowedElementIdentifier: ContextLivePreview.accessibilityIdentifier,
            isCaptureSuppressedForBundle: { bundleIdentifier in
                if suggestionSettings.isTurnedOff(forBundleIdentifier: bundleIdentifier) { return true }
                return calendarAccessibilityCaptureGuard.shouldSuppressCapture(
                    for: bundleIdentifier
                )
            },
            terminalCaretProvider: terminalCursorTracker
        )
        // Weak: the model owns the tracker (through the resolver), not the other way round.
        terminalCursorTracker.refreshFocus = { [weak focusModel] in
            focusModel?.refreshNow()
        }
        inputMonitor.onKeyReachingApp = { [weak terminalCursorTracker, weak focusModel] event in
            terminalCursorTracker?.noteKey(event, bundleIdentifier: focusModel?.snapshot.bundleIdentifier)
        }
        inputMonitor.onOrdinaryKeyAtAcceptTap = { [weak terminalCursorTracker] in
            terminalCursorTracker?.noteKeyArriving()
        }
        // The snapshot is poll-based, so after a fast app switch the closure may briefly
        // evaluate against the previous app's identity until the next AX poll fires. This
        // is the same race the downstream evaluator already has — not a new regression.
        inputMonitor.shouldProcessEventsProvider = { [weak focusModel] in
            guard suggestionSettings.isGloballyEnabled,
                  !suggestionSettings.isTemporarilyPaused
            else { return false }
            guard let snapshot = focusModel?.snapshot else { return true }
            if calendarAccessibilityCaptureGuard.shouldSuppressCapture(
                for: snapshot.bundleIdentifier
            ) {
                return false
            }
            if TerminalAppDetector.isTerminal(bundleIdentifier: snapshot.bundleIdentifier)
                || SystemAuthenticationDialogDetector.isAuthenticationDialog(bundleIdentifier: snapshot.bundleIdentifier) {
                return false
            }
            if let bundleID = snapshot.bundleIdentifier,
               suggestionSettings.isApplicationDisabled(bundleIdentifier: bundleID) {
                return false
            }
            return true
        }
        // Resolve against the latest focus snapshot so each keystroke uses that app's binding.
        // The snapshot can briefly lag a fast switch, matching the evaluator race above.
        inputMonitor.acceptanceBindingProvider = { [weak focusModel] in
            let binding = suggestionSettings.resolvedAcceptBinding(
                forBundleIdentifier: focusModel?.snapshot.bundleIdentifier
            )
            return (binding.keyCode, binding.modifiers)
        }
        inputMonitor.fullAcceptanceBindingProvider = { [weak focusModel] in
            let binding = suggestionSettings.resolvedFullAcceptBinding(
                forBundleIdentifier: focusModel?.snapshot.bundleIdentifier
            )
            return (binding.keyCode, binding.modifiers)
        }
        let appUpdateManager = AppUpdateManager()
        let welcomeCoordinator = WelcomeCoordinator(
            permissionManager: permissionManager,
            permissionGuidanceController: permissionGuidanceController,
            runtimeModel: runtimeModel,
            modelDownloadManager: modelDownloadManager,
            suggestionSettings: suggestionSettings,
            foundationModelAvailabilityService: foundationModelAvailabilityService,
            openAICompatibleConnectionModel: openAICompatibleConnectionModel,
            powerSourceMonitor: powerSourceMonitor
        )
        let huggingFaceSearchService = HuggingFaceSearchService()
        let performanceMetricsStore = PerformanceMetricsStore()
        // Always-on quality counters (generated / shown / suppressed-by-reason / accepted).
        // Counters only, no content, so unlike latency tracking there is no opt-in gate.
        let qualityMetricsStore = SuggestionQualityMetricsStore()
        // Live CPU/RAM graph backing for the Performance pane. Holds no state until the pane asks it
        // to start sampling, so constructing it eagerly here costs nothing.
        let systemMetricsStore = SystemMetricsStore()
        let suggestionInserter = SuggestionInserter(suppressionController: suppressionController)
        // Commit accepted text through an IME-safe path (Accessibility / paste) while a composing IME
        // is active; a synthetic keystroke would be re-absorbed into composition and the accept would
        // silently fail.
        suggestionInserter.isComposingIMEActiveProvider = { [weak keyboardInputSourceMonitor] in
            keyboardInputSourceMonitor?.isComposingIMEActive ?? false
        }
        let overlayController = OverlayController(
            suggestionSettings: suggestionSettings,
            baselineCalibrator: HostBaselineCalibrator(),
            faceMemoryDefaults: .standard
        )
        // Only a composing input method draws a candidate list, so with a plain keyboard layout this
        // answers nil and the window server is never asked.
        overlayController.inputMethodWindowFramesProvider = { [weak keyboardInputSourceMonitor] in
            keyboardInputSourceMonitor?.isComposingIMEActive == true ? InputMethodWindowLocator.visibleWindowFrames() : nil
        }
        let activationIndicatorController = ActivationIndicatorController()
        let clipboardContextProvider = ClipboardContextProvider()
        let clipboardRelevanceFilter = ClipboardRelevanceFilter()
        let screenshotContextGenerator = ScreenshotContextGenerator()
        let visualContextCoordinator = VisualContextCoordinator(
            screenshotContextGenerator: screenshotContextGenerator,
            screenRecordingPermissionProvider: { permissionManager.screenRecordingGranted }
        )
        let foundationModelEngine: any SuggestionGenerating
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            foundationModelEngine = FoundationModelSuggestionEngine(
                availabilityService: foundationModelAvailabilityService
            )
            CotabbyLogger.app.info("Foundation model engine available")
        } else {
            foundationModelEngine = UnavailableSuggestionEngine(
                message: foundationModelAvailabilityService.userVisibleMessage
            )
            CotabbyLogger.app.info("Foundation model engine unavailable (macOS version)")
        }
        #else
        foundationModelEngine = UnavailableSuggestionEngine(
            message: foundationModelAvailabilityService.userVisibleMessage
        )
        CotabbyLogger.app.info("Foundation model engine unavailable (SDK)")
        #endif

        let routedEngine: any SuggestionGenerating = SuggestionEngineRouter(
            suggestionSettings: suggestionSettings,
            foundationModelEngine: foundationModelEngine,
            llamaEngine: LlamaSuggestionEngine(runtimeManager: runtimeManager),
            performanceMetricsStore: performanceMetricsStore,
            qualityMetricsStore: qualityMetricsStore,
            llamaModelNameProvider: { [weak runtimeManager] in
                runtimeManager?.currentModelFilename
            },
            openAICompatibleEngine: OpenAICompatibleSuggestionEngine(
                client: openAICompatibleClient,
                // Only the approved server: the configuration is checked before the API key is
                // read, so an unapproved server never receives either the text or the key.
                configurationProvider: { [weak suggestionSettings] in
                    guard let suggestionSettings else {
                        throw OpenAICompatibleClientError.invalidResponse
                    }
                    return try suggestionSettings.openAICompatibleApprovedConfiguration
                },
                apiKeyProvider: { [weak suggestionSettings] in
                    try suggestionSettings?.openAICompatibleAPIKey()
                },
                healthReporter: openAICompatibleConnectionModel
            ),
            endpointModelNameProvider: { [weak suggestionSettings] in
                suggestionSettings?.openAICompatibleModelName.nonEmpty
            }
        )
        // Typing history owns its own encrypted archive. Inside the XCTest host it starts empty and
        // never opens the real archive or Keychain item, so tests cannot read or overwrite it.
        // Delete All also clears the debug artifacts that can hold typed text, except in the test
        // host, where it must never reach the developer's own logs.
        let typingHistoryStore = TypingHistoryStore(
            loadsArchive: !Self.isRunningUnderXCTest,
            deletesDebugArtifacts: Self.isRunningUnderXCTest ? {} : { CotabbyDebugArtifacts.deleteUserTextArtifacts() }
        )
        // Phrase shortcuts answer from history before the router runs. The live engine kind is
        // read per request so a power-source switch to the endpoint stops shortcuts immediately.
        let historyAwareEngine = TypingHistoryPhraseEngine(
            wrapping: routedEngine,
            history: typingHistoryStore,
            engineKind: { [weak suggestionSettings] in suggestionSettings?.selectedEngine ?? .openAICompatible }
        )
        // Under `-cotabby-debug` with `cotabbyDebugForcedSuggestion` set, every request answers with
        // that fixed text so ghost placement can be measured deterministically without a model.
        let suggestionEngine: any SuggestionGenerating = DebugForcedSuggestionEngine.isConfigured()
            ? DebugForcedSuggestionEngine(wrapping: historyAwareEngine)
            : historyAwareEngine

        // Per-user emoji recents/frequency. Built before the settings coordinator so the
        // "Clear History" control can reach it, and before the picker which reads and writes it.
        let emojiUsageStore = EmojiUsageStore()

        let settingsCoordinator = SettingsCoordinator(
            appUpdateManager: appUpdateManager,
            permissionManager: permissionManager,
            permissionGuidanceController: permissionGuidanceController,
            suggestionSettings: suggestionSettings,
            openAICompatibleConnectionModel: openAICompatibleConnectionModel,
            foundationModelAvailabilityService: foundationModelAvailabilityService,
            runtimeModel: runtimeModel,
            modelDownloadManager: modelDownloadManager,
            huggingFaceSearchService: huggingFaceSearchService,
            performanceMetricsStore: performanceMetricsStore,
            qualityMetricsStore: qualityMetricsStore,
            systemMetricsStore: systemMetricsStore,
            onShowWelcome: { [weak welcomeCoordinator] in
                welcomeCoordinator?.showWelcome()
            },
            clearEmojiHistory: { emojiUsageStore.clear() },
            typingHistoryStore: typingHistoryStore,
            lowPowerModeMonitor: lowPowerModeMonitor,
            powerSourceMonitor: powerSourceMonitor
        )

        let interactionState = SuggestionInteractionState()
        let workController = SuggestionWorkController()
        // Constructed once at app scope so the underlying `NSSpellChecker` document tag survives
        // across coordinator state transitions instead of churning per keystroke.
        let spellChecker = CurrentWordSpellChecker { [weak suggestionSettings] word in
            KeptSpellings.contains(word, in: suggestionSettings?.keptSpellings ?? [])
        }
        // No launch-time preload: a fully built index costs tens of MB resident for a feature that
        // is only consulted once the typo gate actually finds a misspelling, and the first
        // consultation triggers the same background build (`cachedIndexOrRequestLoad`) with the
        // designed NSSpellChecker fallback ranking corrections until it lands. The only cost of
        // staying cold is that the first correction or two after launch rank via the system
        // checker instead of corpus frequency.
        let symSpellCorrector = SymSpellCorrector(
            preloadLanguage: nil
        )
        let suggestionCoordinator = SuggestionCoordinator(
            permissionManager: permissionManager,
            lowPowerModeProvider: lowPowerModeMonitor,
            focusModel: focusModel,
            inputMonitor: inputMonitor,
            overlayController: overlayController,
            suggestionInserter: suggestionInserter,
            suggestionEngine: suggestionEngine,
            suggestionSettings: suggestionSettings,
            clipboardContextProvider: clipboardContextProvider,
            clipboardRelevanceFilter: clipboardRelevanceFilter,
            visualContextCoordinator: visualContextCoordinator,
            interactionState: interactionState,
            workController: workController,
            configuration: configuration,
            spellChecker: spellChecker,
            symSpellCorrector: symSpellCorrector,
            spellingLanguageResolver: SpellingLanguageResolver(),
            qualityMetricsStore: qualityMetricsStore,
            historyProvider: typingHistoryStore
        )
        // The active keyboard layout only breaks ties when the text cannot decide which enabled
        // spelling dictionary to use (see `SpellingLanguageResolver`).
        suggestionCoordinator.keyboardLanguageProvider = { [weak keyboardInputSourceMonitor] in
            SpellingDictionaryCatalog.language(forInputSourceLanguage: keyboardInputSourceMonitor?.primaryLanguageTag)
        }

        inputMonitor.onPointerDown = { [weak calendarAccessibilityCaptureGuard, weak suggestionCoordinator] point in
            calendarAccessibilityCaptureGuard?.handlePointerDown(atAccessibilityPoint: point)
            suggestionCoordinator?.handlePointerDown()
        }

        // The emoji picker is a sibling to the suggestion coordinator. It reuses the input monitor,
        // focus model, and inserter, but owns its own trigger state machine and floating panel.
        let emojiPickerController = EmojiPickerController(
            // Deferred: decoding and indexing the bundled emoji catalog costs a few MB of resident
            // strings that most sessions never use; the picker builds it on first `:` capture.
            matcherProvider: { EmojiMatcher(catalog: EmojiCatalog.bundled()) },
            panel: EmojiPickerPanelController(),
            focusModel: focusModel,
            inputMonitor: inputMonitor,
            inserter: suggestionInserter,
            isEnabled: { suggestionSettings.isEmojiPickerEnabled },
            emojiPreferences: { suggestionSettings.emojiVariantPreferences },
            emojiUsage: { emojiUsageStore.snapshot() },
            recordEmojiUsage: { emojiUsageStore.record(alias: $0) }
        )
        // The macro preview is a second inline-command provider, on the `/` sigil. It reuses the same
        // input monitor, focus model, and inserter as the emoji picker, and renders a single-row
        // preview near the caret.
        let macroController = MacroController(
            engine: MacroEngine.standard(),
            panel: InlinePreviewPanelController(),
            focusModel: focusModel,
            inputMonitor: inputMonitor,
            inserter: suggestionInserter,
            isEnabled: { suggestionSettings.isMacroExpansionEnabled },
            acceptKeyLabel: {
                suggestionSettings.emojiPickerAcceptKeyLabel(
                    forBundleIdentifier: focusModel.snapshot.bundleIdentifier
                )
            }
        )
        // One coordinator fans every keystroke out to both inline-command controllers and owns the
        // input monitor's single capture decider and interception flag, which the `:` and `/` features
        // share. It is given first look at every keystroke the suggestion coordinator receives.
        let inlineCommandCoordinator = InlineCommandCoordinator(
            emoji: emojiPickerController,
            macro: macroController,
            inputMonitor: inputMonitor
        )
        suggestionCoordinator.inlineCommandObserver = { [weak inlineCommandCoordinator] event in
            inlineCommandCoordinator?.observe(event) ?? false
        }
        suggestionCoordinator.isInlineCaptureOpen = { [weak inlineCommandCoordinator] in
            inlineCommandCoordinator?.isCapturing ?? false
        }
        inlineCommandCoordinator.onCaptureEnded = { [weak terminalCursorTracker] in
            // Not at once: a capture can close while the focus model is publishing, and announcing the
            // caret refreshes that model.
            Task { terminalCursorTracker?.announceCaretAgain() }
        }
        suggestionCoordinator.onTerminalTextInserted = { [weak terminalCursorTracker] text in
            terminalCursorTracker?.noteInserted(text)
        }
        terminalCursorTracker.onCaretConfirmed = { [weak suggestionCoordinator] in
            suggestionCoordinator?.handleTerminalCaretConfirmed()
        }

        self.permissionManager = permissionManager
        self.runtimeModel = runtimeModel
        self.modelDownloadManager = modelDownloadManager
        self.focusModel = focusModel
        externalApplicationMonitor = ExternalApplicationMonitor(ownBundleIdentifier: Bundle.main.bundleIdentifier)
        externalFieldMonitor = ExternalFieldMonitor(
            snapshots: focusModel.$snapshot.eraseToAnyPublisher(),
            ownBundleIdentifier: Bundle.main.bundleIdentifier
        )
        self.inputMonitor = inputMonitor
        self.calendarAccessibilityCaptureGuard = calendarAccessibilityCaptureGuard
        self.appUpdateManager = appUpdateManager
        self.permissionGuidanceController = permissionGuidanceController
        self.suggestionSettings = suggestionSettings
        self.openAICompatibleConnectionModel = openAICompatibleConnectionModel
        self.foundationModelAvailabilityService = foundationModelAvailabilityService
        self.powerSourceMonitor = powerSourceMonitor
        self.lowPowerModeMonitor = lowPowerModeMonitor
        self.keyboardInputSourceMonitor = keyboardInputSourceMonitor
        self.clipboardContextProvider = clipboardContextProvider
        self.suggestionCoordinator = suggestionCoordinator
        self.emojiPickerController = emojiPickerController
        self.macroController = macroController
        self.inlineCommandCoordinator = inlineCommandCoordinator
        self.emojiUsageStore = emojiUsageStore
        self.welcomeCoordinator = welcomeCoordinator
        self.huggingFaceSearchService = huggingFaceSearchService
        self.performanceMetricsStore = performanceMetricsStore
        self.qualityMetricsStore = qualityMetricsStore
        self.typingHistoryStore = typingHistoryStore
        self.settingsCoordinator = settingsCoordinator
        self.activationIndicatorController = activationIndicatorController
        self.focusDebugOverlayController = CotabbyDebugOptions.areOverlaysAvailable
            ? FocusDebugOverlayController()
            : nil

        // Recording reads every focus snapshot; the store ignores them unless recording is on and
        // the text changed. The same rule that decides whether Cotabby suggests (on, not paused,
        // app or site not disabled, not paused for Low Power Mode) decides where recording may
        // happen, so history is only collected where Cotabby is active. The store checks the
        // field's capability, secure fields, and terminals itself.
        focusModel.$snapshot
            .sink { [weak typingHistoryStore, weak suggestionSettings, weak permissionManager, weak lowPowerModeMonitor] snapshot in
                guard let typingHistoryStore, let suggestionSettings, let permissionManager, let lowPowerModeMonitor else { return }
                typingHistoryStore.observe(snapshot) {
                    let settings = suggestionSettings.snapshot
                    return SuggestionAvailabilityEvaluator.disabledReason(
                        globallyEnabled: settings.isGloballyEnabled,
                        temporarilyPaused: settings.isTemporarilyPaused,
                        isLowPowerModeActive: lowPowerModeMonitor.isLowPowerModeEnabled,
                        isLowPowerModeAutoDisableEnabled: settings.isLowPowerModeAutoDisableEnabled,
                        disabledAppBundleIdentifiers: settings.disabledAppBundleIdentifiers,
                        disabledDomains: PerDomainDisableSettings.disabledDomains(),
                        suggestInIntegratedTerminals: settings.suggestInIntegratedTerminals,
                        accessibilityGranted: permissionManager.accessibilityGranted,
                        focusSnapshot: snapshot,
                        checkCapability: false
                    ) == nil
                }
            }
            .store(in: &cancellables)

        // Update the AX polling timer whenever the user changes the poll interval setting.
        suggestionSettings.$focusPollIntervalMilliseconds
            .removeDuplicates()
            .sink { [weak focusModel] milliseconds in
                focusModel?.updatePollInterval(milliseconds: milliseconds)
            }
            .store(in: &cancellables)

        // Key code changes reach InputMonitor through closures that read from the model
        // at event time (set above), so no Combine subscription is needed here.

        // The global-toggle hotkey is the exception: its tap is install-on-demand so a user who
        // never binds it pays zero per-keystroke cost. Install/uninstall whenever the binding
        // crosses the unbound/bound boundary or when the key code itself changes.
        suggestionSettings.$globalToggleBinding
            .map { $0.keyCode }
            .removeDuplicates()
            .sink { [weak inputMonitor] _ in
                inputMonitor?.refreshToggleTap()
            }
            .store(in: &cancellables)

        restoreEndpointServerApproval()
        observePowerSourceProfileSwitching()
        observeOpenAICompatibleSelection()
    }

    /// Loads the approved endpoint server from the Keychain before anything can route to the
    /// endpoint. The XCTest host skips it for the same reason it skips the typing-history archive:
    /// tests must not read or write the real Keychain record, so under XCTest nothing is approved
    /// and no endpoint request is sent.
    private func restoreEndpointServerApproval() {
        guard !Self.isRunningUnderXCTest else { return }
        suggestionSettings.restoreOpenAICompatibleOriginApproval()
    }

    /// Applies the user's per-power-source profile (engine + model) whenever anything that could
    /// change the right answer changes: the power source, the feature toggle, either profile, or the
    /// installed-model list (so a profile referencing a still-loading model is honored once it
    /// appears). The apply step is idempotent (`selectEngine`/`selectModel` no-op when already
    /// current), so the redundant values `@Published` replays on subscription are harmless.
    /// Extracted from `init` to keep the initializer's complexity bounded.
    private func observePowerSourceProfileSwitching() {
        let triggers: [AnyPublisher<Void, Never>] = [
            powerSourceMonitor.$isPluggedIn.map { _ in () }.eraseToAnyPublisher(),
            suggestionSettings.$isPowerBasedModelSwitchingEnabled.map { _ in () }.eraseToAnyPublisher(),
            suggestionSettings.$batteryEngine.map { _ in () }.eraseToAnyPublisher(),
            suggestionSettings.$batteryModelFilename.map { _ in () }.eraseToAnyPublisher(),
            suggestionSettings.$batteryEndpointModelName.map { _ in () }.eraseToAnyPublisher(),
            suggestionSettings.$pluggedInEngine.map { _ in () }.eraseToAnyPublisher(),
            suggestionSettings.$pluggedInModelFilename.map { _ in () }.eraseToAnyPublisher(),
            suggestionSettings.$pluggedInEndpointModelName.map { _ in () }.eraseToAnyPublisher(),
            runtimeModel.$availableModels.map { _ in () }.eraseToAnyPublisher()
        ]

        // Once right away, so the right engine is chosen before the services start.
        applyCurrentPowerProfile()
        // `@Published` announces a value before storing it, so the change is read on the next pass of the
        // main queue. Read at once, it would be the previous profile that is applied.
        Publishers.MergeMany(triggers)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyCurrentPowerProfile() }
            .store(in: &cancellables)
    }

    private func applyCurrentPowerProfile() {
        Self.applyPowerProfile(
            isPluggedIn: powerSourceMonitor.isPluggedIn,
            runtimeModel: runtimeModel,
            suggestionSettings: suggestionSettings,
            availability: foundationModelAvailabilityService
        )
    }

    /// Switches the active engine (and, for Open Source, the model) to the profile configured for the
    /// current power source. Does nothing when the feature is off. Apple Intelligence is applied only
    /// when actually available, so a configured-but-unavailable profile never strands the user on a
    /// dead engine; the Open Source branch reloads the model only when it is installed and not already
    /// selected, so the sole side effect is a deliberate reload on a real change.
    private static func applyPowerProfile(
        isPluggedIn: Bool,
        runtimeModel: RuntimeBootstrapModel,
        suggestionSettings: SuggestionSettingsModel,
        availability: FoundationModelAvailabilityService
    ) {
        guard suggestionSettings.isPowerBasedModelSwitchingEnabled else {
            return
        }

        let profile = suggestionSettings.powerProfile(for: PowerSource(isPluggedIn: isPluggedIn))

        switch profile {
        case .appleIntelligence:
            guard availability.isAvailable else {
                return
            }

            suggestionSettings.selectEngine(.appleIntelligence)

        case .llama(let filename):
            suggestionSettings.selectEngine(.llamaOpenSource)

            guard !filename.isEmpty,
                  runtimeModel.availableModels.contains(where: { $0.filename == filename }),
                  runtimeModel.selectedModelFilename != filename else {
                return
            }

            Task {
                await runtimeModel.selectModel(filename)
            }
        case .openAICompatible(let modelName):
            // An empty name means the profile follows the saved model, which is also what its picker
            // shows. Connecting to another server leaves profiles that way.
            if !modelName.isEmpty { suggestionSettings.setOpenAICompatibleModelName(modelName) }
            guard !suggestionSettings.openAICompatibleModelName.isEmpty else { return }
            suggestionSettings.selectEngine(.openAICompatible)
        }
    }

    /// Connect once when the endpoint engine becomes active, but only to the server the user
    /// already approved; an unapproved server gets no request and the connection shows why, so
    /// Settings and Home ask the user to confirm it. Only server identity and credentials
    /// invalidate discovery: the selected model and generation route do not affect `GET /models`,
    /// so changing either must keep the catalog and connected status alive. Settings still owns
    /// explicit Connect/Return refreshes and avoids network traffic per keystroke.
    private func observeOpenAICompatibleSelection() {
        suggestionSettings.$selectedEngine
            .removeDuplicates()
            .sink { [weak self] engine in
                guard engine == .openAICompatible, let self else { return }
                Task { [weak self] in
                    guard let self else { return }
                    // A refresh already running is for the current server (any server change
                    // invalidates first), usually a Connect from Settings or onboarding. Starting
                    // another would supersede it, and the Connect would then skip choosing a model
                    // and the test, leaving "Connected" with nothing to suggest with.
                    guard self.openAICompatibleConnectionModel.state != .connecting else { return }
                    do {
                        let configuration = try self.suggestionSettings.openAICompatibleApprovedConfiguration
                        let apiKey = try self.suggestionSettings.openAICompatibleAPIKey()
                        await self.openAICompatibleConnectionModel.refresh(
                            configuration: configuration,
                            apiKey: apiKey
                        )
                    } catch let error as OpenAICompatibleEndpointError {
                        if case .unapprovedServer = error {
                            self.openAICompatibleConnectionModel.setFailure(error)
                        } else {
                            self.openAICompatibleConnectionModel.invalidate()
                        }
                    } catch {
                        // The saved key could not be read. Say so, or the endpoint would look ready.
                        self.openAICompatibleConnectionModel.invalidate()
                        self.openAICompatibleConnectionModel.setFailure(error)
                    }
                }
            }
            .store(in: &cancellables)

        let configurationChanges: [AnyPublisher<Void, Never>] = [
            suggestionSettings.$openAICompatibleBaseURL.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            suggestionSettings.$endpointCredentialRevision.dropFirst().map { _ in () }.eraseToAnyPublisher()
        ]

        Publishers.MergeMany(configurationChanges)
            .sink { [weak self] _ in
                // Also while another engine is selected (Reset to Defaults switches it first):
                // otherwise the old server's status would come back with the endpoint.
                self?.openAICompatibleConnectionModel.invalidate()
            }
            .store(in: &cancellables)

        // A different model or route is a different request: what health said about the old one no
        // longer holds, and a pause after repeated refusals must lift so the new choice gets a try.
        Publishers.Merge(
            suggestionSettings.$openAICompatibleModelName.dropFirst().removeDuplicates().map { _ in () },
            Publishers.Merge(
                suggestionSettings.$openAICompatibleAPIMode.dropFirst().removeDuplicates().map { _ in () },
                suggestionSettings.connectedExtraParametersChanges
            )
        )
        .sink { [weak self] _ in
            self?.openAICompatibleConnectionModel.resetHealth()
        }
        .store(in: &cancellables)
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
