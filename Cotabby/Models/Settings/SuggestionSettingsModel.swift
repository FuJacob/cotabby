import ApplicationServices
import Combine
import Foundation
import Logging

/// Identifies one of the three user-configurable keyboard shortcuts so the recorder can ask which
/// other action (if any) already owns a proposed key combination before committing it.
enum ShortcutAction: CaseIterable {
    case acceptWord
    case acceptEntireSuggestion
    case toggleTabby

    var displayName: String {
        switch self {
        case .acceptWord: return "Accept Word"
        case .acceptEntireSuggestion: return "Accept Entire Suggestion"
        case .toggleTabby: return "Toggle Cotabby"
        }
    }
}

/// File overview:
/// Owns the durable autocomplete preferences that are shared across the app: engine selection,
/// completion length, indicator appearance, and profile personalization.
///
/// This type is the right owner for these values because they are product settings, not
/// `SuggestionCoordinator` session state. The coordinator should react to settings changes, not
/// persist them itself.
///
/// It is a thin `@Published` facade: the durable values themselves live in the pure
/// `SuggestionSettingsData`, and all load / migrate / persist mechanics live in
/// `SuggestionSettingsStore` (which is unit-tested in isolation). The facade keeps the `@Published`
/// properties (so SwiftUI observation and the `$`-projected publishers keep working), applies the
/// cross-field keybinding rules, and routes each setter through the store.
@MainActor
final class SuggestionSettingsModel: ObservableObject {
    @Published private(set) var isGloballyEnabled: Bool
    /// The settings model owns pause lifetime so views and services observe one shared state.
    @Published private(set) var pauseState: SuggestionPauseState?
    @Published private(set) var showIndicator: Bool
    /// Whether the keycap hint (the small pill that teaches the accept key) is drawn after ghost text.
    @Published private(set) var showAcceptanceHint: Bool
    /// AppDelegate observes this presentation-only preference to enable the debug panels live.
    /// Kept outside SuggestionSettingsSnapshot so changing it cannot restart generation.
    @Published private(set) var showDevelopmentDebugOverlays: Bool
    @Published private(set) var disabledAppRules: [DisabledApplicationRule]
    /// Whether Cotabby should suggest inside integrated terminals (VS Code / Cursor xterm.js
    /// surfaces). Off by default: a terminal's own completion/history conflicts with ghost text and
    /// overlaps command output. Power users who want it can opt back in from the Apps settings pane.
    @Published private(set) var suggestInIntegratedTerminals: Bool
    /// Whether Cotabby should suggest in Ghostty, which reports no cursor, by finding the cursor in a
    /// picture of its window. Off by default for everyone, because it needs those pictures and a
    /// suggestion on the wrong line would be typed into a live shell. `TerminalCursorTracker` reads it
    /// live and does nothing while it is off.
    @Published private(set) var suggestInGhostty: Bool
    @Published private(set) var customSuggestionTextColorHex: String?
    @Published private(set) var ghostTextOpacity: Double
    /// Multiplier the overlay applies on top of the caret-approximated ghost-text size. Read live by
    /// `OverlayController` at present time (like `ghostTextOpacity`), so it is intentionally not part
    /// of the generation-facing `SuggestionSettingsSnapshot` — it changes presentation, not requests.
    @Published private(set) var ghostTextSizeMultiplier: Double
    /// Point-size floor and ceiling for ghost text, applied after `ghostTextSizeMultiplier` so they
    /// are absolute. Read live by `OverlayController` for the same reason the multiplier is: they
    /// change presentation, not the generation request.
    @Published private(set) var ghostFontSizeFloor: Double
    @Published private(set) var ghostFontSizeCeiling: Double
    @Published private(set) var selectedEngine: SuggestionEngineKind
    /// The endpoint's provider; it chooses which provider's API key is sent. Only Connect changes
    /// it, together with the base URL (see `approveOpenAICompatibleEndpoint`).
    @Published private(set) var openAICompatibleProvider: OpenAICompatibleProvider
    @Published private(set) var openAICompatibleBaseURL: String
    @Published private(set) var openAICompatibleModelName: String
    @Published private(set) var openAICompatibleAPIMode: OpenAICompatibleAPIMode
    /// Validated extra request JSON per server; see `OpenAICompatibleExtraParameters.storageKey`.
    @Published private(set) var endpointExtraParametersByServer: [String: String]
    /// Non-secret change token that lets lifecycle observers react to Keychain updates without
    /// publishing the credential itself.
    @Published private(set) var endpointCredentialRevision: UInt64 = 0
    /// The endpoint server the user approved with Connect, mirrored from the Keychain. It starts at
    /// `.nothingApproved` and only `restoreOpenAICompatibleOriginApproval()` loads the stored record,
    /// so a model that never restored (tests, previews, the XCTest host) sends nothing to any endpoint.
    @Published private(set) var openAICompatibleOriginApproval: OpenAICompatibleOriginApproval = .nothingApproved
    @Published private(set) var selectedWordCountPreset: SuggestionWordCountPreset
    /// When true, the active length budget reads `customWordCountLowWords...HighWords` and the
    /// curated `selectedWordCountPreset` is ignored for generation (but preserved as the value the
    /// picker snaps back to if the user turns Custom off again).
    @Published private(set) var isUsingCustomWordCountRange: Bool
    @Published private(set) var customWordCountLowWords: Int
    @Published private(set) var customWordCountHighWords: Int
    @Published private(set) var isClipboardContextEnabled: Bool
    /// When on (the default), prompts may state which app, window, domain, and field the user is
    /// typing in. See `SurfaceContextComposer` for what is actually rendered.
    @Published private(set) var isSurfaceContextEnabled: Bool
    @Published private(set) var isFastModeEnabled: Bool
    /// When on, a misspelled committed word hides the normal continuation (see the typo gate).
    @Published private(set) var suppressCompletionsOnTypo: Bool
    /// When on (and `suppressCompletionsOnTypo` is also on), a misspelled committed word is offered a
    /// green spell-checker correction the user can accept to replace the typo.
    @Published private(set) var offerTypoCorrections: Bool
    /// Bundled SymSpell languages eligible for frequency-ranked corrections. This remains separate
    /// from response languages because model prompting and deterministic autocorrection are distinct
    /// user policies.
    @Published private(set) var enabledSpellingDictionaryCodes: [String]
    /// When on (and typo suppression is on), pressing Space after a misspelled word applies the best
    /// local correction immediately. Kept opt-in because this changes text without confirmation.
    @Published private(set) var automaticallyFixTypos: Bool
    /// Words the user took back from an automatic fix, oldest first (see `KeptSpellings`). Not part of
    /// `SuggestionSettingsSnapshot`: a snapshot change restarts the suggestion pipeline, and this list
    /// changes while the user is typing. `CurrentWordSpellChecker` asks for it directly instead.
    @Published private(set) var keptSpellings: [String]
    /// Whether the Performance pane is recording per-request latency. Defaults to false so the
    /// default user never pays any extra storage or write cost — recording only kicks in once the
    /// user opts in from Settings.
    @Published private(set) var isPerformanceTrackingEnabled: Bool
    /// UI-facing preference for pausing suggestions in Low Power Mode.
    @Published private(set) var isLowPowerModeAutoDisableEnabled: Bool
    /// Whether Cotabby's status item is inserted into the menu bar. The process and suggestion
    /// pipeline remain active when hidden; launching the app again opens Settings as the recovery path.
    @Published private(set) var isMenuBarIconVisible: Bool
    /// Whether the accepted-word counter is drawn next to the menu bar icon. Off hides the badge
    /// entirely; the count itself keeps accruing so toggling it back on restores the running total.
    @Published private(set) var isMenuBarWordCountVisible: Bool
    /// How suggestions are presented (inline ghost text vs popup card vs auto).
    @Published private(set) var mirrorPreference: MirrorPreference
    @Published private(set) var userName: String
    @Published private(set) var customRules: [String]
    @Published private(set) var responseLanguages: [String]
    /// Free-form user-authored context (glossary, jargon, style notes) injected into every
    /// completion request. Empty string when unset. Length-capped on write so an accidental paste
    /// of a huge document can't blow out the model's context window; whitespace is kept as typed
    /// (see `SuggestionSettingsStore.normalizedExtendedContext`).
    @Published private(set) var extendedContext: String
    @Published private(set) var debounceMilliseconds: Int
    @Published private(set) var focusPollIntervalMilliseconds: Int
    @Published private(set) var isMultiLineEnabled: Bool
    /// The UI controls request timing here; the immutable snapshot carries this choice to the
    /// coordinator so generation never needs to observe a SwiftUI-facing model directly.
    @Published private(set) var suggestWithinWords: Bool
    /// A presentation choice, separate from request timing and prediction length. Keeping the
    /// full prediction lets the session reveal its next word without waiting for another model run.
    @Published private(set) var showFollowingWords: Bool
    /// Normalized trigger prefixes (default `["@"]`) that pause autocomplete for the active token
    /// immediately before the caret so host popovers keep Tab. Travels in `snapshot` for the
    /// suggestion pipeline and is read live by inline-command gates for `:` and `/`.
    @Published private(set) var suppressedTriggerPrefixes: [String]
    /// Whether the inline `:emoji:` picker is active. Read live by `EmojiPickerController` at event
    /// time, so toggling it takes effect on the next keystroke without restarting capture.
    @Published private(set) var isEmojiPickerEnabled: Bool
    /// Whether the inline `/macro` preview is active. Read live by `MacroController` at event time,
    /// so toggling it takes effect on the next keystroke without restarting capture.
    @Published private(set) var isMacroExpansionEnabled: Bool
    /// Emoji-customization preferences, read live by the picker's variant resolver at match time.
    @Published private(set) var preferredEmojiSkinTone: EmojiSkinTone
    @Published private(set) var preferredEmojiGender: EmojiGender
    @Published private(set) var autoAcceptTrailingPunctuation: Bool
    @Published private(set) var addSpaceAfterAccept: Bool
    @Published private(set) var streamSuggestionsWhileGenerating: Bool
    /// The store owns durability; snapshots carry this live choice to the coordinator.
    @Published private(set) var predictAheadWhileTyping: Bool
    /// Whether a newly shown suggestion fades in. Read live by `OverlayController` at present time, so
    /// toggling it takes effect on the very next suggestion without any subscription bookkeeping. Not
    /// part of `snapshot`: it never reaches generation, only the overlay renderer.
    @Published private(set) var fadeInSuggestions: Bool
    /// Duration of the fade-in ramp in seconds. Read live by `OverlayController` alongside
    /// `fadeInSuggestions`, so dragging the speed slider takes effect on the next suggestion. Lower is
    /// a faster fade. Like `fadeInSuggestions`, it never reaches generation, only the overlay renderer.
    @Published private(set) var fadeInDurationSeconds: Double
    /// Whether suggestions are drawn bold and/or italic. Like the fade settings these are read live
    /// by `OverlayController` when it draws, and never reach generation or the snapshot.
    @Published private(set) var isGhostTextBold: Bool
    @Published private(set) var isGhostTextItalic: Bool
    /// When on, the ghost is drawn at exactly the size measured for the host's own text: the size
    /// multiplier and the floor/ceiling are not applied. Read live by `OverlayController`, so it
    /// takes effect on the next suggestion; like the size settings it never reaches generation.
    @Published private(set) var matchesHostTextSize: Bool
    /// Each shortcut is published as one binding, so observers never see a key code paired with
    /// the previous binding's modifiers or label.
    @Published private(set) var acceptanceBinding: SuggestionShortcutBindingSettings
    /// The Accept Entire Suggestion slot: unbound, a one-press key, or a double press of the Accept
    /// Word key. Edited only through `AcceptanceShortcuts` transitions, which keep it consistent
    /// with `acceptanceBinding`.
    @Published private(set) var fullAcceptanceShortcut: FullAcceptanceShortcut
    /// User-configurable hotkey that flips `isGloballyEnabled`. Defaults to unbound so the user has
    /// to opt in; without a binding the listener tap for this hotkey is never installed.
    @Published private(set) var globalToggleBinding: SuggestionShortcutBindingSettings
    /// Per-app accept/full-accept overrides. Published so the input monitor's event-time provider
    /// closures (via `ShortcutResolver`) and the Apps settings pane both observe the live list.
    @Published private(set) var perAppShortcutOverrides: [PerAppShortcutOverride]
    /// Whether Tab moves to the next field instead of accepting in single-line fields.
    @Published private(set) var tabLeavesSingleLineFields: Bool
    @Published private(set) var acceptanceGranularity: AcceptanceGranularity
    @Published private(set) var isPowerBasedModelSwitchingEnabled: Bool
    /// Retry with the Open Source model when Apple Intelligence rejects the text's language.
    /// Read live by `SuggestionEngineRouter` at request time.
    @Published private(set) var isAppleLanguageFallbackEnabled: Bool
    /// Keep the fallback model loaded while Apple Intelligence is selected (see `AppDelegate`).
    @Published private(set) var keepsFallbackModelLoaded: Bool
    @Published private(set) var batteryEngine: SuggestionEngineKind
    @Published private(set) var batteryModelFilename: String
    @Published private(set) var batteryEndpointModelName: String
    @Published private(set) var pluggedInEngine: SuggestionEngineKind
    @Published private(set) var pluggedInModelFilename: String
    @Published private(set) var pluggedInEndpointModelName: String

    /// Owns the on-disk keys, defaults, migrations, and per-field writes. The facade holds one and
    /// routes every load and save through it.
    private let store: SuggestionSettingsStore
    private let endpointCredentialStore: OpenAICompatibleCredentialStoring

    /// Retained so `resetToDefaults` can re-resolve the same first-launch values the app shipped with
    /// (a few defaults — word-count preset, profile name, debounce/poll cadence — come from here).
    private let configuration: SuggestionConfiguration
    private var pauseExpirationTimer: Timer?

    convenience init(
        configuration: SuggestionConfiguration,
        userDefaults: UserDefaults = .standard
    ) {
        self.init(
            configuration: configuration,
            userDefaults: userDefaults,
            endpointCredentialStore: InMemoryOpenAICompatibleCredentialStore()
        )
    }

    init(
        configuration: SuggestionConfiguration,
        userDefaults: UserDefaults = .standard,
        endpointCredentialStore: OpenAICompatibleCredentialStoring
    ) {
        let store = SuggestionSettingsStore(userDefaults: userDefaults)
        let data = store.load(configuration: configuration)
        self.store = store
        self.endpointCredentialStore = endpointCredentialStore
        self.configuration = configuration

        isGloballyEnabled = data.isGloballyEnabled
        pauseState = data.pauseState
        showIndicator = data.showIndicator
        showAcceptanceHint = data.showAcceptanceHint
        showDevelopmentDebugOverlays = data.presentation.showDevelopmentDebugOverlays
        disabledAppRules = data.disabledAppRules
        suggestInIntegratedTerminals = data.suggestInIntegratedTerminals
        suggestInGhostty = data.suggestInGhostty
        customSuggestionTextColorHex = data.customSuggestionTextColorHex
        ghostTextOpacity = data.ghostTextOpacity
        ghostTextSizeMultiplier = data.ghostTextSizeMultiplier
        ghostFontSizeFloor = data.ghostFontSizeFloor
        ghostFontSizeCeiling = data.ghostFontSizeCeiling
        selectedEngine = data.selectedEngine
        openAICompatibleProvider = data.openAICompatibleProvider
        openAICompatibleBaseURL = data.openAICompatibleBaseURL
        openAICompatibleModelName = data.openAICompatibleModelName
        openAICompatibleAPIMode = data.openAICompatibleAPIMode
        endpointExtraParametersByServer = data.endpointExtraParametersByServer
        selectedWordCountPreset = data.selectedWordCountPreset
        isUsingCustomWordCountRange = data.isUsingCustomWordCountRange
        customWordCountLowWords = data.customWordCountLowWords
        customWordCountHighWords = data.customWordCountHighWords
        isClipboardContextEnabled = data.isClipboardContextEnabled
        isSurfaceContextEnabled = data.isSurfaceContextEnabled
        isFastModeEnabled = data.isFastModeEnabled
        suppressCompletionsOnTypo = data.suppressCompletionsOnTypo
        offerTypoCorrections = data.offerTypoCorrections
        enabledSpellingDictionaryCodes = data.enabledSpellingDictionaryCodes
        automaticallyFixTypos = data.automaticallyFixTypos
        keptSpellings = data.keptSpellings
        isPerformanceTrackingEnabled = data.isPerformanceTrackingEnabled
        isLowPowerModeAutoDisableEnabled = data.isLowPowerModeAutoDisableEnabled
        isMenuBarIconVisible = data.isMenuBarIconVisible
        isMenuBarWordCountVisible = data.isMenuBarWordCountVisible
        mirrorPreference = data.mirrorPreference
        userName = data.userName
        customRules = data.customRules
        responseLanguages = data.responseLanguages
        extendedContext = data.extendedContext
        debounceMilliseconds = data.debounceMilliseconds
        focusPollIntervalMilliseconds = data.focusPollIntervalMilliseconds
        isMultiLineEnabled = data.isMultiLineEnabled
        suggestWithinWords = data.suggestWithinWords
        showFollowingWords = data.showFollowingWords
        suppressedTriggerPrefixes = data.suppressedTriggerPrefixes
        isEmojiPickerEnabled = data.isEmojiPickerEnabled
        isMacroExpansionEnabled = data.isMacroExpansionEnabled
        preferredEmojiSkinTone = data.preferredEmojiSkinTone
        preferredEmojiGender = data.preferredEmojiGender
        autoAcceptTrailingPunctuation = data.autoAcceptTrailingPunctuation
        addSpaceAfterAccept = data.addSpaceAfterAccept
        streamSuggestionsWhileGenerating = data.streamSuggestionsWhileGenerating
        predictAheadWhileTyping = data.predictAheadWhileTyping
        fadeInSuggestions = data.fadeInSuggestions
        fadeInDurationSeconds = data.fadeInDurationSeconds
        isGhostTextBold = data.isGhostTextBold
        isGhostTextItalic = data.isGhostTextItalic
        matchesHostTextSize = data.matchesHostTextSize
        acceptanceBinding = data.shortcuts.acceptance
        fullAcceptanceShortcut = data.shortcuts.fullAcceptance
        globalToggleBinding = data.shortcuts.globalToggle
        perAppShortcutOverrides = data.perAppShortcutOverrides
        tabLeavesSingleLineFields = data.tabLeavesSingleLineFields
        acceptanceGranularity = data.acceptanceGranularity
        isPowerBasedModelSwitchingEnabled = data.isPowerBasedModelSwitchingEnabled
        isAppleLanguageFallbackEnabled = data.isAppleLanguageFallbackEnabled
        keepsFallbackModelLoaded = data.keepsFallbackModelLoaded
        batteryEngine = data.batteryEngine
        batteryModelFilename = data.batteryModelFilename
        batteryEndpointModelName = data.batteryEndpointModelName
        pluggedInEngine = data.pluggedInEngine
        pluggedInModelFilename = data.pluggedInModelFilename
        pluggedInEndpointModelName = data.pluggedInEndpointModelName
        schedulePauseExpirationIfNeeded()
    }

    /// Restores every preference this facade owns to its first-launch default and persists the reset.
    ///
    /// The store clears its keys and re-resolves defaults; this then re-fans the pristine values across
    /// the `@Published` properties so SwiftUI, the snapshot publisher, and every live reader (overlay,
    /// input monitor, coordinator) pick up the defaults immediately, with no relaunch. The assignment
    /// list mirrors `init` on purpose — `test_resetToDefaults_restoresEveryFieldToItsDefault` fails if
    /// the two ever drift. Scope matches the store's `allPreferenceDefaultsKeys`: unrelated app state
    /// (onboarding, the lifetime accepted-word count, emoji history, the login-item flag) is left
    /// untouched, and so is menu bar icon visibility, whose key is not in that list.
    func resetToDefaults() {
        let data = store.resetToDefaults(configuration: configuration)

        isGloballyEnabled = data.isGloballyEnabled
        pauseState = data.pauseState
        showIndicator = data.showIndicator
        showAcceptanceHint = data.showAcceptanceHint
        showDevelopmentDebugOverlays = data.presentation.showDevelopmentDebugOverlays
        disabledAppRules = data.disabledAppRules
        suggestInIntegratedTerminals = data.suggestInIntegratedTerminals
        suggestInGhostty = data.suggestInGhostty
        customSuggestionTextColorHex = data.customSuggestionTextColorHex
        ghostTextOpacity = data.ghostTextOpacity
        ghostTextSizeMultiplier = data.ghostTextSizeMultiplier
        ghostFontSizeFloor = data.ghostFontSizeFloor
        ghostFontSizeCeiling = data.ghostFontSizeCeiling
        selectedEngine = data.selectedEngine
        openAICompatibleProvider = data.openAICompatibleProvider
        openAICompatibleBaseURL = data.openAICompatibleBaseURL
        openAICompatibleModelName = data.openAICompatibleModelName
        openAICompatibleAPIMode = data.openAICompatibleAPIMode
        endpointExtraParametersByServer = data.endpointExtraParametersByServer
        selectedWordCountPreset = data.selectedWordCountPreset
        isUsingCustomWordCountRange = data.isUsingCustomWordCountRange
        customWordCountLowWords = data.customWordCountLowWords
        customWordCountHighWords = data.customWordCountHighWords
        isClipboardContextEnabled = data.isClipboardContextEnabled
        isSurfaceContextEnabled = data.isSurfaceContextEnabled
        isFastModeEnabled = data.isFastModeEnabled
        suppressCompletionsOnTypo = data.suppressCompletionsOnTypo
        offerTypoCorrections = data.offerTypoCorrections
        enabledSpellingDictionaryCodes = data.enabledSpellingDictionaryCodes
        automaticallyFixTypos = data.automaticallyFixTypos
        keptSpellings = data.keptSpellings
        isPerformanceTrackingEnabled = data.isPerformanceTrackingEnabled
        isLowPowerModeAutoDisableEnabled = data.isLowPowerModeAutoDisableEnabled
        isMenuBarIconVisible = data.isMenuBarIconVisible
        isMenuBarWordCountVisible = data.isMenuBarWordCountVisible
        mirrorPreference = data.mirrorPreference
        userName = data.userName
        customRules = data.customRules
        responseLanguages = data.responseLanguages
        extendedContext = data.extendedContext
        debounceMilliseconds = data.debounceMilliseconds
        focusPollIntervalMilliseconds = data.focusPollIntervalMilliseconds
        isMultiLineEnabled = data.isMultiLineEnabled
        suggestWithinWords = data.suggestWithinWords
        showFollowingWords = data.showFollowingWords
        suppressedTriggerPrefixes = data.suppressedTriggerPrefixes
        isEmojiPickerEnabled = data.isEmojiPickerEnabled
        isMacroExpansionEnabled = data.isMacroExpansionEnabled
        preferredEmojiSkinTone = data.preferredEmojiSkinTone
        preferredEmojiGender = data.preferredEmojiGender
        autoAcceptTrailingPunctuation = data.autoAcceptTrailingPunctuation
        addSpaceAfterAccept = data.addSpaceAfterAccept
        streamSuggestionsWhileGenerating = data.streamSuggestionsWhileGenerating
        predictAheadWhileTyping = data.predictAheadWhileTyping
        fadeInSuggestions = data.fadeInSuggestions
        fadeInDurationSeconds = data.fadeInDurationSeconds
        isGhostTextBold = data.isGhostTextBold
        isGhostTextItalic = data.isGhostTextItalic
        matchesHostTextSize = data.matchesHostTextSize
        acceptanceBinding = data.shortcuts.acceptance
        fullAcceptanceShortcut = data.shortcuts.fullAcceptance
        globalToggleBinding = data.shortcuts.globalToggle
        perAppShortcutOverrides = data.perAppShortcutOverrides
        tabLeavesSingleLineFields = data.tabLeavesSingleLineFields
        acceptanceGranularity = data.acceptanceGranularity
        isPowerBasedModelSwitchingEnabled = data.isPowerBasedModelSwitchingEnabled
        isAppleLanguageFallbackEnabled = data.isAppleLanguageFallbackEnabled
        keepsFallbackModelLoaded = data.keepsFallbackModelLoaded
        batteryEngine = data.batteryEngine
        batteryModelFilename = data.batteryModelFilename
        batteryEndpointModelName = data.batteryEndpointModelName
        pluggedInEngine = data.pluggedInEngine
        pluggedInModelFilename = data.pluggedInModelFilename
        pluggedInEndpointModelName = data.pluggedInEndpointModelName
        deleteEveryEndpointAPIKey()
        // Withdraw the approval in memory even if the Keychain write fails, so the reset never
        // leaves a server approved. The sentinel (not a delete) keeps the upgrade adoption one-shot.
        openAICompatibleOriginApproval = .nothingApproved
        do {
            try endpointCredentialStore.saveApprovedOriginRecord(OpenAICompatibleOriginApproval.nothingApproved.record)
        } catch {
            CotabbyLogger.app.error(
                "Failed to clear endpoint server approval during settings reset: \(error.localizedDescription)"
            )
        }
        schedulePauseExpirationIfNeeded()
    }

    /// Cohesive read model for non-UI consumers and persistence-oriented tests.
    ///
    /// SwiftUI-facing properties remain individually `@Published` for source compatibility. This
    /// projection gives new code subsystem-owned settings without duplicating durable state or
    /// changing when `objectWillChange` fires.
    var domainSettings: SuggestionSettingsData {
        SuggestionSettingsData(
            general: SuggestionGeneralSettings(
                isGloballyEnabled: isGloballyEnabled,
                pauseState: pauseState,
                disabledAppRules: disabledAppRules,
                suggestInIntegratedTerminals: suggestInIntegratedTerminals,
                suggestInGhostty: suggestInGhostty,
                isPerformanceTrackingEnabled: isPerformanceTrackingEnabled,
                isLowPowerModeAutoDisableEnabled: isLowPowerModeAutoDisableEnabled
            ),
            engine: SuggestionEngineSettings(
                selectedEngine: selectedEngine,
                openAICompatibleProvider: openAICompatibleProvider,
                openAICompatibleBaseURL: openAICompatibleBaseURL,
                openAICompatibleModelName: openAICompatibleModelName,
                openAICompatibleAPIMode: openAICompatibleAPIMode,
                endpointExtraParametersByServer: endpointExtraParametersByServer,
                isPowerBasedModelSwitchingEnabled: isPowerBasedModelSwitchingEnabled,
                batteryEngine: batteryEngine,
                batteryModelFilename: batteryModelFilename,
                batteryEndpointModelName: batteryEndpointModelName,
                pluggedInEngine: pluggedInEngine,
                pluggedInModelFilename: pluggedInModelFilename,
                pluggedInEndpointModelName: pluggedInEndpointModelName,
                isAppleLanguageFallbackEnabled: isAppleLanguageFallbackEnabled,
                keepsFallbackModelLoaded: keepsFallbackModelLoaded
            ),
            completion: SuggestionCompletionSettings(
                selectedWordCountPreset: selectedWordCountPreset,
                isUsingCustomWordCountRange: isUsingCustomWordCountRange,
                customWordCountLowWords: customWordCountLowWords,
                customWordCountHighWords: customWordCountHighWords,
                debounceMilliseconds: debounceMilliseconds,
                focusPollIntervalMilliseconds: focusPollIntervalMilliseconds,
                isMultiLineEnabled: isMultiLineEnabled,
                suggestWithinWords: suggestWithinWords,
                showFollowingWords: showFollowingWords,
                suppressedTriggerPrefixes: suppressedTriggerPrefixes,
                autoAcceptTrailingPunctuation: autoAcceptTrailingPunctuation,
                addSpaceAfterAccept: addSpaceAfterAccept,
                streamSuggestionsWhileGenerating: streamSuggestionsWhileGenerating,
                predictAheadWhileTyping: predictAheadWhileTyping,
                acceptanceGranularity: acceptanceGranularity
            ),
            context: SuggestionContextSettings(
                isClipboardContextEnabled: isClipboardContextEnabled,
                isSurfaceContextEnabled: isSurfaceContextEnabled,
                isFastModeEnabled: isFastModeEnabled,
                userName: userName,
                customRules: customRules,
                responseLanguages: responseLanguages,
                extendedContext: extendedContext
            ),
            correction: SuggestionCorrectionSettings(
                suppressCompletionsOnTypo: suppressCompletionsOnTypo,
                offerTypoCorrections: offerTypoCorrections,
                enabledSpellingDictionaryCodes: enabledSpellingDictionaryCodes,
                automaticallyFixTypos: automaticallyFixTypos,
                keptSpellings: keptSpellings
            ),
            presentation: SuggestionPresentationSettings(
                showIndicator: showIndicator,
                showAcceptanceHint: showAcceptanceHint,
                customSuggestionTextColorHex: customSuggestionTextColorHex,
                ghostTextOpacity: ghostTextOpacity,
                ghostTextSizeMultiplier: ghostTextSizeMultiplier,
                ghostFontSizeFloor: ghostFontSizeFloor,
                ghostFontSizeCeiling: ghostFontSizeCeiling,
                isMenuBarIconVisible: isMenuBarIconVisible,
                isMenuBarWordCountVisible: isMenuBarWordCountVisible,
                mirrorPreference: mirrorPreference,
                fadeInSuggestions: fadeInSuggestions,
                fadeInDurationSeconds: fadeInDurationSeconds,
                isGhostTextBold: isGhostTextBold,
                isGhostTextItalic: isGhostTextItalic,
                matchesHostTextSize: matchesHostTextSize,
                showDevelopmentDebugOverlays: showDevelopmentDebugOverlays
            ),
            inlineFeatures: SuggestionInlineFeatureSettings(
                isEmojiPickerEnabled: isEmojiPickerEnabled,
                isMacroExpansionEnabled: isMacroExpansionEnabled,
                preferredEmojiSkinTone: preferredEmojiSkinTone,
                preferredEmojiGender: preferredEmojiGender
            ),
            shortcuts: SuggestionShortcutSettings(
                acceptance: acceptanceBinding,
                fullAcceptance: fullAcceptanceShortcut,
                globalToggle: globalToggleBinding,
                perAppOverrides: perAppShortcutOverrides,
                tabLeavesSingleLineFields: tabLeavesSingleLineFields
            )
        )
    }

    var snapshot: SuggestionSettingsSnapshot {
        let settings = domainSettings
        return SuggestionSettingsSnapshot(
            isGloballyEnabled: settings.general.isGloballyEnabled,
            isTemporarilyPaused: settings.general.pauseState?.isActive() == true,
            disabledAppBundleIdentifiers: Set(settings.general.disabledAppRules.map(\.bundleIdentifier)),
            suggestInIntegratedTerminals: settings.general.suggestInIntegratedTerminals,
            suggestInGhostty: settings.general.suggestInGhostty,
            isLowPowerModeAutoDisableEnabled: settings.general.isLowPowerModeAutoDisableEnabled,
            selectedEngine: settings.engine.selectedEngine,
            selectedWordCountPreset: settings.completion.selectedWordCountPreset,
            isUsingCustomWordCountRange: settings.completion.isUsingCustomWordCountRange,
            customWordCountRange: SuggestionWordRange.clamped(
                low: settings.completion.customWordCountLowWords,
                high: settings.completion.customWordCountHighWords
            ),
            isClipboardContextEnabled: settings.context.isClipboardContextEnabled,
            isSurfaceContextEnabled: settings.context.isSurfaceContextEnabled,
            userName: settings.context.userName,
            customRules: settings.context.customRules,
            extendedContext: settings.context.extendedContext,
            responseLanguages: settings.context.responseLanguages,
            debounceMilliseconds: settings.completion.debounceMilliseconds,
            focusPollIntervalMilliseconds: settings.completion.focusPollIntervalMilliseconds,
            isMultiLineEnabled: settings.completion.isMultiLineEnabled,
            suggestWithinWords: settings.completion.suggestWithinWords,
            showFollowingWords: settings.completion.showFollowingWords,
            suppressedTriggerPrefixes: settings.completion.suppressedTriggerPrefixes,
            autoAcceptTrailingPunctuation: settings.completion.autoAcceptTrailingPunctuation,
            addSpaceAfterAccept: settings.completion.addSpaceAfterAccept,
            streamSuggestionsWhileGenerating: settings.completion.streamSuggestionsWhileGenerating,
            predictAheadWhileTyping: settings.completion.predictAheadWhileTyping,
            isFastModeEnabled: settings.context.isFastModeEnabled,
            mirrorPreference: settings.presentation.mirrorPreference,
            acceptanceGranularity: settings.completion.acceptanceGranularity,
            suppressCompletionsOnTypo: settings.correction.suppressCompletionsOnTypo,
            offerTypoCorrections: settings.correction.offerTypoCorrections,
            enabledSpellingDictionaryCodes: settings.correction.enabledSpellingDictionaryCodes,
            automaticallyFixTypos: settings.correction.automaticallyFixTypos,
            doubleTapAcceptsEntireSuggestion: settings.shortcuts.fullAcceptance.isDoubleTap,
            tabLeavesSingleLineFields: settings.shortcuts.tabLeavesSingleLineFields,
            fullAcceptanceOverrideBundleIdentifiers: PerAppShortcutOverride.bundleIdentifiersOverridingFullAcceptance(
                in: settings.shortcuts.perAppOverrides
            )
        )
    }

    func selectEngine(_ engine: SuggestionEngineKind) {
        guard selectedEngine != engine else {
            return
        }

        selectedEngine = engine
        store.saveSelectedEngine(engine)
    }

    func setOpenAICompatibleBaseURL(_ baseURL: String) {
        guard openAICompatibleBaseURL != baseURL else { return }
        openAICompatibleBaseURL = baseURL
        store.saveOpenAICompatibleBaseURL(baseURL)
    }

    func setOpenAICompatibleModelName(_ modelName: String) {
        guard openAICompatibleModelName != modelName else { return }
        openAICompatibleModelName = modelName
        store.saveOpenAICompatibleModelName(modelName)
    }

    func setOpenAICompatibleAPIMode(_ mode: OpenAICompatibleAPIMode) {
        guard openAICompatibleAPIMode != mode else { return }
        openAICompatibleAPIMode = mode
        store.saveOpenAICompatibleAPIMode(mode)
    }

    /// The stored endpoint fields, validated. This answers "is the URL well formed?" only; anything
    /// that sends a request must use `openAICompatibleApprovedConfiguration` instead.
    var openAICompatibleConfiguration: OpenAICompatibleEndpointConfiguration {
        get throws {
            try OpenAICompatibleEndpointConfiguration(
                baseURLString: openAICompatibleBaseURL,
                modelName: openAICompatibleModelName,
                apiMode: openAICompatibleAPIMode,
                // Only this server's fields: another provider's, or another Custom server's, never leak.
                extraParameters: Self.extraParameters(
                    in: endpointExtraParametersByServer,
                    for: Self.apiKeyOwner(provider: openAICompatibleProvider, baseURLString: openAICompatibleBaseURL)
                )
            )
        }
    }

    /// The saved extra-parameters text for exactly the server in `owner`, empty when it has none.
    func openAICompatibleExtraParameters(for owner: OpenAICompatibleAPIKeyOwner) -> String {
        Self.extraParametersText(in: endpointExtraParametersByServer, for: owner)
    }

    private static func extraParametersText(
        in entries: [String: String],
        for owner: OpenAICompatibleAPIKeyOwner
    ) -> String {
        OpenAICompatibleExtraParameters.storageKey(for: owner).flatMap { entries[$0] } ?? ""
    }

    private static func extraParameters(
        in entries: [String: String],
        for owner: OpenAICompatibleAPIKeyOwner
    ) -> OpenAICompatibleExtraParameters {
        (try? OpenAICompatibleExtraParameters(text: extraParametersText(in: entries, for: owner))) ?? .none
    }

    /// Fires when the fields sent with the connected server's requests change. Saving fields for a
    /// server the user is only looking at, or reformatting the JSON, changes no request, so neither may
    /// clear the connected server's status or lift its pause; hence the parsed values are compared, not
    /// the text. Built from the emitted values because `@Published` publishes from `willSet`, when the
    /// properties still hold the old ones.
    var connectedExtraParametersChanges: AnyPublisher<Void, Never> {
        Publishers.CombineLatest3($openAICompatibleProvider, $openAICompatibleBaseURL, $endpointExtraParametersByServer)
            .map { provider, baseURL, entries in
                Self.extraParameters(in: entries, for: Self.apiKeyOwner(provider: provider, baseURLString: baseURL))
            }
            .removeDuplicates()
            .dropFirst()
            .map { _ in () }
            .eraseToAnyPublisher()
    }

    /// Validates and saves the extra request fields for exactly the server in `owner`. Invalid text or
    /// an address Cotabby would not call throws and changes nothing, so a half-typed object never
    /// reaches a request; blank text removes the fields.
    func setOpenAICompatibleExtraParameters(_ text: String, for owner: OpenAICompatibleAPIKeyOwner) throws {
        let parameters = try OpenAICompatibleExtraParameters(text: text)
        guard let key = OpenAICompatibleExtraParameters.storageKey(for: owner) else {
            throw OpenAICompatibleEndpointError.invalidBaseURL
        }
        var updated = endpointExtraParametersByServer
        updated[key] = parameters.isEmpty ? nil : text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard updated != endpointExtraParametersByServer else { return }
        endpointExtraParametersByServer = updated
        store.saveOpenAICompatibleExtraParameters(updated)
    }

    /// Why the endpoint cannot be used as configured, or nil when it can. The sidebar's attention
    /// dot and the Engine & Model pane's callout both read this, so a dot always has a callout
    /// explaining it. An empty model name passes URL validation but still cannot serve a request,
    /// and a server the user has not approved with Connect receives nothing, so both are reported.
    var openAICompatibleConfigurationError: String? {
        do {
            let configuration = try openAICompatibleApprovedConfiguration
            return configuration.modelName.isEmpty
                ? OpenAICompatibleEndpointError.emptyModelName.localizedDescription
                : nil
        } catch {
            return error.localizedDescription
        }
    }

    /// The endpoint configuration, only when its server and provider are the ones the user approved
    /// with Connect.
    ///
    /// Generation, Ollama warmup, and model discovery all read this, so a server URL or provider that
    /// changed outside Settings (any same-user process can write the defaults) receives neither the
    /// user's text nor the API key. It throws `unapprovedServer` instead, which Settings shows as a
    /// request to confirm the server.
    var openAICompatibleApprovedConfiguration: OpenAICompatibleEndpointConfiguration {
        get throws {
            let configuration = try openAICompatibleConfiguration
            guard isApproved(configuration) else {
                throw OpenAICompatibleEndpointError.unapprovedServer(configuration.baseURL.absoluteString)
            }
            return configuration
        }
    }

    /// True when the configured address is valid but its server or provider is not the approved one,
    /// the state in which Settings asks the user to press Connect.
    var openAICompatibleServerNeedsApproval: Bool {
        guard let configuration = try? openAICompatibleConfiguration else { return false }
        return !isApproved(configuration)
    }

    private func isApproved(_ configuration: OpenAICompatibleEndpointConfiguration) -> Bool {
        OpenAICompatibleOriginApprovalPolicy.allows(
            configuration,
            provider: openAICompatibleProvider,
            approval: openAICompatibleOriginApproval
        )
    }

    /// Connect: validate the typed address, record its server as approved, then make it (and its
    /// provider) the configured endpoint. Writing the Keychain record first means a failure leaves
    /// the approval, the address, and the provider exactly as they were. The provider changes only
    /// here, together with the address, so a provider's key is never sent to another provider's
    /// server. With no provider given it is detected from the address. Returns the configuration to
    /// connect with.
    @discardableResult
    func approveOpenAICompatibleEndpoint(
        baseURLString: String,
        provider: OpenAICompatibleProvider? = nil
    ) throws -> OpenAICompatibleEndpointConfiguration {
        let configuration = try endpointConfiguration(baseURLString: baseURLString)
        guard let origin = OpenAICompatibleEndpointOrigin(url: configuration.baseURL) else {
            throw OpenAICompatibleEndpointError.invalidBaseURL
        }
        let resolvedProvider = provider ?? OpenAICompatibleProvider.detect(baseURLString: baseURLString)
        let approval = OpenAICompatibleOriginApproval.approved(origin: origin.serialized, provider: resolvedProvider)
        try rememberLegacyAPIKeyOwner()
        try endpointCredentialStore.saveApprovedOriginRecord(approval.record)
        // Another server or provider means another key goes out with the next request.
        let changesCredential = openAICompatibleOriginApproval != approval || openAICompatibleProvider != resolvedProvider
        openAICompatibleOriginApproval = approval
        // Saved even when unchanged: the current value may only have been derived from the old address,
        // and a different derivation at the next launch would no longer match the approval.
        store.saveOpenAICompatibleProvider(resolvedProvider)
        if openAICompatibleProvider != resolvedProvider {
            openAICompatibleProvider = resolvedProvider
        }
        if changesCredential { endpointCredentialRevision &+= 1 }
        setOpenAICompatibleBaseURL(baseURLString)
        return configuration
    }

    private func endpointConfiguration(baseURLString: String) throws -> OpenAICompatibleEndpointConfiguration {
        try OpenAICompatibleEndpointConfiguration(
            baseURLString: baseURLString,
            modelName: openAICompatibleModelName,
            apiMode: openAICompatibleAPIMode
        )
    }

    /// Connect with the key field's content. `typedAPIKey` is nil when the user typed nothing, and the
    /// key saved for this very server is used; "" removes it. Returns the configuration and the key to
    /// connect with, so the caller never handles a key that belongs to another server.
    ///
    /// Everything about the key happens before the switch, so a Keychain that fails leaves the
    /// previous endpoint in use. If the switch itself then fails, the key it replaced is put back: the
    /// provider has one key, and it may be the one the previous endpoint is using.
    func connectOpenAICompatibleEndpoint(
        baseURLString: String,
        provider: OpenAICompatibleProvider,
        typedAPIKey: String?
    ) throws -> (configuration: OpenAICompatibleEndpointConfiguration, apiKey: String?) {
        _ = try endpointConfiguration(baseURLString: baseURLString)
        let owner = Self.apiKeyOwner(provider: provider, baseURLString: baseURLString)
        let previousKey = try endpointCredentialStore.readAPIKey(for: provider)
        var apiKey = previousKey?.key(for: owner.origin)
        // Signalled only once the outcome is known: a switch that fails and puts the key back has
        // changed nothing, and must not lift the previous endpoint's refusal pause.
        var changesKeyInUse = false
        if let typedAPIKey {
            (apiKey, changesKeyInUse) = try writeAPIKey(typedAPIKey, for: owner)
        }
        do {
            let revision = endpointCredentialRevision
            let configuration = try approveOpenAICompatibleEndpoint(baseURLString: baseURLString, provider: provider)
            if changesKeyInUse, endpointCredentialRevision == revision { endpointCredentialRevision &+= 1 }
            return (configuration, apiKey)
        } catch {
            if typedAPIKey != nil {
                do {
                    _ = try replaceAPIKey(with: previousKey, for: provider)
                } catch {
                    if changesKeyInUse { endpointCredentialRevision &+= 1 }
                    CotabbyLogger.app.error("Failed to restore the endpoint API key: \(error.localizedDescription)")
                }
            }
            throw error
        }
    }

    /// Loads the approval record once at launch. The first launch of a build that knows about
    /// approvals finds no record: an existing endpoint user then adopts the server already
    /// configured (see `OpenAICompatibleOriginApprovalPolicy.restore`). Then moves a key saved before
    /// keys were per provider, which needs the approval to know its owner. Any Keychain failure leaves
    /// nothing approved and writes nothing, so an unreadable record is never replaced by a guess.
    func restoreOpenAICompatibleOriginApproval() {
        do {
            let storedRecord = try endpointCredentialStore.readApprovedOriginRecord()
            let restoration = OpenAICompatibleOriginApprovalPolicy.restore(
                storedRecord: storedRecord,
                configuredBaseURL: openAICompatibleBaseURL,
                endpointInUse: OpenAICompatibleOriginApprovalPolicy.endpointInUse(
                    selectedEngine: selectedEngine,
                    isPowerBasedModelSwitchingEnabled: isPowerBasedModelSwitchingEnabled,
                    batteryEngine: batteryEngine,
                    pluggedInEngine: pluggedInEngine
                )
            )
            if let record = restoration.recordToPersist {
                do {
                    // While there is no record, the configured address is still what the old key was
                    // saved for. Once a record exists that can no longer be told, so this goes first.
                    if storedRecord == nil { try rememberLegacyAPIKeyOwner() }
                    try endpointCredentialStore.saveApprovedOriginRecord(record)
                    CotabbyLogger.app.info(
                        "Recorded the endpoint server approval",
                        metadata: ["adopted_configured_server": .stringConvertible(restoration.approval != .nothingApproved)]
                    )
                } catch where storedRecord != nil {
                    // The record that was read already proves the approval; only its format is old, and
                    // the next launch rewrites it. An adoption has no such proof, so it fails closed.
                    CotabbyLogger.app.error("Failed to update the endpoint approval record: \(error.localizedDescription)")
                }
            }
            openAICompatibleOriginApproval = restoration.approval
            migrateLegacyEndpointAPIKey()
        } catch {
            openAICompatibleOriginApproval = .nothingApproved
            CotabbyLogger.app.error("Failed to restore the endpoint server approval: \(error.localizedDescription)")
        }
    }

    /// The configured provider's API key: the one sent with every endpoint request. Throws
    /// `unapprovedServer` unless the server and provider are the approved pair, so no caller can read
    /// a key for a provider that was only named in the defaults.
    func openAICompatibleAPIKey() throws -> String? {
        _ = try openAICompatibleApprovedConfiguration
        let origin = OpenAICompatibleOriginApprovalPolicy.origin(forBaseURL: openAICompatibleBaseURL)
        return try endpointCredentialStore.readAPIKey(for: openAICompatibleProvider)?.key(for: origin)
    }

    /// A provider's saved key with the server it belongs to, for the key field of an address the user
    /// is looking at but has not connected to yet.
    func savedOpenAICompatibleAPIKey(for provider: OpenAICompatibleProvider) throws -> OpenAICompatibleSavedAPIKey? {
        try endpointCredentialStore.readAPIKey(for: provider)
    }

    /// The server a key for this address belongs to.
    static func apiKeyOwner(provider: OpenAICompatibleProvider, baseURLString: String) -> OpenAICompatibleAPIKeyOwner {
        OpenAICompatibleAPIKeyOwner(
            provider: provider,
            origin: OpenAICompatibleOriginApprovalPolicy.origin(forBaseURL: baseURLString)
        )
    }

    /// The saved server, for telling whether an address on screen is another one.
    var openAICompatibleServerOwner: OpenAICompatibleAPIKeyOwner {
        Self.apiKeyOwner(provider: openAICompatibleProvider, baseURLString: openAICompatibleBaseURL)
    }

    /// Connect switched to another server: a model name saved for the previous one means nothing there.
    /// Clearing it at the switch is what lets everything else trust a saved name as the user's for the
    /// connected server: never replace it, and fill in an empty one. The power profiles hold names for
    /// the endpoint too, and would bring the old one back. They go first, because observers of a
    /// `@Published` value run before it changes and may still write a profile's old name.
    func forgetOpenAICompatibleModelNames() {
        for source in PowerSource.allCases {
            setPowerProfileEndpointModelName("", for: source)
        }
        setOpenAICompatibleModelName("")
    }

    /// Saves a key for exactly the server in `owner`; nil or blank clears that server's key and leaves
    /// a key saved for another one alone. Returns the key as saved.
    @discardableResult
    func saveOpenAICompatibleAPIKey(_ apiKey: String?, for owner: OpenAICompatibleAPIKeyOwner) throws -> String? {
        let (key, changesKeyInUse) = try writeAPIKey(apiKey, for: owner)
        if changesKeyInUse { endpointCredentialRevision &+= 1 }
        return key
    }

    /// `saveOpenAICompatibleAPIKey` without the signal: also returns whether the approved endpoint's
    /// own key changed, for the caller to signal.
    private func writeAPIKey(
        _ apiKey: String?,
        for owner: OpenAICompatibleAPIKeyOwner
    ) throws -> (key: String?, changesKeyInUse: Bool) {
        let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !key.isEmpty else {
            // The old key goes first: if either step fails the error is accurate, because the saved key
            // is still there, and a success means nothing is left to bring it back at the next launch.
            try retireLegacyAPIKey(ownedBy: owner)
            if let origin = owner.origin, try endpointCredentialStore.readAPIKey(for: owner.provider)?.origin == origin {
                return (nil, try replaceAPIKey(with: nil, for: owner.provider))
            }
            return (nil, false)
        }
        guard let origin = owner.origin else { throw OpenAICompatibleEndpointError.invalidBaseURL }
        let savedKey = OpenAICompatibleSavedAPIKey(origin: origin, key: key)
        return (key, try replaceAPIKey(with: savedKey, for: owner.provider))
    }

    /// The only place that writes a provider's key. Returns whether the approved endpoint's own key
    /// changed, in which case the caller bumps `endpointCredentialRevision`: that drops the connection's
    /// model list, health and refusal pause, which another server's key has no bearing on.
    private func replaceAPIKey(
        with newKey: OpenAICompatibleSavedAPIKey?,
        for provider: OpenAICompatibleProvider
    ) throws -> Bool {
        let oldKey = try endpointCredentialStore.readAPIKey(for: provider)
        guard oldKey != newKey else { return false }
        if let newKey {
            try endpointCredentialStore.saveAPIKey(newKey, for: provider)
        } else {
            try endpointCredentialStore.deleteAPIKey(for: provider)
        }
        guard case .approved(let origin, provider) = openAICompatibleOriginApproval else { return false }
        return oldKey?.key(for: origin) != newKey?.key(for: origin)
    }

    /// Reset: one key that cannot be deleted must not keep the others.
    private func deleteEveryEndpointAPIKey() {
        for provider in OpenAICompatibleProvider.allCases {
            do {
                try endpointCredentialStore.deleteAPIKey(for: provider)
            } catch {
                CotabbyLogger.app.error(
                    "Failed to delete an endpoint API key during settings reset: \(error.localizedDescription)",
                    metadata: ["provider": .string(provider.rawValue)]
                )
            }
        }
        do {
            try endpointCredentialStore.deleteLegacyAPIKey()
        } catch {
            CotabbyLogger.app.error("Failed to delete the old endpoint API key during settings reset: \(error.localizedDescription)")
            do {
                // The user asked for it to be gone, so if it cannot be deleted, give it no owner: no
                // later launch may bring it back.
                try endpointCredentialStore.saveLegacyAPIKeyOwnerRecord(OpenAICompatibleOriginApproval.nothingApproved.record)
            } catch {
                CotabbyLogger.app.error("Failed to disown the old endpoint API key: \(error.localizedDescription)")
            }
        }
        endpointCredentialRevision &+= 1
    }

    /// Moves the single key saved before keys were per provider to the server it was saved for, at
    /// launch. A key already saved for that server wins. Any Keychain failure leaves the legacy key in
    /// place to retry next launch, still bound to its recorded owner.
    func migrateLegacyEndpointAPIKey() {
        do {
            guard let legacyKey = try endpointCredentialStore.readLegacyAPIKey() else {
                try endpointCredentialStore.deleteLegacyAPIKey()
                return
            }
            guard case .approved(let origin, let provider) = try legacyAPIKeyOwner() else { return }
            if let savedKey = try endpointCredentialStore.readAPIKey(for: provider) {
                // Another Custom server's key holds the place; it must not be overwritten.
                guard savedKey.origin == origin else { return }
            } else {
                let savedKey = OpenAICompatibleSavedAPIKey(origin: origin, key: legacyKey)
                if try replaceAPIKey(with: savedKey, for: provider) { endpointCredentialRevision &+= 1 }
            }
            try endpointCredentialStore.deleteLegacyAPIKey()
            CotabbyLogger.app.info(
                "Moved the endpoint API key to its provider",
                metadata: ["provider": .string(provider.rawValue)]
            )
        } catch {
            CotabbyLogger.app.error("Failed to migrate the endpoint API key: \(error.localizedDescription)")
        }
    }

    /// The server the legacy key was saved for, recorded in the Keychain the first time it is asked.
    /// That has to happen before anything changes the approval or the address, because afterwards
    /// nothing says where the key belonged.
    ///
    /// The approval record is read here rather than taken from memory, where "could not be read" looks
    /// like "nothing approved": a read that fails throws, and no guess is recorded. The approved server
    /// is the only one the key was sent to. With no record at all, this is the first launch that knows
    /// about approvals, and the configured address is what the key was saved with. With a record that
    /// approves nothing, the owner cannot be told, so the key is given none and is never used.
    private func legacyAPIKeyOwner() throws -> OpenAICompatibleOriginApproval {
        if let record = try endpointCredentialStore.readLegacyAPIKeyOwnerRecord() {
            return OpenAICompatibleOriginApproval(record: record)
        }
        let owner: OpenAICompatibleOriginApproval
        if let record = try endpointCredentialStore.readApprovedOriginRecord() {
            owner = OpenAICompatibleOriginApproval(record: record)
        } else if let origin = OpenAICompatibleOriginApprovalPolicy.origin(forBaseURL: openAICompatibleBaseURL) {
            owner = .approved(origin: origin, provider: .detect(baseURLString: openAICompatibleBaseURL))
        } else {
            owner = .nothingApproved
        }
        try endpointCredentialStore.saveLegacyAPIKeyOwnerRecord(owner.record)
        return owner
    }

    /// Records the legacy key's owner if a legacy key may still exist. A read that fails counts as
    /// "may exist".
    private func rememberLegacyAPIKeyOwner() throws {
        var mayExist = true
        do {
            mayExist = try endpointCredentialStore.readLegacyAPIKey() != nil
        } catch {
            CotabbyLogger.app.error("Could not read the old endpoint API key: \(error.localizedDescription)")
        }
        if mayExist { _ = try legacyAPIKeyOwner() }
    }

    /// Deletes a not yet migrated legacy key if it belongs to `owner`; one owned by another server stays.
    /// The recorded owner decides, without reading the key itself: another server's key that cannot be
    /// read must not keep this one from being cleared.
    private func retireLegacyAPIKey(ownedBy owner: OpenAICompatibleAPIKeyOwner) throws {
        guard let origin = owner.origin else { return }
        if try endpointCredentialStore.readLegacyAPIKeyOwnerRecord() == nil { try rememberLegacyAPIKeyOwner() }
        guard let record = try endpointCredentialStore.readLegacyAPIKeyOwnerRecord(),
              OpenAICompatibleOriginApproval(record: record) == .approved(origin: origin, provider: owner.provider)
        else { return }
        try endpointCredentialStore.deleteLegacyAPIKey()
    }

    func setAppleLanguageFallbackEnabled(_ enabled: Bool) {
        guard isAppleLanguageFallbackEnabled != enabled else { return }
        isAppleLanguageFallbackEnabled = enabled
        store.saveAppleLanguageFallbackEnabled(enabled)
    }

    func setKeepsFallbackModelLoaded(_ enabled: Bool) {
        guard keepsFallbackModelLoaded != enabled else { return }
        keepsFallbackModelLoaded = enabled
        store.saveKeepsFallbackModelLoaded(enabled)
    }

    /// Whether the local runtime should keep its model loaded under the current settings. Read
    /// this outside a `@Published` sink; inside one, use `localRuntimeResidencyPublisher`.
    var keepsLocalRuntimeLoaded: Bool {
        LocalRuntimeResidencyPolicy.keepsModelLoaded(
            engine: selectedEngine,
            isAppleLanguageFallbackEnabled: isAppleLanguageFallbackEnabled,
            keepsFallbackModelLoaded: keepsFallbackModelLoaded
        )
    }

    /// Emits the residency decision whenever the engine or either fallback switch changes, starting
    /// with the current value. The decision is computed from the *emitted* values on purpose:
    /// `@Published` publishes from the property's `willSet`, so a subscriber that read
    /// `selectedEngine` back would still see the previous engine and start or stop the wrong way.
    /// Equal decisions are not collapsed: switching from Apple Intelligence to the endpoint emits
    /// `false` again, and that repeat is what releases a model the fallback loaded on demand.
    var localRuntimeResidencyPublisher: AnyPublisher<Bool, Never> {
        Publishers.CombineLatest3(
            $selectedEngine.removeDuplicates(),
            $isAppleLanguageFallbackEnabled.removeDuplicates(),
            $keepsFallbackModelLoaded.removeDuplicates()
        )
        .map { engine, isFallbackEnabled, keepsFallbackLoaded in
            LocalRuntimeResidencyPolicy.keepsModelLoaded(
                engine: engine,
                isAppleLanguageFallbackEnabled: isFallbackEnabled,
                keepsFallbackModelLoaded: keepsFallbackLoaded
            )
        }
        .eraseToAnyPublisher()
    }

    func setPowerBasedModelSwitchingEnabled(_ enabled: Bool) {
        guard isPowerBasedModelSwitchingEnabled != enabled else {
            return
        }

        isPowerBasedModelSwitchingEnabled = enabled
        store.savePowerBasedModelSwitchingEnabled(enabled)
    }

    // MARK: - Power profiles

    /// The profile applied on one power source, assembled from its three stored fields.
    func powerProfile(for source: PowerSource) -> PowerProfile {
        switch source {
        case .battery:
            return PowerProfile(
                engine: batteryEngine,
                modelFilename: batteryModelFilename,
                endpointModelName: batteryEndpointModelName
            )
        case .pluggedIn:
            return PowerProfile(
                engine: pluggedInEngine,
                modelFilename: pluggedInModelFilename,
                endpointModelName: pluggedInEndpointModelName
            )
        }
    }

    /// Stores the engine first and then the model that engine uses. The other engine's model is
    /// left as it was, so it is still there if the source switches back.
    func setPowerProfile(_ profile: PowerProfile, for source: PowerSource) {
        setPowerProfileEngine(profile.engine, for: source)
        if case .llama(let filename) = profile {
            setPowerProfileModelFilename(filename, for: source)
        }
        if case .openAICompatible(let modelName) = profile {
            setPowerProfileEndpointModelName(modelName, for: source)
        }
    }

    func setPowerProfileEngine(_ engine: SuggestionEngineKind, for source: PowerSource) {
        switch source {
        case .battery:
            setPowerProfileField(\.batteryEngine, to: engine) { store.saveBatteryEngine($0) }
        case .pluggedIn:
            setPowerProfileField(\.pluggedInEngine, to: engine) { store.savePluggedInEngine($0) }
        }
    }

    func setPowerProfileModelFilename(_ filename: String, for source: PowerSource) {
        switch source {
        case .battery:
            setPowerProfileField(\.batteryModelFilename, to: filename) { store.saveBatteryModelFilename($0) }
        case .pluggedIn:
            setPowerProfileField(\.pluggedInModelFilename, to: filename) { store.savePluggedInModelFilename($0) }
        }
    }

    func setPowerProfileEndpointModelName(_ modelName: String, for source: PowerSource) {
        switch source {
        case .battery:
            setPowerProfileField(\.batteryEndpointModelName, to: modelName) { store.saveBatteryEndpointModelName($0) }
        case .pluggedIn:
            setPowerProfileField(\.pluggedInEndpointModelName, to: modelName) { store.savePluggedInEndpointModelName($0) }
        }
    }

    /// Publishes and persists one stored profile field, skipping a write that would not change it
    /// so observers of the per-source fields are not woken by a no-op.
    private func setPowerProfileField<Value: Equatable>(
        _ field: ReferenceWritableKeyPath<SuggestionSettingsModel, Value>,
        to value: Value,
        save: (Value) -> Void
    ) {
        guard self[keyPath: field] != value else {
            return
        }

        self[keyPath: field] = value
        save(value)
    }

    /// Seeds each per-power-source profile from the active engine + model the first time the feature
    /// is configured, so the pickers default to something valid instead of an empty selection. Only
    /// an unconfigured profile is seeded, so an explicit Apple Intelligence or model choice is never
    /// overwritten on a later appearance.
    func initializePowerProfiles(
        currentEngine: SuggestionEngineKind,
        currentModelFilename: String?,
        currentEndpointModelName: String? = nil
    ) {
        for source in PowerSource.allCases where powerProfile(for: source).isUnconfigured {
            setPowerProfileEngine(currentEngine, for: source)
            if currentEngine == .llamaOpenSource, let currentModelFilename {
                setPowerProfileModelFilename(currentModelFilename, for: source)
            } else if currentEngine == .openAICompatible, let currentEndpointModelName {
                setPowerProfileEndpointModelName(currentEndpointModelName, for: source)
            }
        }
    }

    func selectWordCountPreset(_ preset: SuggestionWordCountPreset) {
        guard selectedWordCountPreset != preset else {
            return
        }

        selectedWordCountPreset = preset
        store.saveSelectedWordCountPreset(preset)
    }

    /// Switches the active length budget between the curated preset and the user's custom range
    /// without overwriting either of the stored values, so flipping back and forth is idempotent.
    func setUsingCustomWordCountRange(_ enabled: Bool) {
        guard isUsingCustomWordCountRange != enabled else {
            return
        }
        isUsingCustomWordCountRange = enabled
        store.saveUsingCustomWordCountRange(enabled)
    }

    /// All custom-range mutations funnel through here so storage stays clamped to
    /// `[SuggestionWordRange.minimumWord, SuggestionWordRange.maximumWord]` with low <= high.
    func setCustomWordCountRange(low: Int, high: Int) {
        let normalized = SuggestionWordRange.clamped(low: low, high: high)
        guard customWordCountLowWords != normalized.lowWords
            || customWordCountHighWords != normalized.highWords
        else {
            return
        }
        customWordCountLowWords = normalized.lowWords
        customWordCountHighWords = normalized.highWords
        store.saveCustomWordCountRange(low: normalized.lowWords, high: normalized.highWords)
    }

    func setSurfaceContextEnabled(_ enabled: Bool) {
        guard isSurfaceContextEnabled != enabled else {
            return
        }

        isSurfaceContextEnabled = enabled
        store.saveSurfaceContextEnabled(enabled)
    }

    func setClipboardContextEnabled(_ enabled: Bool) {
        guard isClipboardContextEnabled != enabled else {
            return
        }

        isClipboardContextEnabled = enabled
        store.saveClipboardContextEnabled(enabled)
    }

    func setFastModeEnabled(_ enabled: Bool) {
        guard isFastModeEnabled != enabled else {
            return
        }

        isFastModeEnabled = enabled
        store.saveFastModeEnabled(enabled)
    }

    func setSuppressCompletionsOnTypo(_ enabled: Bool) {
        guard suppressCompletionsOnTypo != enabled else {
            return
        }

        suppressCompletionsOnTypo = enabled
        store.saveSuppressCompletionsOnTypo(enabled)
    }

    func setOfferTypoCorrections(_ enabled: Bool) {
        guard offerTypoCorrections != enabled else {
            return
        }

        offerTypoCorrections = enabled
        store.saveOfferTypoCorrections(enabled)
    }

    func setSpellingDictionary(_ language: SpellingDictionaryLanguage, enabled: Bool) {
        var selected = Set(enabledSpellingDictionaryCodes)
        if enabled {
            selected.insert(language.rawValue)
        } else {
            selected.remove(language.rawValue)
        }

        let normalized = SpellingDictionaryCatalog.normalize(Array(selected))
        guard enabledSpellingDictionaryCodes != normalized else {
            return
        }

        enabledSpellingDictionaryCodes = normalized
        store.saveEnabledSpellingDictionaryCodes(normalized)
    }

    func isSpellingDictionaryEnabled(_ language: SpellingDictionaryLanguage) -> Bool {
        enabledSpellingDictionaryCodes.contains(language.rawValue)
    }

    func setAutomaticallyFixTypos(_ enabled: Bool) {
        guard automaticallyFixTypos != enabled else {
            return
        }

        automaticallyFixTypos = enabled
        store.saveAutomaticallyFixTypos(enabled)
    }

    func keepSpelling(_ word: String) {
        updateKeptSpellings(KeptSpellings.adding(word, to: keptSpellings))
    }

    func removeKeptSpelling(_ word: String) {
        updateKeptSpellings(KeptSpellings.removing(word, from: keptSpellings))
    }

    private func updateKeptSpellings(_ words: [String]) {
        guard keptSpellings != words else {
            return
        }

        keptSpellings = words
        store.saveKeptSpellings(words)
    }

    func setPerformanceTrackingEnabled(_ enabled: Bool) {
        guard isPerformanceTrackingEnabled != enabled else {
            return
        }

        isPerformanceTrackingEnabled = enabled
        store.savePerformanceTrackingEnabled(enabled)
    }

    func setLowPowerModeAutoDisableEnabled(_ enabled: Bool) {
        guard isLowPowerModeAutoDisableEnabled != enabled else {
            return
        }

        isLowPowerModeAutoDisableEnabled = enabled
        store.saveLowPowerModeAutoDisableEnabled(enabled)
    }

    func setMenuBarIconVisible(_ visible: Bool) {
        guard isMenuBarIconVisible != visible else {
            return
        }

        isMenuBarIconVisible = visible
        store.saveMenuBarIconVisible(visible)
    }

    func setMenuBarWordCountVisible(_ visible: Bool) {
        guard isMenuBarWordCountVisible != visible else {
            return
        }

        isMenuBarWordCountVisible = visible
        store.saveMenuBarWordCountVisible(visible)
    }

    func setMirrorPreference(_ preference: MirrorPreference) {
        guard mirrorPreference != preference else {
            return
        }

        mirrorPreference = preference
        store.saveMirrorPreference(preference)
    }

    func setMultiLineEnabled(_ enabled: Bool) {
        guard isMultiLineEnabled != enabled else {
            return
        }
        isMultiLineEnabled = enabled
        store.saveMultiLineEnabled(enabled)
    }

    func setSuggestWithinWords(_ enabled: Bool) {
        guard suggestWithinWords != enabled else { return }
        suggestWithinWords = enabled
        store.saveSuggestWithinWords(enabled)
    }

    func setShowFollowingWords(_ enabled: Bool) {
        guard showFollowingWords != enabled else { return }
        showFollowingWords = enabled
        store.saveShowFollowingWords(enabled)
    }

    func setEmojiPickerEnabled(_ enabled: Bool) {
        guard isEmojiPickerEnabled != enabled else {
            return
        }
        isEmojiPickerEnabled = enabled
        store.saveEmojiPickerEnabled(enabled)
    }

    func setMacroExpansionEnabled(_ enabled: Bool) {
        guard isMacroExpansionEnabled != enabled else {
            return
        }
        isMacroExpansionEnabled = enabled
        store.saveMacroExpansionEnabled(enabled)
    }

    func setPreferredEmojiSkinTone(_ tone: EmojiSkinTone) {
        guard preferredEmojiSkinTone != tone else { return }
        preferredEmojiSkinTone = tone
        store.savePreferredEmojiSkinTone(tone)
    }

    func setPreferredEmojiGender(_ gender: EmojiGender) {
        guard preferredEmojiGender != gender else { return }
        preferredEmojiGender = gender
        store.savePreferredEmojiGender(gender)
    }

    /// Live snapshot the emoji picker's variant resolver reads at match time.
    var emojiVariantPreferences: EmojiVariantPreferences {
        EmojiVariantPreferences(
            skinTone: preferredEmojiSkinTone,
            gender: preferredEmojiGender
        )
    }

    func setTabLeavesSingleLineFields(_ enabled: Bool) {
        guard tabLeavesSingleLineFields != enabled else {
            return
        }
        tabLeavesSingleLineFields = enabled
        store.saveTabLeavesSingleLineFields(enabled)
    }

    // MARK: - Accept shortcuts

    var acceptanceKeyCode: CGKeyCode { acceptanceBinding.keyCode }
    var acceptanceKeyModifiers: ShortcutModifierMask { acceptanceBinding.modifiers }
    var acceptanceKeyLabel: String { acceptanceBinding.label }

    /// The one-press Accept Entire Suggestion key, unbound while the slot is empty or holds the
    /// double tap.
    var fullAcceptanceKeyCode: CGKeyCode { fullAcceptanceShortcut.keyBinding.keyCode }
    var fullAcceptanceKeyModifiers: ShortcutModifierMask { fullAcceptanceShortcut.keyBinding.modifiers }
    var fullAcceptanceKeyLabel: String { fullAcceptanceShortcut.keyBinding.label }

    /// Whether Accept Entire Suggestion is bound to a quick double press of the Accept Word key.
    var doubleTapAcceptsEntireSuggestion: Bool { fullAcceptanceShortcut.isDoubleTap }

    var globalToggleKeyCode: CGKeyCode { globalToggleBinding.keyCode }
    var globalToggleKeyModifiers: ShortcutModifierMask { globalToggleBinding.modifiers }
    var globalToggleKeyLabel: String { globalToggleBinding.label }

    private var acceptanceShortcuts: AcceptanceShortcuts {
        AcceptanceShortcuts(acceptWord: acceptanceBinding, acceptEntireSuggestion: fullAcceptanceShortcut)
    }

    /// Runs one transition over both accept shortcuts, then publishes and persists whichever side
    /// it changed. Routing every edit through here is what keeps the pair from being saved in a
    /// combination the transitions do not allow.
    private func updateAcceptanceShortcuts(_ transition: (inout AcceptanceShortcuts) -> Void) {
        var updated = acceptanceShortcuts
        transition(&updated)

        if fullAcceptanceShortcut != updated.acceptEntireSuggestion {
            fullAcceptanceShortcut = updated.acceptEntireSuggestion
            store.saveFullAcceptance(updated.acceptEntireSuggestion)
        }
        if acceptanceBinding != updated.acceptWord {
            acceptanceBinding = updated.acceptWord
            store.saveAcceptanceKey(updated.acceptWord)
        }
    }

    /// Binds Accept Entire Suggestion to a double press of the Accept Word key, replacing any
    /// one-press key in that slot. Ignored while Accept Word is unbound, since there is no key to
    /// press twice.
    func setDoubleTapFullAcceptance() {
        updateAcceptanceShortcuts { $0.recordDoubleTap() }
    }

    /// True when the double-tap binding can actually fire. It rides on the Accept Word key, so it
    /// is inert while that key is unbound.
    var isDoubleTapFullAcceptanceActive: Bool {
        acceptanceShortcuts.isDoubleTapActive
    }

    /// The Accept Entire Suggestion shortcut as users should read it: the one-press key, or the
    /// Accept Word key written twice ("Tab Tab").
    var fullAcceptanceDisplayLabel: String {
        acceptanceShortcuts.acceptEntireSuggestionDisplayLabel
    }

    /// What accepts the whole suggestion in one app when it inherits the global shortcut. The
    /// double tap is a double press of that app's own Accept Word key, so a per-app Accept Word
    /// override changes it too, and disabling Accept Word there leaves no double tap at all.
    func inheritedFullAcceptanceDisplayLabel(forBundleIdentifier bundleIdentifier: String?) -> String {
        let fullAccept = resolvedFullAcceptBinding(forBundleIdentifier: bundleIdentifier)
        guard fullAcceptanceShortcut.isDoubleTap, !fullAccept.isBound else {
            return fullAccept.label
        }
        let accept = resolvedAcceptBinding(forBundleIdentifier: bundleIdentifier)
        guard accept.isBound else { return fullAccept.label }
        return "\(accept.label) \(accept.label)"
    }

    /// Whether any shortcut accepts the whole suggestion, so views can offer Clear.
    var hasFullAcceptanceShortcut: Bool {
        acceptanceShortcuts.hasAcceptEntireSuggestionShortcut
    }

    /// Whether Accept Word still holds the factory key, so views can hide Reset.
    var isAcceptanceShortcutDefault: Bool {
        acceptanceShortcuts.isAcceptWordFactoryDefault
    }

    /// Whether the slot still holds the factory one-press key, so views can hide Reset.
    var isFullAcceptanceShortcutDefault: Bool {
        acceptanceShortcuts.isAcceptEntireSuggestionFactoryDefault
    }

    /// The Accept Word key offered to the Accept Entire Suggestion recorder as a double press, or
    /// `nil` while Accept Word is unbound.
    var doubleTapRecordingKey: SuggestionShortcutBindingSettings? {
        acceptanceShortcuts.doubleTapRecordingKey
    }

    func setAutoAcceptTrailingPunctuation(_ enabled: Bool) {
        guard autoAcceptTrailingPunctuation != enabled else {
            return
        }
        autoAcceptTrailingPunctuation = enabled
        store.saveAutoAcceptTrailingPunctuation(enabled)
    }

    func setAddSpaceAfterAccept(_ enabled: Bool) {
        guard addSpaceAfterAccept != enabled else {
            return
        }
        addSpaceAfterAccept = enabled
        store.saveAddSpaceAfterAccept(enabled)
    }

    func setPredictAheadWhileTyping(_ enabled: Bool) {
        guard predictAheadWhileTyping != enabled else { return }
        predictAheadWhileTyping = enabled
        store.savePredictAheadWhileTyping(enabled)
    }

    func setStreamSuggestionsWhileGenerating(_ enabled: Bool) {
        guard streamSuggestionsWhileGenerating != enabled else {
            return
        }
        streamSuggestionsWhileGenerating = enabled
        store.saveStreamSuggestionsWhileGenerating(enabled)
    }

    func setFadeInSuggestions(_ enabled: Bool) {
        guard fadeInSuggestions != enabled else {
            return
        }
        fadeInSuggestions = enabled
        store.saveFadeInSuggestions(enabled)
    }

    func setGhostTextBold(_ enabled: Bool) {
        guard isGhostTextBold != enabled else {
            return
        }
        isGhostTextBold = enabled
        store.saveGhostTextBold(enabled)
    }

    func setGhostTextItalic(_ enabled: Bool) {
        guard isGhostTextItalic != enabled else {
            return
        }
        isGhostTextItalic = enabled
        store.saveGhostTextItalic(enabled)
    }

    func setMatchesHostTextSize(_ enabled: Bool) {
        guard matchesHostTextSize != enabled else {
            return
        }
        matchesHostTextSize = enabled
        store.saveMatchesHostTextSize(enabled)
    }

    func setFadeInDurationSeconds(_ seconds: Double) {
        let clamped = SuggestionSettingsStore.clampedFadeInDuration(seconds)
        guard fadeInDurationSeconds != clamped else {
            return
        }
        fadeInDurationSeconds = clamped
        store.saveFadeInDurationSeconds(clamped)
    }

    func setAcceptanceGranularity(_ granularity: AcceptanceGranularity) {
        guard acceptanceGranularity != granularity else {
            return
        }
        acceptanceGranularity = granularity
        store.saveAcceptanceGranularity(granularity)
    }

    func setGloballyEnabled(_ enabled: Bool) {
        guard isGloballyEnabled != enabled else {
            return
        }

        isGloballyEnabled = enabled
        store.saveGloballyEnabled(enabled)
    }

    /// Whether autocomplete is currently paused. Expired state is rejected synchronously too, so
    /// callers stay correct if the system delayed the timer while the Mac was asleep.
    var isTemporarilyPaused: Bool {
        pauseState?.isActive() == true
    }

    func pauseSuggestions(for duration: SuggestionPauseDuration) {
        let newState = duration.pauseState()
        guard pauseState != newState else { return }

        pauseState = newState
        store.savePauseState(newState)
        schedulePauseExpirationIfNeeded()
    }

    /// Clears both ways Cotabby can be stopped, so the menu's "Resume" and "Turn On" always start it
    /// again, whether a pause, the global switch, or both stopped it.
    func enableCotabby() {
        clearPause()
        setGloballyEnabled(true)
    }

    func clearPause() {
        pauseExpirationTimer?.invalidate()
        pauseExpirationTimer = nil
        guard pauseState != nil else { return }

        pauseState = nil
        store.savePauseState(nil)
    }

    private func schedulePauseExpirationIfNeeded() {
        pauseExpirationTimer?.invalidate()
        pauseExpirationTimer = nil

        guard let expiration = pauseState?.expirationDate else { return }
        let interval = expiration.timeIntervalSinceNow
        guard interval > 0 else {
            clearPause()
            return
        }

        // The timer only publishes the state transition. The coordinator's existing settings-change
        // boundary owns cancellation while pausing and normal reconciliation when the pause ends.
        let timer = Timer(fire: expiration, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.clearPause()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pauseExpirationTimer = timer
    }

    func setSuggestInIntegratedTerminals(_ enabled: Bool) {
        guard suggestInIntegratedTerminals != enabled else {
            return
        }

        suggestInIntegratedTerminals = enabled
        store.saveSuggestInIntegratedTerminals(enabled)
    }

    func setSuggestInGhostty(_ enabled: Bool) {
        guard suggestInGhostty != enabled else {
            return
        }

        suggestInGhostty = enabled
        store.saveSuggestInGhostty(enabled)
    }

    func disableApplication(
        bundleIdentifier: String,
        displayName: String
    ) {
        guard let normalizedBundleIdentifier = SuggestionSettingsStore.normalizedBundleIdentifier(bundleIdentifier) else {
            return
        }

        let normalizedDisplayName = SuggestionSettingsStore.normalizedDisplayName(
            displayName,
            fallbackBundleIdentifier: normalizedBundleIdentifier
        )
        let rule = DisabledApplicationRule(
            bundleIdentifier: normalizedBundleIdentifier,
            displayName: normalizedDisplayName
        )
        let updatedRules = SuggestionSettingsStore.upserting(rule, into: disabledAppRules)

        guard disabledAppRules != updatedRules else {
            return
        }

        disabledAppRules = updatedRules
        store.saveDisabledAppRules(updatedRules)
    }

    func removeDisabledApplication(bundleIdentifier: String?) {
        guard let normalizedBundleIdentifier = SuggestionSettingsStore.normalizedBundleIdentifier(bundleIdentifier)
        else {
            return
        }

        let updatedRules = disabledAppRules.filter {
            $0.bundleIdentifier != normalizedBundleIdentifier
        }

        guard disabledAppRules != updatedRules else {
            return
        }

        disabledAppRules = updatedRules
        store.saveDisabledAppRules(updatedRules)
    }

    /// Whether the user has Cotabby off in this app: everywhere, for a while, or for the app alone.
    func isTurnedOff(forBundleIdentifier bundleIdentifier: String?) -> Bool {
        !isGloballyEnabled || isTemporarilyPaused || isApplicationDisabled(bundleIdentifier: bundleIdentifier)
    }

    /// Whether the user's settings let Cotabby suggest in this app. Ghostty also needs its own switch,
    /// which is off until the user turns it on; without it no suggestion can appear there.
    func suggests(inApplication bundleIdentifier: String) -> Bool {
        !isApplicationDisabled(bundleIdentifier: bundleIdentifier)
            && (suggestInGhostty || bundleIdentifier != TerminalAppDetector.ghosttyBundleIdentifier)
    }

    /// Whether Ghostty's cursor may be looked for right now (`TerminalCursorTracker`). That takes
    /// pictures of the terminal which serve only suggestions, so it stops with them.
    func looksForGhosttyCursor(isLowPowerModeEnabled: Bool) -> Bool {
        suggestInGhostty
            && !isTurnedOff(forBundleIdentifier: TerminalAppDetector.ghosttyBundleIdentifier)
            && !(isLowPowerModeAutoDisableEnabled && isLowPowerModeEnabled)
    }

    func isApplicationDisabled(bundleIdentifier: String?) -> Bool {
        guard let normalizedBundleIdentifier = SuggestionSettingsStore.normalizedBundleIdentifier(bundleIdentifier)
        else {
            return false
        }

        return disabledAppRules.contains {
            $0.bundleIdentifier == normalizedBundleIdentifier
        }
    }

    func setShowIndicator(_ show: Bool) {
        guard showIndicator != show else {
            return
        }

        showIndicator = show
        store.saveShowIndicator(show)
    }

    func setShowDevelopmentDebugOverlays(_ show: Bool) {
        guard showDevelopmentDebugOverlays != show else { return }
        showDevelopmentDebugOverlays = show
        store.saveShowDevelopmentDebugOverlays(show)
    }

    func setShowAcceptanceHint(_ show: Bool) {
        guard showAcceptanceHint != show else {
            return
        }

        showAcceptanceHint = show
        store.saveShowAcceptanceHint(show)
    }

    /// Returns the focused app's effective word-accept label, falling back to full accept when needed.
    func acceptanceHintLabel(forBundleIdentifier bundleIdentifier: String?) -> String? {
        guard showAcceptanceHint else {
            return nil
        }

        let accept = resolvedAcceptBinding(forBundleIdentifier: bundleIdentifier)
        if accept.isBound {
            return accept.label
        }
        let fullAccept = resolvedFullAcceptBinding(forBundleIdentifier: bundleIdentifier)
        if fullAccept.isBound {
            return fullAccept.label
        }
        return nil
    }

    var acceptanceHintLabel: String? {
        acceptanceHintLabel(forBundleIdentifier: nil)
    }

    /// Inline commands require word accept, independent of the ghost-text hint preference.
    func emojiPickerAcceptKeyLabel(forBundleIdentifier bundleIdentifier: String?) -> String? {
        let accept = resolvedAcceptBinding(forBundleIdentifier: bundleIdentifier)
        return accept.isBound ? accept.label : nil
    }

    var emojiPickerAcceptKeyLabel: String? {
        emojiPickerAcceptKeyLabel(forBundleIdentifier: nil)
    }

    func setCustomSuggestionTextColorHex(_ hex: String?) {
        let normalizedHex = SuggestionSettingsStore.normalizedHexString(hex)
        guard customSuggestionTextColorHex != normalizedHex else {
            return
        }

        customSuggestionTextColorHex = normalizedHex
        store.saveCustomSuggestionTextColorHex(normalizedHex)
    }

    func setGhostTextOpacity(_ opacity: Double) {
        let clamped = SuggestionSettingsStore.clampedGhostTextOpacity(opacity)
        guard ghostTextOpacity != clamped else {
            return
        }

        ghostTextOpacity = clamped
        store.saveGhostTextOpacity(clamped)
    }

    func setGhostTextSizeMultiplier(_ multiplier: Double) {
        let clamped = SuggestionSettingsStore.clampedGhostTextSizeMultiplier(multiplier)
        guard ghostTextSizeMultiplier != clamped else {
            return
        }

        ghostTextSizeMultiplier = clamped
        store.saveGhostTextSizeMultiplier(clamped)
    }

    /// Raising the floor past the ceiling (or lowering the ceiling past the floor) would describe an
    /// empty range, which `GhostFontSizeLimits` would resolve by letting the ceiling win — silently
    /// ignoring the control the user just moved. Pushing the other value along keeps both controls
    /// honest and the range non-empty, and it matches how paired min/max controls behave elsewhere.
    func setGhostFontSizeFloor(_ points: Double) {
        let clamped = SuggestionSettingsStore.clampedGhostFontSizeFloor(points)
        guard ghostFontSizeFloor != clamped else {
            return
        }

        ghostFontSizeFloor = clamped
        store.saveGhostFontSizeFloor(clamped)

        if ghostFontSizeCeiling < clamped {
            setGhostFontSizeCeiling(clamped)
        }
    }

    func setGhostFontSizeCeiling(_ points: Double) {
        let clamped = SuggestionSettingsStore.clampedGhostFontSizeCeiling(points)
        guard ghostFontSizeCeiling != clamped else {
            return
        }

        ghostFontSizeCeiling = clamped
        store.saveGhostFontSizeCeiling(clamped)

        if ghostFontSizeFloor > clamped {
            setGhostFontSizeFloor(clamped)
        }
    }

    func setUserName(_ name: String) {
        guard userName != name else {
            return
        }

        userName = name
        store.saveUserName(name)
    }

    /// All rule mutations funnel through here so storage stays normalized (trimmed, deduped, capped).
    func setRules(_ rules: [String]) {
        let normalized = CustomRulesCatalog.normalize(rules)
        guard customRules != normalized else {
            return
        }

        customRules = normalized
        store.saveCustomRules(normalized)
    }

    func addRule(_ rule: String) {
        setRules(customRules + [rule])
    }

    func removeRule(_ rule: String) {
        setRules(customRules.filter { $0 != rule })
    }

    /// Restores `CustomRulesCatalog.defaultRules`, which is empty because rules are opt-in.
    func resetRules() {
        setRules(CustomRulesCatalog.defaultRules)
    }

    /// All extended-context mutations funnel through here so storage stays bounded: the body is
    /// hard-capped at `maximumExtendedContextCharacters` so a runaway paste cannot blow out the
    /// model's context window on every subsequent request. Whitespace is deliberately not trimmed,
    /// because the editor writes back on every keystroke and a trim would eat a trailing space.
    func setExtendedContext(_ context: String) {
        let normalized = SuggestionSettingsStore.normalizedExtendedContext(context)
        guard extendedContext != normalized else {
            return
        }

        extendedContext = normalized
        store.saveExtendedContext(normalized)
    }

    /// All language mutations funnel through here so storage stays normalized (trimmed, deduped,
    /// capped), mirroring `setRules`.
    func setLanguages(_ languages: [String]) {
        let normalized = LanguageCatalog.normalize(languages)
        guard responseLanguages != normalized else {
            return
        }

        responseLanguages = normalized
        store.saveResponseLanguages(normalized)
    }

    func addLanguage(_ language: String) {
        setLanguages(responseLanguages + [language])
    }

    func removeLanguage(_ language: String) {
        setLanguages(responseLanguages.filter { $0 != language })
    }

    /// Restores `LanguageCatalog.defaultLanguages`, the set a fresh install starts with.
    func resetLanguages() {
        setLanguages(LanguageCatalog.defaultLanguages)
    }

    /// All trigger-prefix mutations funnel through here so stored prefixes stay trimmed,
    /// deduplicated, and bounded. An explicit empty list is allowed when a user wants suggestions
    /// everywhere, including after `@`.
    func setSuppressedTriggerPrefixes(_ prefixes: [String]) {
        let normalized = TriggerPrefixSuppressionPolicy.normalize(prefixes)
        guard suppressedTriggerPrefixes != normalized else {
            return
        }

        suppressedTriggerPrefixes = normalized
        store.saveSuppressedTriggerPrefixes(normalized)
    }

    func addSuppressedTriggerPrefix(_ prefix: String) {
        setSuppressedTriggerPrefixes(suppressedTriggerPrefixes + [prefix])
    }

    func removeSuppressedTriggerPrefix(_ prefix: String) {
        setSuppressedTriggerPrefixes(suppressedTriggerPrefixes.filter { $0 != prefix })
    }

    /// Restores `TriggerPrefixSuppressionPolicy.defaultPrefixes` (`["@"]`).
    func resetSuppressedTriggerPrefixes() {
        setSuppressedTriggerPrefixes(TriggerPrefixSuppressionPolicy.defaultPrefixes)
    }

    func setAcceptanceKey(keyCode: CGKeyCode, modifiers: ShortcutModifierMask, label: String) {
        let binding = SuggestionShortcutBindingSettings(recordedKeyCode: keyCode, modifiers: modifiers, label: label)
        updateAcceptanceShortcuts { $0.recordAcceptWord(binding) }
    }

    func resetAcceptanceKey() {
        updateAcceptanceShortcuts { $0.resetAcceptWord() }
    }

    func clearAcceptanceKey() {
        updateAcceptanceShortcuts { $0.clearAcceptWord() }
    }

    func setFullAcceptanceKey(keyCode: CGKeyCode, modifiers: ShortcutModifierMask, label: String) {
        let binding = SuggestionShortcutBindingSettings(recordedKeyCode: keyCode, modifiers: modifiers, label: label)
        updateAcceptanceShortcuts { $0.recordAcceptEntireSuggestion(binding) }
    }

    func resetFullAcceptanceKey() {
        updateAcceptanceShortcuts { $0.resetAcceptEntireSuggestion() }
    }

    func clearFullAcceptanceKey() {
        updateAcceptanceShortcuts { $0.clearAcceptEntireSuggestion() }
    }

    func setGlobalToggleKey(keyCode: CGKeyCode, modifiers: ShortcutModifierMask, label: String) {
        updateGlobalToggleBinding(
            SuggestionShortcutBindingSettings(recordedKeyCode: keyCode, modifiers: modifiers, label: label)
        )
    }

    func clearGlobalToggleKey() {
        updateGlobalToggleBinding(.unbound)
    }

    private func updateGlobalToggleBinding(_ binding: SuggestionShortcutBindingSettings) {
        guard globalToggleBinding != binding else {
            return
        }

        globalToggleBinding = binding
        store.saveGlobalToggleKey(binding)
    }

    // MARK: - Per-app shortcut overrides

    /// Adds a tracked app without pinning either action away from future global changes.
    func addPerAppShortcutApp(bundleIdentifier: String, displayName: String) {
        guard let override = perAppOverrideForMutation(
            bundleIdentifier: bundleIdentifier,
            displayName: displayName
        ) else { return }
        upsertPerAppOverride(override)
    }

    func setPerAppAcceptKey(
        bundleIdentifier: String,
        displayName: String,
        keyCode: CGKeyCode,
        modifiers: ShortcutModifierMask,
        label: String
    ) {
        setPerAppBinding(
            \.acceptance,
            to: SuggestionShortcutBindingSettings(recordedKeyCode: keyCode, modifiers: modifiers, label: label),
            bundleIdentifier: bundleIdentifier,
            displayName: displayName
        )
    }

    func clearPerAppAcceptKey(bundleIdentifier: String) {
        clearPerAppBinding(\.acceptance, bundleIdentifier: bundleIdentifier)
    }

    func setPerAppFullAcceptKey(
        bundleIdentifier: String,
        displayName: String,
        keyCode: CGKeyCode,
        modifiers: ShortcutModifierMask,
        label: String
    ) {
        setPerAppBinding(
            \.fullAcceptance,
            to: SuggestionShortcutBindingSettings(recordedKeyCode: keyCode, modifiers: modifiers, label: label),
            bundleIdentifier: bundleIdentifier,
            displayName: displayName
        )
    }

    func clearPerAppFullAcceptKey(bundleIdentifier: String) {
        clearPerAppBinding(\.fullAcceptance, bundleIdentifier: bundleIdentifier)
    }

    private typealias PerAppBindingSlot = WritableKeyPath<PerAppShortcutOverride, SuggestionShortcutBindingSettings?>

    /// Pins one action for one app, tracking the app first if it is not tracked yet. An unbound
    /// binding is an explicit "no key here" and differs from clearing the slot, which inherits.
    private func setPerAppBinding(
        _ slot: PerAppBindingSlot,
        to binding: SuggestionShortcutBindingSettings,
        bundleIdentifier: String,
        displayName: String
    ) {
        guard var override = perAppOverrideForMutation(
            bundleIdentifier: bundleIdentifier,
            displayName: displayName
        ) else { return }
        override[keyPath: slot] = binding
        upsertPerAppOverride(override)
    }

    /// Returns one action to inheriting the global shortcut. Does nothing for an untracked app.
    private func clearPerAppBinding(_ slot: PerAppBindingSlot, bundleIdentifier: String) {
        guard let normalizedBundleIdentifier = SuggestionSettingsStore.normalizedBundleIdentifier(bundleIdentifier),
              var override = existingPerAppOverride(bundleIdentifier: normalizedBundleIdentifier) else {
            return
        }
        override[keyPath: slot] = nil
        upsertPerAppOverride(override)
    }

    func removePerAppOverride(bundleIdentifier: String) {
        guard let normalizedBundleIdentifier = SuggestionSettingsStore.normalizedBundleIdentifier(bundleIdentifier) else {
            return
        }
        let updated = perAppShortcutOverrides.filter { $0.bundleIdentifier != normalizedBundleIdentifier }
        guard perAppShortcutOverrides != updated else { return }
        perAppShortcutOverrides = updated
        store.savePerAppShortcutOverrides(updated)
    }

    private func existingPerAppOverride(bundleIdentifier: String) -> PerAppShortcutOverride? {
        perAppShortcutOverrides.first { $0.bundleIdentifier == bundleIdentifier }
    }

    private func perAppOverrideForMutation(
        bundleIdentifier: String,
        displayName: String
    ) -> PerAppShortcutOverride? {
        guard let normalizedBundleIdentifier = SuggestionSettingsStore.normalizedBundleIdentifier(bundleIdentifier) else {
            return nil
        }
        let normalizedDisplayName = SuggestionSettingsStore.normalizedDisplayName(
            displayName,
            fallbackBundleIdentifier: normalizedBundleIdentifier
        )
        var override = existingPerAppOverride(bundleIdentifier: normalizedBundleIdentifier)
            ?? PerAppShortcutOverride(bundleIdentifier: normalizedBundleIdentifier, displayName: normalizedDisplayName)
        override.displayName = normalizedDisplayName
        return override
    }

    /// Inherited-only rows remain until the user removes the tracked app explicitly.
    private func upsertPerAppOverride(_ override: PerAppShortcutOverride) {
        let updated = SuggestionSettingsStore.upserting(override, into: perAppShortcutOverrides)
        guard perAppShortcutOverrides != updated else { return }
        perAppShortcutOverrides = updated
        store.savePerAppShortcutOverrides(updated)
    }

    func resolvedAcceptBinding(forBundleIdentifier bundleIdentifier: String?) -> ShortcutResolver.ResolvedBinding {
        ShortcutResolver.acceptBinding(
            frontmostBundleIdentifier: bundleIdentifier,
            overrides: perAppShortcutOverrides,
            globalKeyCode: acceptanceKeyCode,
            globalModifiers: acceptanceKeyModifiers,
            globalLabel: acceptanceKeyLabel
        )
    }

    func resolvedFullAcceptBinding(
        forBundleIdentifier bundleIdentifier: String?
    ) -> ShortcutResolver.ResolvedBinding {
        ShortcutResolver.fullAcceptBinding(
            frontmostBundleIdentifier: bundleIdentifier,
            overrides: perAppShortcutOverrides,
            globalKeyCode: fullAcceptanceKeyCode,
            globalModifiers: fullAcceptanceKeyModifiers,
            globalLabel: fullAcceptanceKeyLabel
        )
    }

    // All stored state is thread-safe to release (Combine subjects, the value-typed store). The
    // nonisolated deinit prevents Swift from scheduling the teardown through the
    // back-deployment main-actor executor shim, which has a StopLookupScope bug on macOS 26.
    nonisolated deinit {}

    /// Convenience used by the hotkey callback. Wrapping the flip here keeps the InputMonitor
    /// closure trivial and gives the menu bar / tests a single entry point.
    func toggleGloballyEnabled() {
        if isTemporarilyPaused || !isGloballyEnabled {
            enableCotabby()
        } else {
            setGloballyEnabled(false)
        }
    }

    /// Returns the user-facing name of the shortcut action already bound to `(keyCode, modifiers)`,
    /// excluding `action` itself, or `nil` when the combo is free.
    ///
    /// This is the single source of truth the recorder consults before committing a new binding.
    /// Without it the global-toggle hotkey can silently collide with an accept key: the toggle tap
    /// is head-inserted but the accept tap (installed later while a suggestion is visible) sits ahead
    /// of it and consumes the shared key first, so the toggle never fires. Blocking the duplicate up
    /// front keeps every binding unambiguous. The disabled sentinel never conflicts — several actions
    /// may be left unbound at once.
    func conflictingShortcutName(
        keyCode: CGKeyCode,
        modifiers: ShortcutModifierMask,
        excluding action: ShortcutAction
    ) -> String? {
        guard keyCode != SuggestionSettingsStore.disabledKeyCode else { return nil }

        for other in ShortcutAction.allCases where other != action {
            if shortcutBinding(for: other).matches(keyCode: keyCode, modifiers: modifiers) {
                return other.displayName
            }
        }
        return nil
    }

    /// Checks the same app's effective accept bindings plus the app-spanning global toggle.
    func conflictingPerAppShortcutName(
        forBundleIdentifier bundleIdentifier: String,
        keyCode: CGKeyCode,
        modifiers: ShortcutModifierMask,
        excluding action: ShortcutAction
    ) -> String? {
        guard keyCode != SuggestionSettingsStore.disabledKeyCode else { return nil }

        // Resolve inherited bindings too; an override can collide with the other action's global key.
        if action != .acceptWord {
            let accept = resolvedAcceptBinding(forBundleIdentifier: bundleIdentifier)
            if accept.keyCode == keyCode, accept.modifiers == modifiers {
                return ShortcutAction.acceptWord.displayName
            }
        }
        if action != .acceptEntireSuggestion {
            let fullAccept = resolvedFullAcceptBinding(forBundleIdentifier: bundleIdentifier)
            if fullAccept.keyCode == keyCode, fullAccept.modifiers == modifiers {
                return ShortcutAction.acceptEntireSuggestion.displayName
            }
        }

        // The global toggle tap would consume a matching per-app accept key first.
        if globalToggleBinding.matches(keyCode: keyCode, modifiers: modifiers) {
            return ShortcutAction.toggleTabby.displayName
        }
        return nil
    }

    private func shortcutBinding(for action: ShortcutAction) -> SuggestionShortcutBindingSettings {
        switch action {
        case .acceptWord:
            return acceptanceBinding
        case .acceptEntireSuggestion:
            return fullAcceptanceShortcut.keyBinding
        case .toggleTabby:
            return globalToggleBinding
        }
    }
}

extension SuggestionSettingsModel: SuggestionSettingsProviding {
    var snapshotPublisher: AnyPublisher<SuggestionSettingsSnapshot, Never> {
        // Combine caps each operator at four upstreams, so related settings are grouped into
        // nested combiners. Every value is read from the emitted tuple rather than from `self`:
        // `@Published` publishes from `willSet`, so the model still holds the previous value while
        // a subscriber runs.
        let primary = Publishers.CombineLatest4(
            Publishers.CombineLatest4(
                Publishers.CombineLatest($isGloballyEnabled, $pauseState),
                $disabledAppRules,
                $selectedEngine,
                $selectedWordCountPreset
            ),
            // The three typo settings share one inner publisher so this slot stays within
            // Combine's four-upstream cap while carrying the full correction policy.
            Publishers.CombineLatest4(
                $isClipboardContextEnabled,
                $isFastModeEnabled,
                $mirrorPreference,
                Publishers.CombineLatest3(
                    $suppressCompletionsOnTypo,
                    $offerTypoCorrections,
                    $automaticallyFixTypos
                )
            ),
            // Profile and language policy travel together because both affect a request/correction
            // without changing presentation or timing.
            Publishers.CombineLatest4(
                $userName,
                $customRules,
                $responseLanguages,
                $enabledSpellingDictionaryCodes
            ),
            // Acceptance and prediction toggles share one slot within Combine's four-input cap.
            Publishers.CombineLatest4(
                $debounceMilliseconds,
                $focusPollIntervalMilliseconds,
                // Typing choices travel together so the subscriber receives the incoming
                // @Published value, rather than re-reading the model before its setter completes.
                Publishers.CombineLatest4(
                    $isMultiLineEnabled,
                    $suggestWithinWords,
                    $showFollowingWords,
                    $suppressedTriggerPrefixes
                ),
                Publishers.CombineLatest4(
                    $autoAcceptTrailingPunctuation,
                    $addSpaceAfterAccept,
                    $streamSuggestionsWhileGenerating,
                    $predictAheadWhileTyping
                )
            )
        )
        // The three custom-range fields travel together so they cost one slot in the outer layer.
        let customRange = Publishers.CombineLatest3(
            $isUsingCustomWordCountRange,
            $customWordCountLowWords,
            $customWordCountHighWords
        )
        // What a press of an accept key does: how much one press takes, whether a double tap takes
        // the rest, and which apps keep their own Accept Entire Suggestion binding instead.
        let acceptance = Publishers.CombineLatest4(
            $acceptanceGranularity,
            $fullAcceptanceShortcut.map { $0.isDoubleTap },
            $perAppShortcutOverrides,
            $tabLeavesSingleLineFields
        )
        // The outer `CombineLatest4` is full, so these settings share its grouped publisher slot.
        return Publishers.CombineLatest4(
            primary,
            acceptance,
            Publishers.CombineLatest4(
                $extendedContext,
                Publishers.CombineLatest($suggestInIntegratedTerminals, $suggestInGhostty),
                $isSurfaceContextEnabled,
                $isLowPowerModeAutoDisableEnabled
            ),
            customRange
        )
            .map { primaryTuple, acceptanceTuple, extendedContextTuple, customRangeTuple in
                let (combinedSettings, contextToggles, profile, timing) = primaryTuple
                let (globalState, disabledAppRules, engine, wordCountPreset) = combinedSettings
                let (globallyEnabled, pauseState) = globalState
                let (clipboardContextEnabled, fastModeEnabled, mirrorPreference, typoToggles) = contextToggles
                let (suppressOnTypo, offerCorrections, automaticallyFixTypos) = typoToggles
                let (userName, customRules, responseLanguages, enabledSpellingDictionaryCodes) = profile
                let (debounce, focusPoll, generationToggles, acceptToggles) = timing
                let (multiLine, suggestWithinWords, showFollowingWords, suppressedTriggerPrefixes) = generationToggles
                let (autoAcceptPunctuation, addSpaceAfterAccept, streamWhileGenerating, predictAhead) = acceptToggles
                let (isCustomActive, customLow, customHigh) = customRangeTuple
                let (granularity, doubleTapAcceptsEntireSuggestion, perAppOverrides, tabLeavesSingleLineFields) =
                    acceptanceTuple
                let (extendedContext, terminals, surfaceContextEnabled, lowPowerModeAutoDisableEnabled) = extendedContextTuple
                let (suggestInIntegratedTerminals, suggestInGhostty) = terminals
                return SuggestionSettingsSnapshot(
                    isGloballyEnabled: globallyEnabled,
                    isTemporarilyPaused: pauseState?.isActive() == true,
                    disabledAppBundleIdentifiers: Set(disabledAppRules.map(\.bundleIdentifier)),
                    suggestInIntegratedTerminals: suggestInIntegratedTerminals,
                    suggestInGhostty: suggestInGhostty,
                    isLowPowerModeAutoDisableEnabled: lowPowerModeAutoDisableEnabled,
                    selectedEngine: engine,
                    selectedWordCountPreset: wordCountPreset,
                    isUsingCustomWordCountRange: isCustomActive,
                    customWordCountRange: SuggestionWordRange.clamped(low: customLow, high: customHigh),
                    isClipboardContextEnabled: clipboardContextEnabled,
                    isSurfaceContextEnabled: surfaceContextEnabled,
                    userName: userName,
                    customRules: customRules,
                    extendedContext: extendedContext,
                    responseLanguages: responseLanguages,
                    debounceMilliseconds: debounce,
                    focusPollIntervalMilliseconds: focusPoll,
                    isMultiLineEnabled: multiLine,
                    suggestWithinWords: suggestWithinWords,
                    showFollowingWords: showFollowingWords,
                    suppressedTriggerPrefixes: suppressedTriggerPrefixes,
                    autoAcceptTrailingPunctuation: autoAcceptPunctuation,
                    addSpaceAfterAccept: addSpaceAfterAccept,
                    streamSuggestionsWhileGenerating: streamWhileGenerating,
                    predictAheadWhileTyping: predictAhead,
                    isFastModeEnabled: fastModeEnabled,
                    mirrorPreference: mirrorPreference,
                    acceptanceGranularity: granularity,
                    suppressCompletionsOnTypo: suppressOnTypo,
                    offerTypoCorrections: offerCorrections,
                    enabledSpellingDictionaryCodes: enabledSpellingDictionaryCodes,
                    automaticallyFixTypos: automaticallyFixTypos,
                    doubleTapAcceptsEntireSuggestion: doubleTapAcceptsEntireSuggestion,
                    tabLeavesSingleLineFields: tabLeavesSingleLineFields,
                    fullAcceptanceOverrideBundleIdentifiers:
                        PerAppShortcutOverride.bundleIdentifiersOverridingFullAcceptance(in: perAppOverrides)
                )
            }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }
}
