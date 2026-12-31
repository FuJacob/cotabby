import CoreGraphics
import Foundation

/// File overview:
/// Loads, migrates, and persists `SuggestionSettingsData` against `UserDefaults`. This is the only
/// type that knows the on-disk keys, the first-launch defaults, and the legacy-value migrations.
///
/// Pulling this out of the `@MainActor` `SuggestionSettingsModel` facade keeps the
/// correctness-sensitive migration logic (which protects an existing user's settings across an app
/// update) testable against an injected `UserDefaults` suite without SwiftUI observation. The facade
/// owns one of these, calls `load(configuration:)` once on launch, and routes each setter through the
/// matching `save…` method. The pure default constants, limits and value normalizers live here too,
/// so the facade, the store and the Settings UI all read one definition of each.
struct SuggestionSettingsStore {
    private let userDefaults: UserDefaults

    init(userDefaults: UserDefaults) {
        self.userDefaults = userDefaults
    }

    // MARK: - Public defaults and limits (also read by the Settings UI)

    static let defaultAcceptanceKeyCode: CGKeyCode = 48
    static let defaultAcceptanceKeyLabel = "Tab"
    /// A key code that will never match a real keyboard event, used to represent "no keybind".
    static let disabledKeyCode: CGKeyCode = CGKeyCode(UInt16.max)
    static let disabledKeyLabel = "None"
    /// `kVK_ANSI_Grave` — the `~`/`` ` `` key in the keyboard's top-left corner. Out-of-box default
    /// because Tab partial-acceptance is awkward when the user wants the whole continuation, and
    /// `` ` `` is rarely used in prose so the binding doesn't fight normal typing.
    static let defaultFullAcceptanceKeyCode: CGKeyCode = 50
    static let defaultFullAcceptanceKeyLabel = "`"

    /// Floor kept above zero so ghost text can be faded but never made fully invisible (which would
    /// look like the suggestion engine is broken). 100% is the out-of-box default.
    static let minimumGhostTextOpacity: Double = 0.3
    static let maximumGhostTextOpacity: Double = 1.0
    static let defaultGhostTextOpacity: Double = 1.0
    static let ghostTextOpacityStep: Double = 0.1

    /// Multiplier the overlay applies on top of the caret-approximated ghost-text size. 1.0 is the
    /// out-of-box default (the unchanged best-approximation). The band is symmetric around 1.0 with
    /// real shrink room because "suggestions look too big" is the common complaint, and is kept
    /// narrow on both ends so neither extreme renders ghost text illegibly small or comically large.
    static let minimumGhostTextSizeMultiplier: Double = 0.7
    static let maximumGhostTextSizeMultiplier: Double = 1.3
    static let defaultGhostTextSizeMultiplier: Double = 1.0
    static let ghostTextSizeMultiplierStep: Double = 0.1

    /// User-adjustable floor and ceiling for the caret-approximated ghost-text size, in points.
    ///
    /// These bound the size *after* `ghostTextSizeMultiplier` scales it, so they are absolute: no
    /// multiplier setting renders ghost text outside them. They exist as their own controls because
    /// the multiplier cannot express what they express: it rescales every host proportionally,
    /// whereas these clamp the outliers — a host whose caret geometry reads far smaller or larger
    /// than its real text.
    ///
    /// The defaults deliberately differ from the 14pt/24pt the overlay used when these were
    /// hard-coded. A 24pt ceiling is reachable by ordinary documents (20pt text at 120% zoom renders
    /// near 24pt, and Word at 200% draws 12pt text at 24pt), silently shrinking anything larger; a
    /// 14pt floor forced ghost text larger than the surrounding text in hosts that render at
    /// 11-13pt.
    ///
    /// The two controls have deliberately different ranges. A floor above ~24pt would force ghost
    /// text larger than ordinary body text in most hosts, and a ceiling below ~16pt would clamp
    /// ordinary body text back down, so neither control is allowed into the other's territory by
    /// range alone. `SuggestionSettingsModel` additionally keeps floor <= ceiling, which range
    /// clamping cannot do because each value is stored independently. The floor's minimum equals
    /// `GhostFontSizeLimits.absoluteMinimumPointSize`, the legibility backstop beneath it, so every
    /// value the slider offers actually takes effect.
    static let defaultGhostFontSizeFloor: Double = 11
    static let minimumGhostFontSizeFloor: Double = 9
    static let maximumGhostFontSizeFloor: Double = 24

    static let defaultGhostFontSizeCeiling: Double = 48
    static let minimumGhostFontSizeCeiling: Double = 16
    static let maximumGhostFontSizeCeiling: Double = 96

    /// Whole points: sub-point precision is invisible in rendered ghost text and only makes the
    /// slider fiddly.
    static let ghostFontSizeStep: Double = 1

    /// New installs start with fades enabled; the renderer still yields to macOS Reduce Motion, so
    /// this product default never overrides the user's accessibility preference.
    static let defaultFadeInSuggestions = true

    /// Duration in seconds of the suggestion fade-in ramp, surfaced as a Slow-to-Fast speed slider.
    /// The band is narrow on purpose: below the floor the ramp is imperceptible (reads as an instant
    /// snap), and above the ceiling the ghost text feels like it lags the caret rather than settling
    /// in at it. 0.10s maps to the second-fastest slider tick: quick enough to feel responsive while
    /// leaving one faster step for users who want a nearly instant appearance. Lower is a faster fade.
    static let minimumFadeInDuration: Double = 0.05
    static let maximumFadeInDuration: Double = 0.30
    static let defaultFadeInDuration: Double = 0.10
    static let fadeInDurationStep: Double = 0.05

    /// `v0.6.1-beta` shipped the speed control with 0.05s as its default. Keep that value explicit:
    /// the one-time migration below must distinguish the old default from a genuinely customized
    /// duration without conflating the new default with the slider's minimum.
    private static let previousDefaultFadeInDuration: Double = 0.05
    private static let currentFadeInDurationDefaultRevision = 1

    /// Hard upper bound on the persisted Extended Context blob, in characters. Sized to match what the
    /// engines actually consume rather than what they can store: the OSS base path renders this as a
    /// budgeted "notes" section (`BaseCompletionPromptRenderer`, `maxChars` 1300) inside a 2400-char
    /// prompt, so a larger cap would just be clipped on-device instead of used. ~1200 chars (~300
    /// tokens) is a meaningful glossary or style guide that still leaves room for the prefix and other
    /// context, and stays well inside Apple's 4096-token window on the Foundation Models path. Keep this
    /// at or below the notes section's `maxChars` minus its label so the full blob survives on the OSS
    /// path. Larger pastes are truncated at write time so the cost is bounded on every request.
    static let maximumExtendedContextCharacters: Int = 1_200

    // MARK: - UserDefaults keys

    private static let isGloballyEnabledDefaultsKey = "cotabbyGloballyEnabled"
    private static let pauseStateDefaultsKey = "cotabbySuggestionPauseState"
    private static let disabledAppRulesDefaultsKey = "cotabbyDisabledAppRules"
    private static let perAppShortcutOverridesDefaultsKey = "cotabbyPerAppShortcutOverrides"
    private static let doubleTapFullAcceptanceDefaultsKey = "cotabbyDoubleTapAcceptsEntireSuggestion"
    private static let tabLeavesSingleLineFieldsDefaultsKey = "cotabbyTabLeavesSingleLineFields"
    private static let suggestInIntegratedTerminalsDefaultsKey = "cotabbySuggestInIntegratedTerminals"
    private static let suggestInGhosttyDefaultsKey = "cotabbySuggestInGhostty"
    private static let showCaretIndicatorDefaultsKey = "cotabbyShowCaretIndicator"
    private static let selectedIndicatorModeDefaultsKey = "cotabbySelectedIndicatorMode"
    private static let showDevelopmentDebugOverlaysDefaultsKey = "cotabbyShowDevelopmentDebugOverlays"
    private static let showAcceptanceHintDefaultsKey = "cotabbyShowAcceptanceHint"
    private static let customSuggestionTextColorHexDefaultsKey = "cotabbyCustomSuggestionTextColorHex"
    private static let ghostTextOpacityDefaultsKey = "cotabbyGhostTextOpacity"
    private static let ghostTextSizeMultiplierDefaultsKey = "cotabbyGhostTextSizeMultiplier"
    private static let ghostFontSizeFloorDefaultsKey = "cotabbyGhostFontSizeFloor"
    private static let ghostFontSizeCeilingDefaultsKey = "cotabbyGhostFontSizeCeiling"
    private static let selectedEngineDefaultsKey = "cotabbySelectedEngine"
    private static let openAICompatibleProviderDefaultsKey = "cotabbyOpenAICompatibleProvider"
    private static let openAICompatibleBaseURLDefaultsKey = "cotabbyOpenAICompatibleBaseURL"
    private static let openAICompatibleModelNameDefaultsKey = "cotabbyOpenAICompatibleModelName"
    private static let openAICompatibleAPIModeDefaultsKey = "cotabbyOpenAICompatibleAPIMode"
    private static let endpointExtraParametersDefaultsKey = "cotabbyOpenAICompatibleExtraParameters"
    private static let selectedWordCountPresetDefaultsKey = "cotabbySelectedWordCountPreset"
    private static let usingCustomWordCountRangeDefaultsKey = "cotabbyUsingCustomWordCountRange"
    private static let customWordCountLowWordsDefaultsKey = "cotabbyCustomWordCountLowWords"
    private static let customWordCountHighWordsDefaultsKey = "cotabbyCustomWordCountHighWords"
    /// First-launch defaults for the custom-range fields when the user has never opened the editor.
    /// Sized around the everyday preset so flipping Custom on is immediately usable rather than
    /// landing on an arbitrary 1-1 range.
    static let defaultCustomWordCountLowWords: Int = 5
    static let defaultCustomWordCountHighWords: Int = 15
    /// Pre-#475 raw value for the shortest length tier. Kept here only so the read path can
    /// rewrite it to `.fourToSeven` on launch; never re-emitted to UserDefaults.
    private static let legacyShortPresetRawValue = "3-7"
    private static let clipboardContextEnabledDefaultsKey = "cotabbyClipboardContextEnabled"
    private static let surfaceContextEnabledDefaultsKey = "cotabbySurfaceContextEnabled"
    private static let fastModeEnabledDefaultsKey = "cotabbyFastModeEnabled"
    private static let suppressCompletionsOnTypoDefaultsKey = "cotabbySuppressCompletionsOnTypo"
    private static let offerTypoCorrectionsDefaultsKey = "cotabbyOfferTypoCorrections"
    private static let spellingDictionaryCodesDefaultsKey = "cotabbyEnabledSpellingDictionaryCodes"
    private static let automaticallyFixTyposDefaultsKey = "cotabbyAutomaticallyFixTypos"
    private static let keptSpellingsDefaultsKey = "cotabbyKeptSpellings"
    private static let performanceTrackingEnabledDefaultsKey = "cotabbyPerformanceTrackingEnabled"
    private static let lowPowerModeAutoDisableDefaultsKey = "cotabbyLowPowerModeAutoDisableEnabled"
    private static let menuBarIconVisibleDefaultsKey = "cotabbyMenuBarIconVisible"
    private static let menuBarWordCountVisibleDefaultsKey = "cotabbyMenuBarWordCountVisible"
    private static let mirrorPreferenceDefaultsKey = "cotabbyMirrorPreference"
    private static let userNameDefaultsKey = "cotabbyUserName"
    private static let customRulesDefaultsKey = "cotabbyCustomRules"
    private static let extendedContextDefaultsKey = "cotabbyExtendedContext"
    private static let responseLanguagesDefaultsKey = "cotabbyResponseLanguages"
    /// Legacy single-select key, read once to migrate the previous value into `responseLanguages`.
    private static let legacyResponseLanguageDefaultsKey = "cotabbyResponseLanguage"
    private static let debounceMillisecondsDefaultsKey = "cotabbyDebounceMilliseconds"
    private static let focusPollIntervalMillisecondsDefaultsKey = "cotabbyFocusPollIntervalMilliseconds"
    private static let multiLineEnabledDefaultsKey = "cotabbyMultiLineEnabled"
    private static let suggestWithinWordsDefaultsKey = "cotabbySuggestWithinWords"
    private static let showFollowingWordsDefaultsKey = "cotabbyShowFollowingWords"
    private static let suppressedTriggerPrefixesDefaultsKey = "cotabbySuppressedTriggerPrefixes"
    private static let emojiPickerEnabledDefaultsKey = "cotabbyEmojiPickerEnabled"
    private static let macroExpansionEnabledDefaultsKey = "cotabbyMacroExpansionEnabled"
    private static let preferredEmojiSkinToneDefaultsKey = "cotabbyPreferredEmojiSkinTone"
    private static let preferredEmojiGenderDefaultsKey = "cotabbyPreferredEmojiGender"
    private static let autoAcceptTrailingPunctuationDefaultsKey = "cotabbyAutoAcceptTrailingPunctuation"
    private static let addSpaceAfterAcceptDefaultsKey = "cotabbyAddSpaceAfterAccept"
    private static let predictAheadWhileTypingDefaultsKey = "cotabbyPredictAheadWhileTyping"
    private static let streamWhileGeneratingDefaultsKey = "cotabbyStreamSuggestionsWhileGenerating"
    private static let fadeInSuggestionsDefaultsKey = "cotabbyFadeInSuggestions"
    private static let ghostTextBoldDefaultsKey = "cotabbyGhostTextBold"
    private static let ghostTextItalicDefaultsKey = "cotabbyGhostTextItalic"
    private static let fadeInDurationSecondsDefaultsKey = "cotabbyFadeInDurationSeconds"
    private static let fadeInDurationDefaultRevisionDefaultsKey = "cotabbyFadeInDurationDefaultRevision"
    private static let matchesHostTextSizeDefaultsKey = "cotabbyMatchesHostTextSize"
    private static let acceptanceKeyCodeDefaultsKey = "cotabbyAcceptanceKeyCode"
    private static let acceptanceKeyModifiersDefaultsKey = "cotabbyAcceptanceKeyModifiers"
    private static let acceptanceKeyLabelDefaultsKey = "cotabbyAcceptanceKeyLabel"
    private static let fullAcceptanceKeyCodeDefaultsKey = "cotabbyFullAcceptanceKeyCode"
    private static let fullAcceptanceKeyModifiersDefaultsKey = "cotabbyFullAcceptanceKeyModifiers"
    private static let fullAcceptanceKeyLabelDefaultsKey = "cotabbyFullAcceptanceKeyLabel"
    private static let globalToggleKeyCodeDefaultsKey = "cotabbyGlobalToggleKeyCode"
    private static let globalToggleKeyModifiersDefaultsKey = "cotabbyGlobalToggleKeyModifiers"
    private static let globalToggleKeyLabelDefaultsKey = "cotabbyGlobalToggleKeyLabel"
    private static let acceptanceGranularityDefaultsKey = "cotabbyAcceptanceGranularity"

    private static let appleLanguageFallbackEnabledDefaultsKey = "cotabbyAppleLanguageFallbackEnabled"
    private static let keepFallbackModelLoadedDefaultsKey = "cotabbyKeepFallbackModelLoaded"
    private static let powerModelSwitchingEnabledDefaultsKey = "cotabbyPowerBasedModelSwitchingEnabled"
    private static let batteryEngineDefaultsKey = "cotabbyBatteryEngine"
    private static let batteryModelFilenameDefaultsKey = "cotabbyBatteryModelFilename"
    private static let batteryEndpointModelNameDefaultsKey = "cotabbyBatteryEndpointModelName"
    private static let pluggedInEngineDefaultsKey = "cotabbyPluggedInEngine"
    private static let pluggedInModelFilenameDefaultsKey = "cotabbyPluggedInModelFilename"
    private static let pluggedInEndpointModelNameDefaultsKey = "cotabbyPluggedInEndpointModelName"

    /// Every persisted-preference key this store owns, in one place so `resetToDefaults` clears the
    /// full set. App state that is deliberately *not* a preference lives under other keys and is
    /// intentionally excluded: onboarding progress, the one-time login-item default flag, the lifetime
    /// accepted-word count, emoji usage history, and the performance/quality metrics.
    /// `menuBarIconVisibleDefaultsKey` is also absent, so a reset leaves a hidden menu bar icon hidden.
    /// A new preference key must be added here and dirtied in
    /// `test_resetToDefaults_clearsAllKeysAndReloadsDefaults`, which only catches a missing key for
    /// the fields it writes. The legacy single-language key is included so a reset also scrubs a
    /// value a migration would otherwise resurrect.
    private static let allPreferenceDefaultsKeys: [String] = [
        isGloballyEnabledDefaultsKey,
        pauseStateDefaultsKey,
        disabledAppRulesDefaultsKey,
        perAppShortcutOverridesDefaultsKey,
        doubleTapFullAcceptanceDefaultsKey,
        tabLeavesSingleLineFieldsDefaultsKey,
        suggestInIntegratedTerminalsDefaultsKey,
        suggestInGhosttyDefaultsKey,
        showCaretIndicatorDefaultsKey,
        selectedIndicatorModeDefaultsKey,
        showAcceptanceHintDefaultsKey,
        showDevelopmentDebugOverlaysDefaultsKey,
        customSuggestionTextColorHexDefaultsKey,
        ghostTextOpacityDefaultsKey,
        ghostTextSizeMultiplierDefaultsKey,
        ghostFontSizeFloorDefaultsKey,
        ghostFontSizeCeilingDefaultsKey,
        selectedEngineDefaultsKey,
        openAICompatibleProviderDefaultsKey,
        openAICompatibleBaseURLDefaultsKey,
        openAICompatibleModelNameDefaultsKey,
        openAICompatibleAPIModeDefaultsKey,
        endpointExtraParametersDefaultsKey,
        selectedWordCountPresetDefaultsKey,
        usingCustomWordCountRangeDefaultsKey,
        customWordCountLowWordsDefaultsKey,
        customWordCountHighWordsDefaultsKey,
        clipboardContextEnabledDefaultsKey,
        surfaceContextEnabledDefaultsKey,
        fastModeEnabledDefaultsKey,
        suppressCompletionsOnTypoDefaultsKey,
        offerTypoCorrectionsDefaultsKey,
        spellingDictionaryCodesDefaultsKey,
        automaticallyFixTyposDefaultsKey,
        keptSpellingsDefaultsKey,
        performanceTrackingEnabledDefaultsKey,
        lowPowerModeAutoDisableDefaultsKey,
        menuBarWordCountVisibleDefaultsKey,
        mirrorPreferenceDefaultsKey,
        userNameDefaultsKey,
        customRulesDefaultsKey,
        extendedContextDefaultsKey,
        responseLanguagesDefaultsKey,
        legacyResponseLanguageDefaultsKey,
        debounceMillisecondsDefaultsKey,
        focusPollIntervalMillisecondsDefaultsKey,
        multiLineEnabledDefaultsKey,
        suggestWithinWordsDefaultsKey,
        showFollowingWordsDefaultsKey,
        suppressedTriggerPrefixesDefaultsKey,
        emojiPickerEnabledDefaultsKey,
        macroExpansionEnabledDefaultsKey,
        preferredEmojiSkinToneDefaultsKey,
        preferredEmojiGenderDefaultsKey,
        autoAcceptTrailingPunctuationDefaultsKey,
        addSpaceAfterAcceptDefaultsKey,
        streamWhileGeneratingDefaultsKey,
        predictAheadWhileTypingDefaultsKey,
        fadeInSuggestionsDefaultsKey,
        ghostTextBoldDefaultsKey,
        ghostTextItalicDefaultsKey,
        fadeInDurationSecondsDefaultsKey,
        fadeInDurationDefaultRevisionDefaultsKey,
        matchesHostTextSizeDefaultsKey,
        acceptanceKeyCodeDefaultsKey,
        acceptanceKeyModifiersDefaultsKey,
        acceptanceKeyLabelDefaultsKey,
        fullAcceptanceKeyCodeDefaultsKey,
        fullAcceptanceKeyModifiersDefaultsKey,
        fullAcceptanceKeyLabelDefaultsKey,
        globalToggleKeyCodeDefaultsKey,
        globalToggleKeyModifiersDefaultsKey,
        globalToggleKeyLabelDefaultsKey,
        acceptanceGranularityDefaultsKey,
        powerModelSwitchingEnabledDefaultsKey,
        appleLanguageFallbackEnabledDefaultsKey,
        keepFallbackModelLoadedDefaultsKey,
        batteryEngineDefaultsKey,
        batteryModelFilenameDefaultsKey,
        batteryEndpointModelNameDefaultsKey,
        pluggedInEngineDefaultsKey,
        pluggedInModelFilenameDefaultsKey,
        pluggedInEndpointModelNameDefaultsKey
    ]

    // MARK: - Load

    /// Resolves every preference from `UserDefaults`, applying first-launch defaults and the legacy
    /// migrations, then writes the resolved values back so the migrations are sticky. The unconditional
    /// write-back is load-bearing: it re-persists rewritten legacy values and default lowerings so they
    /// reach existing installs on the very next launch. Do not reorder or prune the resolution branches
    /// without a matching migration test; each one protects an existing user's settings.
    func load(configuration: SuggestionConfiguration) -> SuggestionSettingsData {
        let resolvedGloballyEnabled = bool(forKey: Self.isGloballyEnabledDefaultsKey, default: true)
        // Expired pauses are discarded during launch so a Mac that was asleep or powered off past
        // the deadline never comes back in a stale disabled state.
        let persistedPauseState = userDefaults.data(forKey: Self.pauseStateDefaultsKey)
            .flatMap { try? JSONDecoder().decode(SuggestionPauseState.self, from: $0) }
        let resolvedPauseState = persistedPauseState?.activeState()
        let resolvedDisabledAppRules = loadDisabledAppRules()
        let resolvedPerAppShortcutOverrides = loadPerAppShortcutOverrides()
        // Off by default: a fast second Tab has always accepted one more word, and turning it into a
        // whole-suggestion accept is an opt-in change to that muscle memory.
        let resolvedDoubleTapAcceptsEntireSuggestion = bool(forKey: Self.doubleTapFullAcceptanceDefaultsKey, default: false)
        // Off by default: Tab has always accepted wherever a suggestion shows.
        let resolvedTabLeavesSingleLineFields = bool(forKey: Self.tabLeavesSingleLineFieldsDefaultsKey, default: false)
        let resolvedShowIndicator: Bool = if let modeString = userDefaults.string(
            forKey: Self.selectedIndicatorModeDefaultsKey
        ) {
            modeString != ActivationIndicatorMode.hidden.rawValue
        } else {
            bool(forKey: Self.showCaretIndicatorDefaultsKey, default: true)
        }
        let resolvedShowAcceptanceHint = bool(forKey: Self.showAcceptanceHintDefaultsKey, default: true)
        // Defaults to false so ghost text stays out of terminals out of the box, matching how
        // standalone terminal apps are already skipped. Existing installs (no key) get the same.
        let resolvedSuggestInIntegratedTerminals = bool(forKey: Self.suggestInIntegratedTerminalsDefaultsKey, default: false)
        // Opt-in for everyone: an existing install without the key starts with it off as well.
        let resolvedSuggestInGhostty = bool(forKey: Self.suggestInGhosttyDefaultsKey, default: false)
        let resolvedCustomSuggestionTextColorHex = Self.normalizedHexString(
            userDefaults.string(forKey: Self.customSuggestionTextColorHexDefaultsKey)
        )
        let resolvedGhostTextOpacity = clampedDouble(
            forKey: Self.ghostTextOpacityDefaultsKey,
            default: Self.defaultGhostTextOpacity,
            clamp: { Self.clampedGhostTextOpacity($0) }
        )
        let resolvedGhostTextSizeMultiplier = clampedDouble(
            forKey: Self.ghostTextSizeMultiplierDefaultsKey,
            default: Self.defaultGhostTextSizeMultiplier,
            clamp: { Self.clampedGhostTextSizeMultiplier($0) }
        )
        let ghostFontSizeBounds = resolvedGhostFontSizeBounds()

        let resolvedEngine = rawValue(forKey: Self.selectedEngineDefaultsKey, default: SuggestionEngineKind.llamaOpenSource)
        let resolvedOpenAICompatibleBaseURL = userDefaults
            .string(forKey: Self.openAICompatibleBaseURLDefaultsKey)
            ?? OpenAICompatibleEndpointConfiguration.defaultBaseURLString
        // Setups saved before providers existed have no provider key: derive it from the saved
        // address (the default Ollama URL when none was saved) instead of writing anything here.
        let resolvedOpenAICompatibleProvider = userDefaults
            .string(forKey: Self.openAICompatibleProviderDefaultsKey)
            .flatMap(OpenAICompatibleProvider.init(rawValue:))
            ?? OpenAICompatibleProvider.detect(baseURLString: resolvedOpenAICompatibleBaseURL)
        let resolvedOpenAICompatibleModelName = userDefaults
            .string(forKey: Self.openAICompatibleModelNameDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedOpenAICompatibleAPIMode =
            rawValue(forKey: Self.openAICompatibleAPIModeDefaultsKey, default: OpenAICompatibleAPIMode.chatCompletions)
        // Revalidated on load: text edited outside Settings that no longer validates is never sent.
        let resolvedOpenAICompatibleExtraParameters = OpenAICompatibleExtraParameters.restoredEntries(
            from: userDefaults.dictionary(forKey: Self.endpointExtraParametersDefaultsKey) as? [String: String] ?? [:]
        )
        let resolvedWordCountPreset: SuggestionWordCountPreset = {
            let storedRaw = userDefaults.string(forKey: Self.selectedWordCountPresetDefaultsKey)
            // Migrate the retired "3-7" raw value to its replacement "4-7" so users who picked
            // the short preset don't silently jump to the default after #475 split the short
            // tier into 2-4 and 4-7.
            if storedRaw == Self.legacyShortPresetRawValue {
                return .fourToSeven
            }
            return storedRaw.flatMap(SuggestionWordCountPreset.init(rawValue:))
                ?? configuration.defaultWordCountPreset
        }()
        let resolvedUsingCustomWordCountRange = bool(forKey: Self.usingCustomWordCountRangeDefaultsKey, default: false)
        let resolvedCustomRange: SuggestionWordRange = SuggestionWordRange.clamped(
            low: userDefaults.object(forKey: Self.customWordCountLowWordsDefaultsKey) as? Int
                ?? Self.defaultCustomWordCountLowWords,
            high: userDefaults.object(forKey: Self.customWordCountHighWordsDefaultsKey) as? Int
                ?? Self.defaultCustomWordCountHighWords
        )
        let resolvedClipboardContextEnabled = bool(forKey: Self.clipboardContextEnabledDefaultsKey, default: false)
        // Defaults to true: knowing the app/window/domain is the difference between on-topic and
        // generic suggestions, the data never leaves the device, and the capture is one cached
        // Accessibility read per field. Users who want fully context-free prompts can switch it off.
        let resolvedSurfaceContextEnabled = bool(forKey: Self.surfaceContextEnabledDefaultsKey, default: true)
        // Defaults to false so the visual-context pipeline keeps running for existing users; opting
        // into fast mode turns it off.
        let resolvedFastModeEnabled = bool(forKey: Self.fastModeEnabledDefaultsKey, default: false)
        // Hiding a completion on a misspelled current word and offering a fix remain the default
        // behavior. Automatic replacement is deliberately opt-in because it mutates host-app text
        // without a confirmation key.
        let resolvedSuppressCompletionsOnTypo = bool(forKey: Self.suppressCompletionsOnTypoDefaultsKey, default: true)
        let resolvedOfferTypoCorrections = bool(forKey: Self.offerTypoCorrectionsDefaultsKey, default: true)
        let resolvedEnabledSpellingDictionaryCodes: [String] = {
            guard userDefaults.object(forKey: Self.spellingDictionaryCodesDefaultsKey) != nil else {
                return SpellingDictionaryCatalog.defaultEnabledCodes
            }
            return SpellingDictionaryCatalog.normalize(
                userDefaults.stringArray(forKey: Self.spellingDictionaryCodesDefaultsKey) ?? []
            )
        }()
        let resolvedAutomaticallyFixTypos = bool(forKey: Self.automaticallyFixTyposDefaultsKey, default: false)
        let resolvedKeptSpellings = KeptSpellings.normalize(
            userDefaults.stringArray(forKey: Self.keptSpellingsDefaultsKey) ?? []
        )
        // Defaults to false so the metrics ring buffer stays empty until the user explicitly opts
        // in from the Performance pane.
        let resolvedPerformanceTrackingEnabled = bool(forKey: Self.performanceTrackingEnabledDefaultsKey, default: false)
        // Opt-in: Low Power Mode is routine on laptops, and silently withholding suggestions there
        // reads as Cotabby being broken. Users who want the battery saving turn it on in Settings.
        let resolvedLowPowerModeAutoDisableEnabled = bool(forKey: Self.lowPowerModeAutoDisableDefaultsKey, default: false)
        // Existing installs keep the status item unless the user explicitly hides it. Hiding the
        // item must never terminate the accessory app because autocomplete continues in the background.
        let resolvedMenuBarIconVisible = bool(forKey: Self.menuBarIconVisibleDefaultsKey, default: true)
        // Default to visible so existing installs keep the running-word-count badge they're used
        // to seeing. The toggle lets users who find the badge noisy hide it from the menu bar.
        let resolvedMenuBarWordCountVisible = bool(forKey: Self.menuBarWordCountVisibleDefaultsKey, default: true)
        // Default `.auto` keeps existing users on the byte-for-byte original inline rendering for
        // hosts that report exact/derived caret geometry; only `.estimated` hosts see the new popup
        // card. Power users can pin one mode from Settings or the menu bar.
        let resolvedMirrorPreference = rawValue(forKey: Self.mirrorPreferenceDefaultsKey, default: MirrorPreference.auto)
        let resolvedUserName: String = if userDefaults.object(forKey: Self.userNameDefaultsKey) == nil {
            configuration.defaultUserName ?? ""
        } else {
            userDefaults.string(forKey: Self.userNameDefaultsKey) ?? ""
        }

        // Absent key means a fresh install: seed the baseline rules (currently empty — rules are
        // opt-in). A present (even empty) value means the user has touched their rules — including
        // clearing them — so we honor it verbatim. Note: the unconditional persist below writes the
        // seeded value back, so the absent/present distinction only matters on the very first launch;
        // if `defaultRules` is ever made non-empty, seed before that first write or existing users
        // (already holding `[]`) won't receive the new defaults.
        let resolvedCustomRules: [String] = if userDefaults.object(forKey: Self.customRulesDefaultsKey) == nil {
            CustomRulesCatalog.defaultRules
        } else {
            CustomRulesCatalog.normalize(userDefaults.stringArray(forKey: Self.customRulesDefaultsKey) ?? [])
        }

        let resolvedExtendedContext = Self.normalizedExtendedContext(
            userDefaults.string(forKey: Self.extendedContextDefaultsKey) ?? ""
        )

        // Prefer the multi-language value once the user has touched it (key present, even if empty).
        // Otherwise migrate the previous single-select choice exactly once; a fresh install gets the
        // default set.
        let resolvedResponseLanguages: [String] = if userDefaults.object(forKey: Self.responseLanguagesDefaultsKey) != nil {
            LanguageCatalog.normalize(userDefaults.stringArray(forKey: Self.responseLanguagesDefaultsKey) ?? [])
        } else if let legacyCode = userDefaults.string(forKey: Self.legacyResponseLanguageDefaultsKey) {
            LanguageCatalog.migratedLanguages(fromLegacyCode: legacyCode)
        } else {
            LanguageCatalog.defaultLanguages
        }

        let resolvedDebounceMilliseconds = cappedMilliseconds(
            forKey: Self.debounceMillisecondsDefaultsKey,
            shippedDefault: configuration.debounceMilliseconds
        )
        let resolvedFocusPollIntervalMilliseconds = cappedMilliseconds(
            forKey: Self.focusPollIntervalMillisecondsDefaultsKey,
            shippedDefault: configuration.focusPollIntervalMilliseconds
        )

        let resolvedMultiLineEnabled = bool(forKey: Self.multiLineEnabledDefaultsKey, default: false)
        // Preserve word-completion behavior for existing installs while allowing users to wait
        // until a word boundary before a new suggestion is generated.
        let resolvedSuggestWithinWords = bool(forKey: Self.suggestWithinWordsDefaultsKey, default: true)
        // Existing installs keep the phrase preview; users can choose a quieter word-at-a-time view.
        let resolvedShowFollowingWords = bool(forKey: Self.showFollowingWordsDefaultsKey, default: true)
        // Absent key seeds the shipped `@` trigger default so mention popovers keep Tab out of the
        // box. A present (even empty) array means the user explicitly edited or cleared the list,
        // so honor it verbatim after normalization.
        let resolvedSuppressedTriggerPrefixes: [String] = {
            guard userDefaults.object(forKey: Self.suppressedTriggerPrefixesDefaultsKey) != nil else {
                return TriggerPrefixSuppressionPolicy.defaultPrefixes
            }
            return TriggerPrefixSuppressionPolicy.normalize(
                userDefaults.stringArray(forKey: Self.suppressedTriggerPrefixesDefaultsKey) ?? []
            )
        }()
        let resolvedEmojiPickerEnabled = bool(forKey: Self.emojiPickerEnabledDefaultsKey, default: true)
        let resolvedMacroExpansionEnabled = bool(forKey: Self.macroExpansionEnabledDefaultsKey, default: true)
        let resolvedPreferredEmojiSkinTone = rawValue(forKey: Self.preferredEmojiSkinToneDefaultsKey, default: EmojiSkinTone.neutral)
        let resolvedPreferredEmojiGender = rawValue(forKey: Self.preferredEmojiGenderDefaultsKey, default: EmojiGender.neutral)
        let resolvedAutoAcceptTrailingPunctuation = bool(forKey: Self.autoAcceptTrailingPunctuationDefaultsKey, default: true)
        // Defaults to false so the WYSIWYG accept behavior is unchanged for existing installs; the
        // trailing space is opt-in from Settings.
        let resolvedAddSpaceAfterAccept = bool(forKey: Self.addSpaceAfterAcceptDefaultsKey, default: false)
        // Missing keys opt existing installations into prediction reuse; an explicit false survives reload.
        let resolvedPredictAheadWhileTyping = bool(forKey: Self.predictAheadWhileTypingDefaultsKey, default: true)
        // Streaming is opt-in; prediction reuse works independently when a user hides partials.
        let resolvedStreamSuggestionsWhileGenerating = bool(forKey: Self.streamWhileGeneratingDefaultsKey, default: false)
        // Defaults to true: the gentle fade-in is the intended out-of-box feel. Users who prefer
        // ghost text to snap in instantly can turn it off, and the overlay suppresses it under
        // Reduce Motion regardless. Existing installs (no key) get the fade on the next launch.
        let resolvedFadeInSuggestions = bool(forKey: Self.fadeInSuggestionsDefaultsKey, default: Self.defaultFadeInSuggestions)
        let persistedFadeInDurationSeconds: Double? =
            if userDefaults.object(forKey: Self.fadeInDurationSecondsDefaultsKey) == nil {
                nil
            } else {
                Self.clampedFadeInDuration(userDefaults.double(forKey: Self.fadeInDurationSecondsDefaultsKey))
            }
        let fadeInDurationDefaultRevision =
            userDefaults.object(forKey: Self.fadeInDurationDefaultRevisionDefaultsKey) as? Int ?? 0
        // `load` writes defaults back, so key presence alone cannot tell us whether someone changed
        // the slider in v0.6.1-beta. That was the only public build with this setting, and it seeded
        // 0.05s. On the first launch after this revision, move only that old-default value (or a truly
        // absent value) to 0.10s. A non-default duration is a real selection and survives unchanged.
        // The revision marker makes this one-shot, so choosing the fastest 0.05s tick afterward sticks.
        let resolvedFadeInDurationSeconds = Self.resolvedFadeInDuration(
            persisted: persistedFadeInDurationSeconds,
            appliedDefaultRevision: fadeInDurationDefaultRevision
        )

        let resolvedAcceptanceKeyCode = CGKeyCode(
            userDefaults.object(forKey: Self.acceptanceKeyCodeDefaultsKey) as? Int
                ?? Int(Self.defaultAcceptanceKeyCode)
        )
        // Absence means a pre-modifier-support install: default to no modifiers so the user's
        // existing bare-key binding keeps working exactly as it did before this feature.
        let resolvedAcceptanceKeyModifiers = ShortcutModifierMask(
            rawValue: UInt32(userDefaults.object(forKey: Self.acceptanceKeyModifiersDefaultsKey) as? Int ?? 0)
        )
        let resolvedAcceptanceKeyLabel = userDefaults.string(forKey: Self.acceptanceKeyLabelDefaultsKey)
            ?? Self.defaultAcceptanceKeyLabel

        let resolvedFullAcceptanceKeyCode = CGKeyCode(
            userDefaults.object(forKey: Self.fullAcceptanceKeyCodeDefaultsKey) as? Int
                ?? Int(Self.defaultFullAcceptanceKeyCode)
        )
        let resolvedFullAcceptanceKeyModifiers = ShortcutModifierMask(
            rawValue: UInt32(userDefaults.object(forKey: Self.fullAcceptanceKeyModifiersDefaultsKey) as? Int ?? 0)
        )
        let resolvedFullAcceptanceKeyLabel = userDefaults.string(forKey: Self.fullAcceptanceKeyLabelDefaultsKey)
            ?? Self.defaultFullAcceptanceKeyLabel

        // Default is unbound. An absent UserDefaults entry must NOT fall back to a real key code —
        // the hotkey is opt-in, and silently binding something would surprise existing users.
        let resolvedGlobalToggleKeyCode = CGKeyCode(
            userDefaults.object(forKey: Self.globalToggleKeyCodeDefaultsKey) as? Int
                ?? Int(Self.disabledKeyCode)
        )
        let resolvedGlobalToggleKeyModifiers = ShortcutModifierMask(
            rawValue: UInt32(userDefaults.object(forKey: Self.globalToggleKeyModifiersDefaultsKey) as? Int ?? 0)
        )
        let resolvedGlobalToggleKeyLabel = userDefaults.string(forKey: Self.globalToggleKeyLabelDefaultsKey)
            ?? Self.disabledKeyLabel
        // Default `.word` preserves the pre-feature behavior for existing installs that have no
        // value persisted yet. Invalid persisted values fall back to `.word` rather than crashing
        // so a hand-edited UserDefault can't strand the user.
        let resolvedAcceptanceGranularity = rawValue(forKey: Self.acceptanceGranularityDefaultsKey, default: AcceptanceGranularity.word)

        let resolvedPowerBasedModelSwitchingEnabled = bool(forKey: Self.powerModelSwitchingEnabledDefaultsKey, default: false)
        // On by default: falling back is what Cotabby has always done for unsupported languages.
        let resolvedAppleLanguageFallbackEnabled = bool(forKey: Self.appleLanguageFallbackEnabledDefaultsKey, default: true)
        let resolvedKeepsFallbackModelLoaded = bool(forKey: Self.keepFallbackModelLoadedDefaultsKey, default: false)
        let resolvedBatteryEngine = rawValue(forKey: Self.batteryEngineDefaultsKey, default: SuggestionEngineKind.llamaOpenSource)
        let resolvedBatteryModelFilename = userDefaults.string(forKey: Self.batteryModelFilenameDefaultsKey) ?? ""
        let resolvedBatteryEndpointModelName = userDefaults
            .string(forKey: Self.batteryEndpointModelNameDefaultsKey) ?? ""
        let resolvedPluggedInEngine = rawValue(forKey: Self.pluggedInEngineDefaultsKey, default: SuggestionEngineKind.llamaOpenSource)
        let resolvedPluggedInModelFilename = userDefaults.string(forKey: Self.pluggedInModelFilenameDefaultsKey) ?? ""
        let resolvedPluggedInEndpointModelName = userDefaults
            .string(forKey: Self.pluggedInEndpointModelNameDefaultsKey) ?? ""

        let data = SuggestionSettingsData(
            general: SuggestionGeneralSettings(
                isGloballyEnabled: resolvedGloballyEnabled,
                pauseState: resolvedPauseState,
                disabledAppRules: resolvedDisabledAppRules,
                suggestInIntegratedTerminals: resolvedSuggestInIntegratedTerminals,
                suggestInGhostty: resolvedSuggestInGhostty,
                isPerformanceTrackingEnabled: resolvedPerformanceTrackingEnabled,
                isLowPowerModeAutoDisableEnabled: resolvedLowPowerModeAutoDisableEnabled
            ),
            engine: SuggestionEngineSettings(
                selectedEngine: resolvedEngine,
                openAICompatibleProvider: resolvedOpenAICompatibleProvider,
                openAICompatibleBaseURL: resolvedOpenAICompatibleBaseURL,
                openAICompatibleModelName: resolvedOpenAICompatibleModelName,
                openAICompatibleAPIMode: resolvedOpenAICompatibleAPIMode,
                endpointExtraParametersByServer: resolvedOpenAICompatibleExtraParameters,
                isPowerBasedModelSwitchingEnabled: resolvedPowerBasedModelSwitchingEnabled,
                batteryEngine: resolvedBatteryEngine,
                batteryModelFilename: resolvedBatteryModelFilename,
                batteryEndpointModelName: resolvedBatteryEndpointModelName,
                pluggedInEngine: resolvedPluggedInEngine,
                pluggedInModelFilename: resolvedPluggedInModelFilename,
                pluggedInEndpointModelName: resolvedPluggedInEndpointModelName,
                isAppleLanguageFallbackEnabled: resolvedAppleLanguageFallbackEnabled,
                keepsFallbackModelLoaded: resolvedKeepsFallbackModelLoaded
            ),
            completion: SuggestionCompletionSettings(
                selectedWordCountPreset: resolvedWordCountPreset,
                isUsingCustomWordCountRange: resolvedUsingCustomWordCountRange,
                customWordCountLowWords: resolvedCustomRange.lowWords,
                customWordCountHighWords: resolvedCustomRange.highWords,
                debounceMilliseconds: resolvedDebounceMilliseconds,
                focusPollIntervalMilliseconds: resolvedFocusPollIntervalMilliseconds,
                isMultiLineEnabled: resolvedMultiLineEnabled,
                suggestWithinWords: resolvedSuggestWithinWords,
                showFollowingWords: resolvedShowFollowingWords,
                suppressedTriggerPrefixes: resolvedSuppressedTriggerPrefixes,
                autoAcceptTrailingPunctuation: resolvedAutoAcceptTrailingPunctuation,
                addSpaceAfterAccept: resolvedAddSpaceAfterAccept,
                streamSuggestionsWhileGenerating: resolvedStreamSuggestionsWhileGenerating,
                predictAheadWhileTyping: resolvedPredictAheadWhileTyping,
                acceptanceGranularity: resolvedAcceptanceGranularity
            ),
            context: SuggestionContextSettings(
                isClipboardContextEnabled: resolvedClipboardContextEnabled,
                isSurfaceContextEnabled: resolvedSurfaceContextEnabled,
                isFastModeEnabled: resolvedFastModeEnabled,
                userName: resolvedUserName,
                customRules: resolvedCustomRules,
                responseLanguages: resolvedResponseLanguages,
                extendedContext: resolvedExtendedContext
            ),
            correction: SuggestionCorrectionSettings(
                suppressCompletionsOnTypo: resolvedSuppressCompletionsOnTypo,
                offerTypoCorrections: resolvedOfferTypoCorrections,
                enabledSpellingDictionaryCodes: resolvedEnabledSpellingDictionaryCodes,
                automaticallyFixTypos: resolvedAutomaticallyFixTypos,
                keptSpellings: resolvedKeptSpellings
            ),
            presentation: SuggestionPresentationSettings(
                showIndicator: resolvedShowIndicator,
                showAcceptanceHint: resolvedShowAcceptanceHint,
                customSuggestionTextColorHex: resolvedCustomSuggestionTextColorHex,
                ghostTextOpacity: resolvedGhostTextOpacity,
                ghostTextSizeMultiplier: resolvedGhostTextSizeMultiplier,
                ghostFontSizeFloor: ghostFontSizeBounds.floor,
                ghostFontSizeCeiling: ghostFontSizeBounds.ceiling,
                isMenuBarIconVisible: resolvedMenuBarIconVisible,
                isMenuBarWordCountVisible: resolvedMenuBarWordCountVisible,
                mirrorPreference: resolvedMirrorPreference,
                fadeInSuggestions: resolvedFadeInSuggestions,
                fadeInDurationSeconds: resolvedFadeInDurationSeconds,
                // Missing keys read as false: plain suggestions stay the default for every install.
                isGhostTextBold: userDefaults.bool(forKey: Self.ghostTextBoldDefaultsKey),
                isGhostTextItalic: userDefaults.bool(forKey: Self.ghostTextItalicDefaultsKey),
                matchesHostTextSize: userDefaults.bool(forKey: Self.matchesHostTextSizeDefaultsKey),
                showDevelopmentDebugOverlays: userDefaults.bool(forKey: Self.showDevelopmentDebugOverlaysDefaultsKey)
            ),
            inlineFeatures: SuggestionInlineFeatureSettings(
                isEmojiPickerEnabled: resolvedEmojiPickerEnabled,
                isMacroExpansionEnabled: resolvedMacroExpansionEnabled,
                preferredEmojiSkinTone: resolvedPreferredEmojiSkinTone,
                preferredEmojiGender: resolvedPreferredEmojiGender
            ),
            shortcuts: SuggestionShortcutSettings(
                acceptance: SuggestionShortcutBindingSettings(
                    keyCode: resolvedAcceptanceKeyCode,
                    modifiers: resolvedAcceptanceKeyModifiers,
                    label: resolvedAcceptanceKeyLabel
                ),
                fullAcceptance: FullAcceptanceShortcut(
                    keyBinding: SuggestionShortcutBindingSettings(
                        keyCode: resolvedFullAcceptanceKeyCode,
                        modifiers: resolvedFullAcceptanceKeyModifiers,
                        label: resolvedFullAcceptanceKeyLabel
                    ),
                    doubleTap: resolvedDoubleTapAcceptsEntireSuggestion
                ),
                globalToggle: SuggestionShortcutBindingSettings(
                    keyCode: resolvedGlobalToggleKeyCode,
                    modifiers: resolvedGlobalToggleKeyModifiers,
                    label: resolvedGlobalToggleKeyLabel
                ),
                perAppOverrides: resolvedPerAppShortcutOverrides,
                tabLeavesSingleLineFields: resolvedTabLeavesSingleLineFields
            )
        )

        // Unconditional write-back so the resolved (possibly migrated or default-capped) values are
        // sticky on the next launch. Mirrors the resolution above field-for-field.
        saveGloballyEnabled(data.isGloballyEnabled)
        savePauseState(data.pauseState)
        saveDisabledAppRules(data.disabledAppRules)
        saveSuggestInIntegratedTerminals(data.suggestInIntegratedTerminals)
        saveSuggestInGhostty(data.suggestInGhostty)
        saveShowIndicator(data.showIndicator)
        saveShowAcceptanceHint(data.showAcceptanceHint)
        saveShowDevelopmentDebugOverlays(data.presentation.showDevelopmentDebugOverlays)
        saveCustomSuggestionTextColorHex(data.customSuggestionTextColorHex)
        saveGhostTextOpacity(data.ghostTextOpacity)
        saveGhostTextSizeMultiplier(data.ghostTextSizeMultiplier)
        saveGhostFontSizeFloor(data.ghostFontSizeFloor)
        saveGhostFontSizeCeiling(data.ghostFontSizeCeiling)
        saveSelectedEngine(data.selectedEngine)
        saveOpenAICompatibleProvider(data.openAICompatibleProvider)
        saveOpenAICompatibleBaseURL(data.openAICompatibleBaseURL)
        saveOpenAICompatibleModelName(data.openAICompatibleModelName)
        saveOpenAICompatibleAPIMode(data.openAICompatibleAPIMode)
        saveOpenAICompatibleExtraParameters(data.endpointExtraParametersByServer)
        saveSelectedWordCountPreset(data.selectedWordCountPreset)
        saveUsingCustomWordCountRange(data.isUsingCustomWordCountRange)
        saveCustomWordCountRange(low: data.customWordCountLowWords, high: data.customWordCountHighWords)
        saveClipboardContextEnabled(data.isClipboardContextEnabled)
        saveSurfaceContextEnabled(data.isSurfaceContextEnabled)
        saveFastModeEnabled(data.isFastModeEnabled)
        saveSuppressCompletionsOnTypo(data.suppressCompletionsOnTypo)
        saveOfferTypoCorrections(data.offerTypoCorrections)
        saveEnabledSpellingDictionaryCodes(data.enabledSpellingDictionaryCodes)
        saveAutomaticallyFixTypos(data.automaticallyFixTypos)
        saveKeptSpellings(data.keptSpellings)
        savePerformanceTrackingEnabled(data.isPerformanceTrackingEnabled)
        saveLowPowerModeAutoDisableEnabled(data.isLowPowerModeAutoDisableEnabled)
        saveMenuBarIconVisible(data.isMenuBarIconVisible)
        saveMenuBarWordCountVisible(data.isMenuBarWordCountVisible)
        saveMirrorPreference(data.mirrorPreference)
        saveUserName(data.userName)
        saveCustomRules(data.customRules)
        saveExtendedContext(data.extendedContext)
        saveResponseLanguages(data.responseLanguages)
        saveDebounceMilliseconds(data.debounceMilliseconds)
        saveFocusPollIntervalMilliseconds(data.focusPollIntervalMilliseconds)
        saveMultiLineEnabled(data.isMultiLineEnabled)
        saveSuggestWithinWords(data.suggestWithinWords)
        saveShowFollowingWords(data.showFollowingWords)
        saveSuppressedTriggerPrefixes(data.suppressedTriggerPrefixes)
        saveEmojiPickerEnabled(data.isEmojiPickerEnabled)
        saveMacroExpansionEnabled(data.isMacroExpansionEnabled)
        savePreferredEmojiSkinTone(data.preferredEmojiSkinTone)
        savePreferredEmojiGender(data.preferredEmojiGender)
        saveAutoAcceptTrailingPunctuation(data.autoAcceptTrailingPunctuation)
        saveAddSpaceAfterAccept(data.addSpaceAfterAccept)
        saveStreamSuggestionsWhileGenerating(data.streamSuggestionsWhileGenerating)
        savePredictAheadWhileTyping(data.predictAheadWhileTyping)
        saveFadeInSuggestions(data.fadeInSuggestions)
        saveGhostTextBold(data.isGhostTextBold)
        saveGhostTextItalic(data.isGhostTextItalic)
        saveFadeInDurationSeconds(data.fadeInDurationSeconds)
        saveMatchesHostTextSize(data.matchesHostTextSize)
        saveAcceptanceKey(data.shortcuts.acceptance)
        saveFullAcceptance(data.shortcuts.fullAcceptance)
        saveGlobalToggleKey(data.shortcuts.globalToggle)
        savePerAppShortcutOverrides(data.perAppShortcutOverrides)
        saveTabLeavesSingleLineFields(data.tabLeavesSingleLineFields)
        saveAcceptanceGranularity(data.acceptanceGranularity)
        savePowerBasedModelSwitchingEnabled(data.isPowerBasedModelSwitchingEnabled)
        saveAppleLanguageFallbackEnabled(data.isAppleLanguageFallbackEnabled)
        saveKeepsFallbackModelLoaded(data.keepsFallbackModelLoaded)
        saveBatteryEngine(data.batteryEngine)
        saveBatteryModelFilename(data.batteryModelFilename)
        saveBatteryEndpointModelName(data.batteryEndpointModelName)
        savePluggedInEngine(data.pluggedInEngine)
        savePluggedInModelFilename(data.pluggedInModelFilename)
        savePluggedInEndpointModelName(data.pluggedInEndpointModelName)

        // The custom indicator icon feature was removed; scrub any previously-persisted PNG so
        // users who picked one in an older build get the default cat icon back automatically.
        userDefaults.removeObject(forKey: "cotabbyCustomIndicatorImageData")

        return data
    }

    // MARK: - Read helpers

    /// An absent key (or a value of the wrong type) reads as the default. `UserDefaults.bool`
    /// cannot express that: it reads an absent key as `false`, which would silently flip every
    /// default-on preference off for an install that has never written the key.
    private func bool(forKey key: String, default defaultValue: Bool) -> Bool {
        userDefaults.object(forKey: key) as? Bool ?? defaultValue
    }

    /// An unknown raw value falls back to the default rather than failing, so a value written by a
    /// newer build (or edited by hand) cannot strand the user on launch.
    private func rawValue<Value: RawRepresentable>(
        forKey key: String,
        default defaultValue: Value
    ) -> Value where Value.RawValue == String {
        userDefaults.string(forKey: key).flatMap(Value.init(rawValue:)) ?? defaultValue
    }

    /// Key presence is checked first because `UserDefaults.double` reads an absent key as 0, which
    /// a clamp would turn into the range minimum instead of the intended default.
    private func clampedDouble(
        forKey key: String,
        default defaultValue: Double,
        clamp: (Double) -> Double
    ) -> Double {
        guard userDefaults.object(forKey: key) != nil else {
            return defaultValue
        }
        return clamp(userDefaults.double(forKey: key))
    }

    /// Reads a cadence in milliseconds, capped at the shipped default so that lowering a default
    /// reaches existing installs on their next launch (the old 50ms debounce and 80ms focus poll
    /// were persisted as first-launch defaults). The steppers are hidden from the UI today, so any
    /// persisted value is a previous default rather than a user choice.
    private func cappedMilliseconds(forKey key: String, shippedDefault: Int) -> Int {
        let raw = userDefaults.object(forKey: key) as? Int ?? shippedDefault
        return max(10, min(500, min(raw, shippedDefault)))
    }

    // MARK: - Reset

    /// Clears every persisted preference this store owns, then re-resolves and writes back the
    /// first-launch defaults, returning the pristine `SuggestionSettingsData`. Routing through `load`
    /// means the same migrations and write-back the app relies on at launch also run here, so the
    /// reset is durable on the next launch and cannot drift from normal startup. Scope is exactly the
    /// keys in `allPreferenceDefaultsKeys`; unrelated app state (onboarding, login-item flag, counters,
    /// usage history, metrics) is left untouched.
    func resetToDefaults(configuration: SuggestionConfiguration) -> SuggestionSettingsData {
        for key in Self.allPreferenceDefaultsKeys {
            userDefaults.removeObject(forKey: key)
        }
        return load(configuration: configuration)
    }

    // MARK: - Save (one method per field; the facade routes its setters through these)

    func saveGloballyEnabled(_ enabled: Bool) {
        userDefaults.set(enabled, forKey: Self.isGloballyEnabledDefaultsKey)
    }

    func savePauseState(_ pauseState: SuggestionPauseState?) {
        guard let pauseState else {
            userDefaults.removeObject(forKey: Self.pauseStateDefaultsKey)
            return
        }

        if let data = try? JSONEncoder().encode(pauseState) {
            userDefaults.set(data, forKey: Self.pauseStateDefaultsKey)
        }
    }

    func saveSuggestInIntegratedTerminals(_ enabled: Bool) {
        userDefaults.set(enabled, forKey: Self.suggestInIntegratedTerminalsDefaultsKey)
    }

    func saveSuggestInGhostty(_ enabled: Bool) {
        userDefaults.set(enabled, forKey: Self.suggestInGhosttyDefaultsKey)
    }

    func saveDisabledAppRules(_ rules: [DisabledApplicationRule]) {
        guard !rules.isEmpty else {
            userDefaults.removeObject(forKey: Self.disabledAppRulesDefaultsKey)
            return
        }

        if let data = try? JSONEncoder().encode(rules) {
            userDefaults.set(data, forKey: Self.disabledAppRulesDefaultsKey)
        }
    }

    func saveTabLeavesSingleLineFields(_ enabled: Bool) {
        userDefaults.set(enabled, forKey: Self.tabLeavesSingleLineFieldsDefaultsKey)
    }

    /// Removing the key for an empty list keeps reset state identical to a fresh install.
    func savePerAppShortcutOverrides(_ overrides: [PerAppShortcutOverride]) {
        guard !overrides.isEmpty else {
            userDefaults.removeObject(forKey: Self.perAppShortcutOverridesDefaultsKey)
            return
        }

        if let data = try? JSONEncoder().encode(overrides) {
            userDefaults.set(data, forKey: Self.perAppShortcutOverridesDefaultsKey)
        }
    }

    func saveShowIndicator(_ show: Bool) {
        let mode: ActivationIndicatorMode = show ? .fieldEdgeIcon : .hidden
        userDefaults.set(mode.rawValue, forKey: Self.selectedIndicatorModeDefaultsKey)
        userDefaults.set(show, forKey: Self.showCaretIndicatorDefaultsKey)
    }

    func saveShowDevelopmentDebugOverlays(_ show: Bool) {
        userDefaults.set(show, forKey: Self.showDevelopmentDebugOverlaysDefaultsKey)
    }

    func saveShowAcceptanceHint(_ show: Bool) {
        userDefaults.set(show, forKey: Self.showAcceptanceHintDefaultsKey)
    }

    func saveCustomSuggestionTextColorHex(_ hex: String?) {
        if let hex {
            userDefaults.set(hex, forKey: Self.customSuggestionTextColorHexDefaultsKey)
        } else {
            userDefaults.removeObject(forKey: Self.customSuggestionTextColorHexDefaultsKey)
        }
    }

    func saveGhostTextOpacity(_ opacity: Double) {
        userDefaults.set(opacity, forKey: Self.ghostTextOpacityDefaultsKey)
    }

    func saveGhostTextSizeMultiplier(_ multiplier: Double) {
        userDefaults.set(multiplier, forKey: Self.ghostTextSizeMultiplierDefaultsKey)
    }

    func saveGhostFontSizeFloor(_ points: Double) {
        userDefaults.set(points, forKey: Self.ghostFontSizeFloorDefaultsKey)
    }

    func saveGhostFontSizeCeiling(_ points: Double) {
        userDefaults.set(points, forKey: Self.ghostFontSizeCeilingDefaultsKey)
    }

    func saveSelectedEngine(_ engine: SuggestionEngineKind) {
        userDefaults.set(engine.rawValue, forKey: Self.selectedEngineDefaultsKey)
    }

    func saveOpenAICompatibleProvider(_ provider: OpenAICompatibleProvider) {
        userDefaults.set(provider.rawValue, forKey: Self.openAICompatibleProviderDefaultsKey)
    }

    func saveOpenAICompatibleBaseURL(_ baseURL: String) {
        userDefaults.set(baseURL, forKey: Self.openAICompatibleBaseURLDefaultsKey)
    }

    func saveOpenAICompatibleModelName(_ modelName: String) {
        userDefaults.set(modelName, forKey: Self.openAICompatibleModelNameDefaultsKey)
    }

    func saveOpenAICompatibleExtraParameters(_ parametersByServer: [String: String]) {
        userDefaults.set(parametersByServer, forKey: Self.endpointExtraParametersDefaultsKey)
    }

    func saveOpenAICompatibleAPIMode(_ mode: OpenAICompatibleAPIMode) {
        userDefaults.set(mode.rawValue, forKey: Self.openAICompatibleAPIModeDefaultsKey)
    }

    func saveAppleLanguageFallbackEnabled(_ enabled: Bool) {
        userDefaults.set(enabled, forKey: Self.appleLanguageFallbackEnabledDefaultsKey)
    }

    func saveKeepsFallbackModelLoaded(_ enabled: Bool) {
        userDefaults.set(enabled, forKey: Self.keepFallbackModelLoadedDefaultsKey)
    }

    func savePowerBasedModelSwitchingEnabled(_ enabled: Bool) {
        userDefaults.set(enabled, forKey: Self.powerModelSwitchingEnabledDefaultsKey)
    }

    func saveBatteryEngine(_ engine: SuggestionEngineKind) {
        userDefaults.set(engine.rawValue, forKey: Self.batteryEngineDefaultsKey)
    }

    func saveBatteryModelFilename(_ filename: String) {
        userDefaults.set(filename, forKey: Self.batteryModelFilenameDefaultsKey)
    }

    func saveBatteryEndpointModelName(_ modelName: String) {
        userDefaults.set(modelName, forKey: Self.batteryEndpointModelNameDefaultsKey)
    }

    func savePluggedInEngine(_ engine: SuggestionEngineKind) {
        userDefaults.set(engine.rawValue, forKey: Self.pluggedInEngineDefaultsKey)
    }

    func savePluggedInModelFilename(_ filename: String) {
        userDefaults.set(filename, forKey: Self.pluggedInModelFilenameDefaultsKey)
    }

    func savePluggedInEndpointModelName(_ modelName: String) {
        userDefaults.set(modelName, forKey: Self.pluggedInEndpointModelNameDefaultsKey)
    }

    func saveSelectedWordCountPreset(_ preset: SuggestionWordCountPreset) {
        userDefaults.set(preset.rawValue, forKey: Self.selectedWordCountPresetDefaultsKey)
    }

    func saveUsingCustomWordCountRange(_ enabled: Bool) {
        userDefaults.set(enabled, forKey: Self.usingCustomWordCountRangeDefaultsKey)
    }

    func saveCustomWordCountRange(low: Int, high: Int) {
        let normalized = SuggestionWordRange.clamped(low: low, high: high)
        userDefaults.set(normalized.lowWords, forKey: Self.customWordCountLowWordsDefaultsKey)
        userDefaults.set(normalized.highWords, forKey: Self.customWordCountHighWordsDefaultsKey)
    }

    func saveClipboardContextEnabled(_ enabled: Bool) {
        userDefaults.set(enabled, forKey: Self.clipboardContextEnabledDefaultsKey)
    }

    func saveSurfaceContextEnabled(_ enabled: Bool) {
        userDefaults.set(enabled, forKey: Self.surfaceContextEnabledDefaultsKey)
    }

    func saveFastModeEnabled(_ enabled: Bool) {
        userDefaults.set(enabled, forKey: Self.fastModeEnabledDefaultsKey)
    }

    func saveSuppressCompletionsOnTypo(_ enabled: Bool) {
        userDefaults.set(enabled, forKey: Self.suppressCompletionsOnTypoDefaultsKey)
    }

    func saveOfferTypoCorrections(_ enabled: Bool) {
        userDefaults.set(enabled, forKey: Self.offerTypoCorrectionsDefaultsKey)
    }

    func saveEnabledSpellingDictionaryCodes(_ codes: [String]) {
        userDefaults.set(
            SpellingDictionaryCatalog.normalize(codes),
            forKey: Self.spellingDictionaryCodesDefaultsKey
        )
    }

    func saveAutomaticallyFixTypos(_ enabled: Bool) {
        userDefaults.set(enabled, forKey: Self.automaticallyFixTyposDefaultsKey)
    }

    func saveKeptSpellings(_ words: [String]) {
        userDefaults.set(KeptSpellings.normalize(words), forKey: Self.keptSpellingsDefaultsKey)
    }

    func savePerformanceTrackingEnabled(_ enabled: Bool) {
        userDefaults.set(enabled, forKey: Self.performanceTrackingEnabledDefaultsKey)
    }

    func saveLowPowerModeAutoDisableEnabled(_ enabled: Bool) {
        userDefaults.set(enabled, forKey: Self.lowPowerModeAutoDisableDefaultsKey)
    }

    func saveMenuBarIconVisible(_ visible: Bool) {
        userDefaults.set(visible, forKey: Self.menuBarIconVisibleDefaultsKey)
    }

    func saveMenuBarWordCountVisible(_ visible: Bool) {
        userDefaults.set(visible, forKey: Self.menuBarWordCountVisibleDefaultsKey)
    }

    func saveMirrorPreference(_ preference: MirrorPreference) {
        userDefaults.set(preference.rawValue, forKey: Self.mirrorPreferenceDefaultsKey)
    }

    func saveUserName(_ name: String) {
        userDefaults.set(name, forKey: Self.userNameDefaultsKey)
    }

    func saveCustomRules(_ rules: [String]) {
        userDefaults.set(rules, forKey: Self.customRulesDefaultsKey)
    }

    func saveResponseLanguages(_ languages: [String]) {
        userDefaults.set(languages, forKey: Self.responseLanguagesDefaultsKey)
    }

    func saveExtendedContext(_ context: String) {
        if context.isEmpty {
            userDefaults.removeObject(forKey: Self.extendedContextDefaultsKey)
        } else {
            userDefaults.set(context, forKey: Self.extendedContextDefaultsKey)
        }
    }

    func saveDebounceMilliseconds(_ value: Int) {
        userDefaults.set(value, forKey: Self.debounceMillisecondsDefaultsKey)
    }

    func saveFocusPollIntervalMilliseconds(_ value: Int) {
        userDefaults.set(value, forKey: Self.focusPollIntervalMillisecondsDefaultsKey)
    }

    func saveMultiLineEnabled(_ enabled: Bool) {
        userDefaults.set(enabled, forKey: Self.multiLineEnabledDefaultsKey)
    }

    func saveSuggestWithinWords(_ enabled: Bool) {
        userDefaults.set(enabled, forKey: Self.suggestWithinWordsDefaultsKey)
    }

    func saveShowFollowingWords(_ enabled: Bool) {
        userDefaults.set(enabled, forKey: Self.showFollowingWordsDefaultsKey)
    }

    func saveSuppressedTriggerPrefixes(_ prefixes: [String]) {
        userDefaults.set(prefixes, forKey: Self.suppressedTriggerPrefixesDefaultsKey)
    }

    func saveEmojiPickerEnabled(_ enabled: Bool) {
        userDefaults.set(enabled, forKey: Self.emojiPickerEnabledDefaultsKey)
    }

    func saveMacroExpansionEnabled(_ enabled: Bool) {
        userDefaults.set(enabled, forKey: Self.macroExpansionEnabledDefaultsKey)
    }

    func savePreferredEmojiSkinTone(_ tone: EmojiSkinTone) {
        userDefaults.set(tone.rawValue, forKey: Self.preferredEmojiSkinToneDefaultsKey)
    }

    func savePreferredEmojiGender(_ gender: EmojiGender) {
        userDefaults.set(gender.rawValue, forKey: Self.preferredEmojiGenderDefaultsKey)
    }

    func saveAutoAcceptTrailingPunctuation(_ enabled: Bool) {
        userDefaults.set(enabled, forKey: Self.autoAcceptTrailingPunctuationDefaultsKey)
    }

    func saveAddSpaceAfterAccept(_ enabled: Bool) {
        userDefaults.set(enabled, forKey: Self.addSpaceAfterAcceptDefaultsKey)
    }

    func savePredictAheadWhileTyping(_ enabled: Bool) {
        userDefaults.set(enabled, forKey: Self.predictAheadWhileTypingDefaultsKey)
    }

    func saveStreamSuggestionsWhileGenerating(_ enabled: Bool) {
        userDefaults.set(enabled, forKey: Self.streamWhileGeneratingDefaultsKey)
    }

    func saveFadeInSuggestions(_ enabled: Bool) {
        userDefaults.set(enabled, forKey: Self.fadeInSuggestionsDefaultsKey)
    }

    func saveGhostTextBold(_ enabled: Bool) {
        userDefaults.set(enabled, forKey: Self.ghostTextBoldDefaultsKey)
    }

    func saveGhostTextItalic(_ enabled: Bool) {
        userDefaults.set(enabled, forKey: Self.ghostTextItalicDefaultsKey)
    }

    func saveMatchesHostTextSize(_ enabled: Bool) {
        userDefaults.set(enabled, forKey: Self.matchesHostTextSizeDefaultsKey)
    }

    func saveFadeInDurationSeconds(_ seconds: Double) {
        userDefaults.set(seconds, forKey: Self.fadeInDurationSecondsDefaultsKey)
        let persistedRevision =
            userDefaults.object(forKey: Self.fadeInDurationDefaultRevisionDefaultsKey) as? Int ?? 0
        if persistedRevision < Self.currentFadeInDurationDefaultRevision {
            userDefaults.set(
                Self.currentFadeInDurationDefaultRevision,
                forKey: Self.fadeInDurationDefaultRevisionDefaultsKey
            )
        }
    }

    func saveAcceptanceKey(_ binding: SuggestionShortcutBindingSettings) {
        saveBinding(
            binding,
            keyCodeKey: Self.acceptanceKeyCodeDefaultsKey,
            modifiersKey: Self.acceptanceKeyModifiersDefaultsKey,
            labelKey: Self.acceptanceKeyLabelDefaultsKey
        )
    }

    /// The slot is stored as the two facts earlier builds wrote: the one-press key (the unbound
    /// sentinel unless a key holds the slot) and the double-tap flag. Writing both every time is
    /// what keeps a stale one-press key from surviving next to a double tap.
    func saveFullAcceptance(_ shortcut: FullAcceptanceShortcut) {
        saveBinding(
            shortcut.keyBinding,
            keyCodeKey: Self.fullAcceptanceKeyCodeDefaultsKey,
            modifiersKey: Self.fullAcceptanceKeyModifiersDefaultsKey,
            labelKey: Self.fullAcceptanceKeyLabelDefaultsKey
        )
        userDefaults.set(shortcut.isDoubleTap, forKey: Self.doubleTapFullAcceptanceDefaultsKey)
    }

    func saveGlobalToggleKey(_ binding: SuggestionShortcutBindingSettings) {
        saveBinding(
            binding,
            keyCodeKey: Self.globalToggleKeyCodeDefaultsKey,
            modifiersKey: Self.globalToggleKeyModifiersDefaultsKey,
            labelKey: Self.globalToggleKeyLabelDefaultsKey
        )
    }

    /// Key code and modifier mask are stored as `Int` because that is the type every shipped build
    /// has read them back as.
    private func saveBinding(
        _ binding: SuggestionShortcutBindingSettings,
        keyCodeKey: String,
        modifiersKey: String,
        labelKey: String
    ) {
        userDefaults.set(Int(binding.keyCode), forKey: keyCodeKey)
        userDefaults.set(Int(binding.modifiers.rawValue), forKey: modifiersKey)
        userDefaults.set(binding.label, forKey: labelKey)
    }

    func saveAcceptanceGranularity(_ granularity: AcceptanceGranularity) {
        userDefaults.set(granularity.rawValue, forKey: Self.acceptanceGranularityDefaultsKey)
    }

    // MARK: - Disabled-app rule decoding

    private func loadDisabledAppRules() -> [DisabledApplicationRule] {
        guard let data = userDefaults.data(forKey: Self.disabledAppRulesDefaultsKey),
              let decodedRules = try? JSONDecoder().decode([DisabledApplicationRule].self, from: data)
        else {
            return []
        }

        return Self.sanitizedDisabledAppRules(decodedRules)
    }

    private static func sanitizedDisabledAppRules(
        _ rules: [DisabledApplicationRule]
    ) -> [DisabledApplicationRule] {
        var rulesByBundleIdentifier: [String: DisabledApplicationRule] = [:]

        for rule in rules {
            guard let normalizedBundleIdentifier = normalizedBundleIdentifier(rule.bundleIdentifier)
            else {
                continue
            }

            rulesByBundleIdentifier[normalizedBundleIdentifier] = DisabledApplicationRule(
                bundleIdentifier: normalizedBundleIdentifier,
                displayName: normalizedDisplayName(
                    rule.displayName,
                    fallbackBundleIdentifier: normalizedBundleIdentifier
                )
            )
        }

        return sortedByDisplayName(Array(rulesByBundleIdentifier.values))
    }

    // MARK: - Per-app shortcut override decoding

    private func loadPerAppShortcutOverrides() -> [PerAppShortcutOverride] {
        guard let data = userDefaults.data(forKey: Self.perAppShortcutOverridesDefaultsKey),
              let decoded = try? JSONDecoder().decode([PerAppShortcutOverride].self, from: data)
        else {
            return []
        }

        return Self.sanitizedPerAppShortcutOverrides(decoded)
    }

    /// Normalizes identity fields and deduplicates rows while preserving explicitly tracked apps.
    private static func sanitizedPerAppShortcutOverrides(
        _ overrides: [PerAppShortcutOverride]
    ) -> [PerAppShortcutOverride] {
        var byBundle: [String: PerAppShortcutOverride] = [:]

        for override in overrides {
            guard let normalizedBundleIdentifier = normalizedBundleIdentifier(override.bundleIdentifier) else {
                continue
            }
            byBundle[normalizedBundleIdentifier] = PerAppShortcutOverride(
                bundleIdentifier: normalizedBundleIdentifier,
                displayName: normalizedDisplayName(
                    override.displayName,
                    fallbackBundleIdentifier: normalizedBundleIdentifier
                ),
                acceptance: override.acceptance,
                fullAcceptance: override.fullAcceptance
            )
        }

        return sortedByDisplayName(Array(byBundle.values))
    }

    // MARK: - Pure value normalizers (shared with the facade's setters)

    /// Orders per-application entries the way Settings lists them: by display name ignoring case,
    /// with the bundle identifier breaking ties so equal names never reorder between launches.
    static func sortedByDisplayName<Entry: ApplicationScopedSetting>(_ entries: [Entry]) -> [Entry] {
        entries.sorted {
            if $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedSame {
                return $0.bundleIdentifier < $1.bundleIdentifier
            }

            return $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }
    }

    /// Adds `entry`, replacing any existing entry for the same app, and returns the list in its
    /// listed order. One entry per bundle identifier is the invariant every reader relies on.
    static func upserting<Entry: ApplicationScopedSetting>(_ entry: Entry, into entries: [Entry]) -> [Entry] {
        var entriesByBundleIdentifier = Dictionary(uniqueKeysWithValues: entries.map { ($0.bundleIdentifier, $0) })
        entriesByBundleIdentifier[entry.bundleIdentifier] = entry
        return sortedByDisplayName(Array(entriesByBundleIdentifier.values))
    }

    static func normalizedBundleIdentifier(_ bundleIdentifier: String?) -> String? {
        guard let bundleIdentifier else {
            return nil
        }

        let trimmed = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func normalizedDisplayName(
        _ displayName: String,
        fallbackBundleIdentifier: String
    ) -> String {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallbackBundleIdentifier : trimmed
    }

    static func clampedGhostTextOpacity(_ value: Double) -> Double {
        guard value.isFinite else {
            return defaultGhostTextOpacity
        }

        return min(maximumGhostTextOpacity, max(minimumGhostTextOpacity, value))
    }

    static func clampedGhostTextSizeMultiplier(_ value: Double) -> Double {
        guard value.isFinite else {
            return defaultGhostTextSizeMultiplier
        }

        return min(maximumGhostTextSizeMultiplier, max(minimumGhostTextSizeMultiplier, value))
    }

    static func clampedGhostFontSizeFloor(_ value: Double) -> Double {
        guard value.isFinite else {
            return defaultGhostFontSizeFloor
        }

        return min(maximumGhostFontSizeFloor, max(minimumGhostFontSizeFloor, value))
    }

    static func clampedGhostFontSizeCeiling(_ value: Double) -> Double {
        guard value.isFinite else {
            return defaultGhostFontSizeCeiling
        }

        return min(maximumGhostFontSizeCeiling, max(minimumGhostFontSizeCeiling, value))
    }

    /// Reads the ghost-size floor and ceiling, repairing an inverted pair.
    ///
    /// The two bounds live in separate keys written one at a time, so a crash between the writes can
    /// persist floor > ceiling. `GhostFontSizeLimits` would then clamp with an inverted range and the
    /// ceiling would silently win, so the pair is ordered here rather than trusted. Kept out of
    /// `load()` so that function's branch count stays under the complexity limit; the resolution is
    /// self-contained, which makes it a natural thing to lift out.
    private func resolvedGhostFontSizeBounds() -> (floor: Double, ceiling: Double) {
        let storedFloor = clampedDouble(
            forKey: Self.ghostFontSizeFloorDefaultsKey,
            default: Self.defaultGhostFontSizeFloor,
            clamp: { Self.clampedGhostFontSizeFloor($0) }
        )
        let storedCeiling = clampedDouble(
            forKey: Self.ghostFontSizeCeilingDefaultsKey,
            default: Self.defaultGhostFontSizeCeiling,
            clamp: { Self.clampedGhostFontSizeCeiling($0) }
        )

        let repairedCeiling = max(storedCeiling, storedFloor)
        return (min(storedFloor, repairedCeiling), repairedCeiling)
    }

    static func clampedFadeInDuration(_ value: Double) -> Double {
        guard value.isFinite else {
            return defaultFadeInDuration
        }

        return min(maximumFadeInDuration, max(minimumFadeInDuration, value))
    }

    /// Applies a product-default change once while keeping a person's non-default selection stable.
    /// After the revision is recorded, even the old 0.05s value is treated as an intentional choice.
    private static func resolvedFadeInDuration(persisted: Double?, appliedDefaultRevision: Int) -> Double {
        guard appliedDefaultRevision < currentFadeInDurationDefaultRevision else {
            return persisted ?? defaultFadeInDuration
        }
        guard let persisted else {
            return defaultFadeInDuration
        }
        return persisted == previousDefaultFadeInDuration ? defaultFadeInDuration : persisted
    }

    static func normalizedHexString(_ hex: String?) -> String? {
        guard let hex else {
            return nil
        }

        let trimmed = hex
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
            .uppercased()
        let validCharacters = CharacterSet(charactersIn: "0123456789ABCDEF")
        guard trimmed.count == 6,
              trimmed.unicodeScalars.allSatisfy(validCharacters.contains(_:))
        else {
            return nil
        }

        return trimmed
    }

    /// Length-cap the persisted body at `maximumExtendedContextCharacters` so an accidental paste
    /// of a huge document can't blow out the model's context window on every subsequent request.
    ///
    /// Whitespace is intentionally NOT trimmed here. The TextEditor binding writes back through
    /// `setExtendedContext` on every keystroke, so any trim — including a trailing-space trim —
    /// would strip whitespace the user is mid-way through typing, making it impossible to type a
    /// space at the end of a word. Whitespace-only content is collapsed back to "no value" in
    /// `SuggestionRequestFactory` instead, where the cost is paid once per request rather than once
    /// per keystroke.
    static func normalizedExtendedContext(_ context: String) -> String {
        guard context.count > maximumExtendedContextCharacters else {
            return context
        }
        return String(context.prefix(maximumExtendedContextCharacters))
    }
}

/// A persisted setting scoped to one application: identified by its bundle identifier and listed
/// under its display name. Lets the store sort and upsert disabled-app rules and per-app shortcut
/// overrides with one rule instead of a copy per type.
protocol ApplicationScopedSetting {
    var bundleIdentifier: String { get }
    var displayName: String { get }
}

extension DisabledApplicationRule: ApplicationScopedSetting {}
extension PerAppShortcutOverride: ApplicationScopedSetting {}
