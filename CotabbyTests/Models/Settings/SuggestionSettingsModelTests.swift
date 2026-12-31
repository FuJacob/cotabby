import Combine
import CoreGraphics
import XCTest
@testable import Cotabby

/// Locks the settings facade: every setter persists through the store (so a fresh model reload
/// sees the value), every guard makes repeat writes no-ops, and the cross-field policies
/// (keybinding conflicts, hint-label fallback, power-profile seeding) hold. The pure store is
/// tested in isolation in `SuggestionSettingsStoreTests`; these tests cover the facade wiring,
/// which is exactly the layer a renamed defaults key or a dropped save call would break.
@MainActor
final class SuggestionSettingsModelTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = IsolatedUserDefaults.make()
    }

    override func tearDown() {
        defaults = nil
        super.tearDown()
    }

    private func makeModel() -> SuggestionSettingsModel {
        SuggestionSettingsModel(configuration: .standard, userDefaults: defaults)
    }

    /// @Published sends before the facade setter returns. Observing the emitted snapshot catches
    /// accidentally reading the old property value instead of carrying the publisher's input.
    func test_predictAheadDefaultsOnAndPublishesPersistsAndResetsTheLiveChoice() {
        let model = makeModel()
        var values: [Bool] = []
        let subscription = model.snapshotPublisher.sink { values.append($0.predictAheadWhileTyping) }
        defer { subscription.cancel() }
        XCTAssertTrue(model.predictAheadWhileTyping)
        XCTAssertEqual(values, [true])

        model.setPredictAheadWhileTyping(false)
        model.setPredictAheadWhileTyping(false)
        XCTAssertEqual(values, [true, false])
        XCTAssertFalse(model.domainSettings.completion.predictAheadWhileTyping)
        XCTAssertFalse(model.snapshot.predictAheadWhileTyping)
        XCTAssertFalse(makeModel().predictAheadWhileTyping)

        model.resetToDefaults()
        XCTAssertEqual(values.last, true)
        XCTAssertTrue(model.predictAheadWhileTyping)
        XCTAssertTrue(makeModel().predictAheadWhileTyping)
    }

    // MARK: - Setter persistence round-trip

    func test_debugOverlaysDefaultOffPublishPersistAndResetWithoutChangingInference() {
        let model = makeModel()
        let inferenceSettings = model.snapshot
        var values: [Bool] = []
        let subscription = model.$showDevelopmentDebugOverlays.sink { values.append($0) }
        defer { subscription.cancel() }
        XCTAssertFalse(model.showDevelopmentDebugOverlays)

        model.setShowDevelopmentDebugOverlays(true)
        model.setShowDevelopmentDebugOverlays(true)
        XCTAssertEqual(values, [false, true])
        XCTAssertTrue(model.domainSettings.presentation.showDevelopmentDebugOverlays)
        XCTAssertTrue(makeModel().showDevelopmentDebugOverlays)
        XCTAssertEqual(model.snapshot, inferenceSettings)

        model.resetToDefaults()
        XCTAssertEqual(values.last, false)
        XCTAssertFalse(makeModel().showDevelopmentDebugOverlays)
    }

    func test_setters_persistThroughStoreAndReloadInAFreshModel() {
        let model = makeModel()

        // Each setter runs twice with the same value: the first call exercises the mutate+save
        // path, the second the same-value guard. A silent guard regression (saving anyway) is
        // invisible here, but a broken save or a load/save key mismatch fails the reload below.
        for _ in 0..<2 {
            model.setGloballyEnabled(false)
            model.pauseSuggestions(for: .indefinitely)
            model.selectEngine(.appleIntelligence)
            model.setOpenAICompatibleBaseURL("https://models.example.com/v1")
            model.setOpenAICompatibleModelName("endpoint-model")
            model.setOpenAICompatibleAPIMode(.completions)
            model.selectWordCountPreset(.twelveToTwenty)
            model.setUsingCustomWordCountRange(true)
            model.setCustomWordCountRange(low: 3, high: 9)
            model.setClipboardContextEnabled(false)
            model.setFastModeEnabled(true)
            model.setSuppressCompletionsOnTypo(true)
            model.setOfferTypoCorrections(true)
            model.setAutomaticallyFixTypos(true)
            model.keepSpelling("Cottaby")
            model.setPerformanceTrackingEnabled(true)
            model.setLowPowerModeAutoDisableEnabled(true)
            model.setMenuBarIconVisible(false)
            model.setMenuBarWordCountVisible(false)
            model.setMirrorPreference(.alwaysMirror)
            model.setMultiLineEnabled(true)
            model.setSuggestWithinWords(false)
            model.setShowFollowingWords(false)
            model.setSuppressedTriggerPrefixes(["@", "#"])
            model.setEmojiPickerEnabled(false)
            model.setMacroExpansionEnabled(false)
            model.setPreferredEmojiSkinTone(.mediumDark)
            model.setPreferredEmojiGender(.female)
            model.setAutoAcceptTrailingPunctuation(false)
            model.setFadeInSuggestions(false)
            model.setFadeInDurationSeconds(SuggestionSettingsStore.maximumFadeInDuration)
            model.setAcceptanceGranularity(.phrase)
            model.setSuggestInIntegratedTerminals(true)
            model.setSuggestInGhostty(true)
            model.setShowIndicator(false)
            model.setShowAcceptanceHint(false)
            model.setUserName("Ada")
            model.setExtendedContext("Glossary: cotabby means tea whisk")
            // Mid-range values: a load path that re-clamped to a bound would fail the reload below.
            model.setGhostTextOpacity(0.5)
            model.setGhostTextSizeMultiplier(0.8)
            model.setCustomSuggestionTextColorHex("#a1b2c3")
            model.setPowerBasedModelSwitchingEnabled(true)
            model.setPowerProfileEngine(.appleIntelligence, for: .battery)
            model.setPowerProfileModelFilename("small.gguf", for: .battery)
            model.setPowerProfileEndpointModelName("small-endpoint", for: .battery)
            model.setPowerProfileEngine(.llamaOpenSource, for: .pluggedIn)
            model.setPowerProfileModelFilename("big.gguf", for: .pluggedIn)
            model.setPowerProfileEndpointModelName("big-endpoint", for: .pluggedIn)
        }

        let reloaded = makeModel()
        XCTAssertFalse(reloaded.isGloballyEnabled)
        XCTAssertTrue(reloaded.isTemporarilyPaused)
        XCTAssertEqual(reloaded.selectedEngine, .appleIntelligence)
        XCTAssertEqual(reloaded.openAICompatibleBaseURL, "https://models.example.com/v1")
        XCTAssertEqual(reloaded.openAICompatibleModelName, "endpoint-model")
        XCTAssertEqual(reloaded.openAICompatibleAPIMode, .completions)
        XCTAssertEqual(reloaded.selectedWordCountPreset, .twelveToTwenty)
        XCTAssertTrue(reloaded.isUsingCustomWordCountRange)
        XCTAssertEqual(reloaded.customWordCountLowWords, 3)
        XCTAssertEqual(reloaded.customWordCountHighWords, 9)
        XCTAssertFalse(reloaded.isClipboardContextEnabled)
        XCTAssertTrue(reloaded.isFastModeEnabled)
        XCTAssertTrue(reloaded.suppressCompletionsOnTypo)
        XCTAssertTrue(reloaded.offerTypoCorrections)
        XCTAssertTrue(reloaded.automaticallyFixTypos)
        XCTAssertEqual(reloaded.keptSpellings, ["Cottaby"])
        XCTAssertTrue(reloaded.isPerformanceTrackingEnabled)
        XCTAssertTrue(reloaded.isLowPowerModeAutoDisableEnabled)
        XCTAssertFalse(reloaded.isMenuBarIconVisible)
        XCTAssertFalse(reloaded.isMenuBarWordCountVisible)
        XCTAssertEqual(reloaded.mirrorPreference, .alwaysMirror)
        XCTAssertTrue(reloaded.isMultiLineEnabled)
        XCTAssertFalse(reloaded.suggestWithinWords)
        XCTAssertFalse(reloaded.showFollowingWords)
        XCTAssertEqual(reloaded.suppressedTriggerPrefixes, ["@", "#"])
        XCTAssertFalse(reloaded.isEmojiPickerEnabled)
        XCTAssertFalse(reloaded.isMacroExpansionEnabled)
        XCTAssertEqual(reloaded.preferredEmojiSkinTone, .mediumDark)
        XCTAssertEqual(reloaded.preferredEmojiGender, .female)
        XCTAssertFalse(reloaded.autoAcceptTrailingPunctuation)
        XCTAssertFalse(reloaded.fadeInSuggestions)
        XCTAssertEqual(reloaded.fadeInDurationSeconds, SuggestionSettingsStore.maximumFadeInDuration, accuracy: 0.0001)
        XCTAssertEqual(reloaded.acceptanceGranularity, .phrase)
        XCTAssertTrue(reloaded.suggestInIntegratedTerminals)
        XCTAssertTrue(reloaded.suggestInGhostty)
        XCTAssertFalse(reloaded.showIndicator)
        XCTAssertFalse(reloaded.showAcceptanceHint)
        XCTAssertEqual(reloaded.userName, "Ada")
        XCTAssertEqual(reloaded.extendedContext, "Glossary: cotabby means tea whisk")
        XCTAssertEqual(reloaded.ghostTextOpacity, 0.5)
        XCTAssertEqual(reloaded.ghostTextSizeMultiplier, 0.8)
        XCTAssertEqual(reloaded.customSuggestionTextColorHex, "A1B2C3")
        XCTAssertTrue(reloaded.isPowerBasedModelSwitchingEnabled)
        XCTAssertEqual(reloaded.batteryEngine, .appleIntelligence)
        XCTAssertEqual(reloaded.batteryModelFilename, "small.gguf")
        XCTAssertEqual(reloaded.batteryEndpointModelName, "small-endpoint")
        XCTAssertEqual(reloaded.pluggedInEngine, .llamaOpenSource)
        XCTAssertEqual(reloaded.pluggedInModelFilename, "big.gguf")
        XCTAssertEqual(reloaded.pluggedInEndpointModelName, "big-endpoint")
    }

    // MARK: - Kept spellings

    func test_keptSpellingsAreSavedWithoutRestartingSuggestions() {
        let model = makeModel()
        var published = 0
        let subscription = model.snapshotPublisher.dropFirst().sink { _ in published += 1 }
        defer { subscription.cancel() }

        model.keepSpelling("cottaby")
        model.keepSpelling("nmae")
        model.keepSpelling("Cottaby")
        XCTAssertEqual(model.keptSpellings, ["nmae", "Cottaby"])
        XCTAssertEqual(makeModel().keptSpellings, ["nmae", "Cottaby"])

        model.removeKeptSpelling("nmae")
        XCTAssertEqual(makeModel().keptSpellings, ["Cottaby"])
        XCTAssertEqual(published, 0, "a snapshot change cancels the suggestion for the word being typed")
    }

    // MARK: - Reset to defaults

    func test_resetToDefaults_restoresEveryFieldToItsDefault() {
        // Seed the fields that have no facade setter (keybindings, debounce/poll, list-valued prefs)
        // straight through a store on the same suite, so the model loads them non-default and the
        // assertions below would catch a missing line in `resetToDefaults`'s fan-out for any of them.
        let seed = SuggestionSettingsStore(userDefaults: defaults)
        seed.saveAcceptanceKey(SuggestionShortcutBindingSettings(keyCode: 36, modifiers: [], label: "Return"))
        seed.saveFullAcceptance(.key(SuggestionShortcutBindingSettings(keyCode: 49, modifiers: [], label: "Space")))
        seed.saveGlobalToggleKey(SuggestionShortcutBindingSettings(keyCode: 47, modifiers: [], label: "."))
        seed.saveDebounceMilliseconds(15)
        seed.saveFocusPollIntervalMilliseconds(30)
        seed.saveResponseLanguages(["French"])
        seed.saveCustomRules(["Be terse"])
        seed.saveEnabledSpellingDictionaryCodes([])
        seed.saveDisabledAppRules(
            [DisabledApplicationRule(bundleIdentifier: "com.example.app", displayName: "Example")]
        )

        let model = makeModel()

        // Dirty every field reachable through a setter with a genuine non-default value.
        model.setGloballyEnabled(false)
        model.selectEngine(.appleIntelligence)
        model.setOpenAICompatibleBaseURL("https://models.example.com/v1")
        model.setOpenAICompatibleModelName("endpoint-model")
        model.setOpenAICompatibleAPIMode(.completions)
        model.selectWordCountPreset(.fourToSeven)
        model.setUsingCustomWordCountRange(true)
        model.setCustomWordCountRange(low: 3, high: 9)
        model.setClipboardContextEnabled(true)
        model.setSurfaceContextEnabled(false)
        model.setFastModeEnabled(true)
        model.setSuppressCompletionsOnTypo(false)
        model.setOfferTypoCorrections(false)
        model.setAutomaticallyFixTypos(true)
        model.keepSpelling("cottaby")
        model.setPerformanceTrackingEnabled(true)
        model.setLowPowerModeAutoDisableEnabled(true)
        model.setMenuBarWordCountVisible(false)
        model.setMirrorPreference(.alwaysMirror)
        model.setMultiLineEnabled(true)
        model.setSuggestWithinWords(false)
        model.setShowFollowingWords(false)
        model.setSuppressedTriggerPrefixes(["#", "/"])
        model.setEmojiPickerEnabled(false)
        model.setMacroExpansionEnabled(false)
        model.setPreferredEmojiSkinTone(.mediumDark)
        model.setPreferredEmojiGender(.female)
        model.setAutoAcceptTrailingPunctuation(false)
        model.setAddSpaceAfterAccept(true)
        model.setStreamSuggestionsWhileGenerating(true)
        model.setPredictAheadWhileTyping(false)
        model.setAcceptanceGranularity(.phrase)
        model.setSuggestInIntegratedTerminals(true)
        model.setSuggestInGhostty(true)
        model.setShowIndicator(false)
        model.setShowAcceptanceHint(false)
        model.setUserName("Ada")
        model.setExtendedContext("Glossary: cotabby means tea whisk")
        model.setGhostTextOpacity(SuggestionSettingsStore.minimumGhostTextOpacity)
        model.setGhostTextSizeMultiplier(SuggestionSettingsStore.maximumGhostTextSizeMultiplier)
        model.setCustomSuggestionTextColorHex("#a1b2c3")
        model.setPowerBasedModelSwitchingEnabled(true)
        model.setPowerProfileEngine(.appleIntelligence, for: .battery)
        model.setPowerProfileModelFilename("small.gguf", for: .battery)
        model.setPowerProfileEndpointModelName("small-endpoint", for: .battery)
        model.setPowerProfileEngine(.appleIntelligence, for: .pluggedIn)
        model.setPowerProfileModelFilename("big.gguf", for: .pluggedIn)
        model.setPowerProfileEndpointModelName("big-endpoint", for: .pluggedIn)

        model.resetToDefaults()

        // A model freshly loaded on a clean suite IS the default state; compare field-for-field so a
        // dropped assignment in `resetToDefaults` (or a missed store key) fails here.
        let pristine = SuggestionSettingsModel(configuration: .standard, userDefaults: IsolatedUserDefaults.make())

        XCTAssertEqual(model.isGloballyEnabled, pristine.isGloballyEnabled)
        XCTAssertEqual(model.selectedEngine, pristine.selectedEngine)
        XCTAssertEqual(model.openAICompatibleBaseURL, pristine.openAICompatibleBaseURL)
        XCTAssertEqual(model.openAICompatibleModelName, pristine.openAICompatibleModelName)
        XCTAssertEqual(model.openAICompatibleAPIMode, pristine.openAICompatibleAPIMode)
        XCTAssertEqual(model.selectedWordCountPreset, pristine.selectedWordCountPreset)
        XCTAssertEqual(model.isUsingCustomWordCountRange, pristine.isUsingCustomWordCountRange)
        XCTAssertEqual(model.customWordCountLowWords, pristine.customWordCountLowWords)
        XCTAssertEqual(model.customWordCountHighWords, pristine.customWordCountHighWords)
        XCTAssertEqual(model.isClipboardContextEnabled, pristine.isClipboardContextEnabled)
        XCTAssertEqual(model.isSurfaceContextEnabled, pristine.isSurfaceContextEnabled)
        XCTAssertEqual(model.isFastModeEnabled, pristine.isFastModeEnabled)
        XCTAssertEqual(model.suppressCompletionsOnTypo, pristine.suppressCompletionsOnTypo)
        XCTAssertEqual(model.offerTypoCorrections, pristine.offerTypoCorrections)
        XCTAssertEqual(model.automaticallyFixTypos, pristine.automaticallyFixTypos)
        XCTAssertEqual(model.keptSpellings, pristine.keptSpellings)
        XCTAssertEqual(model.isPerformanceTrackingEnabled, pristine.isPerformanceTrackingEnabled)
        XCTAssertEqual(model.isLowPowerModeAutoDisableEnabled, pristine.isLowPowerModeAutoDisableEnabled)
        XCTAssertEqual(model.isMenuBarWordCountVisible, pristine.isMenuBarWordCountVisible)
        XCTAssertEqual(model.mirrorPreference, pristine.mirrorPreference)
        XCTAssertEqual(model.isMultiLineEnabled, pristine.isMultiLineEnabled)
        XCTAssertEqual(model.suggestWithinWords, pristine.suggestWithinWords)
        XCTAssertEqual(model.showFollowingWords, pristine.showFollowingWords)
        XCTAssertEqual(model.suppressedTriggerPrefixes, pristine.suppressedTriggerPrefixes)
        XCTAssertEqual(model.isEmojiPickerEnabled, pristine.isEmojiPickerEnabled)
        XCTAssertEqual(model.isMacroExpansionEnabled, pristine.isMacroExpansionEnabled)
        XCTAssertEqual(model.preferredEmojiSkinTone, pristine.preferredEmojiSkinTone)
        XCTAssertEqual(model.preferredEmojiGender, pristine.preferredEmojiGender)
        XCTAssertEqual(model.autoAcceptTrailingPunctuation, pristine.autoAcceptTrailingPunctuation)
        XCTAssertEqual(model.addSpaceAfterAccept, pristine.addSpaceAfterAccept)
        XCTAssertEqual(model.streamSuggestionsWhileGenerating, pristine.streamSuggestionsWhileGenerating)
        XCTAssertEqual(model.predictAheadWhileTyping, pristine.predictAheadWhileTyping)
        XCTAssertEqual(model.acceptanceGranularity, pristine.acceptanceGranularity)
        XCTAssertEqual(model.suggestInIntegratedTerminals, pristine.suggestInIntegratedTerminals)
        XCTAssertEqual(model.suggestInGhostty, pristine.suggestInGhostty)
        XCTAssertEqual(model.showIndicator, pristine.showIndicator)
        XCTAssertEqual(model.showAcceptanceHint, pristine.showAcceptanceHint)
        XCTAssertEqual(model.userName, pristine.userName)
        XCTAssertEqual(model.extendedContext, pristine.extendedContext)
        XCTAssertEqual(model.ghostTextOpacity, pristine.ghostTextOpacity)
        XCTAssertEqual(model.ghostTextSizeMultiplier, pristine.ghostTextSizeMultiplier)
        XCTAssertEqual(model.customSuggestionTextColorHex, pristine.customSuggestionTextColorHex)
        XCTAssertEqual(model.isPowerBasedModelSwitchingEnabled, pristine.isPowerBasedModelSwitchingEnabled)
        XCTAssertEqual(model.batteryEngine, pristine.batteryEngine)
        XCTAssertEqual(model.batteryModelFilename, pristine.batteryModelFilename)
        XCTAssertEqual(model.batteryEndpointModelName, pristine.batteryEndpointModelName)
        XCTAssertEqual(model.pluggedInEngine, pristine.pluggedInEngine)
        XCTAssertEqual(model.pluggedInModelFilename, pristine.pluggedInModelFilename)
        XCTAssertEqual(model.pluggedInEndpointModelName, pristine.pluggedInEndpointModelName)
        // Seeded (no-setter) fields:
        XCTAssertEqual(model.acceptanceKeyCode, pristine.acceptanceKeyCode)
        XCTAssertEqual(model.acceptanceKeyLabel, pristine.acceptanceKeyLabel)
        XCTAssertEqual(model.fullAcceptanceKeyCode, pristine.fullAcceptanceKeyCode)
        XCTAssertEqual(model.fullAcceptanceKeyLabel, pristine.fullAcceptanceKeyLabel)
        XCTAssertEqual(model.globalToggleKeyCode, pristine.globalToggleKeyCode)
        XCTAssertEqual(model.globalToggleKeyLabel, pristine.globalToggleKeyLabel)
        XCTAssertEqual(model.debounceMilliseconds, pristine.debounceMilliseconds)
        XCTAssertEqual(model.focusPollIntervalMilliseconds, pristine.focusPollIntervalMilliseconds)
        XCTAssertEqual(model.responseLanguages, pristine.responseLanguages)
        XCTAssertEqual(model.customRules, pristine.customRules)
        XCTAssertEqual(model.enabledSpellingDictionaryCodes, pristine.enabledSpellingDictionaryCodes)
        XCTAssertEqual(model.disabledAppRules, pristine.disabledAppRules)

        // Durable: a fresh model on the same suite reads the defaults the reset persisted.
        let reloaded = makeModel()
        XCTAssertEqual(reloaded.isGloballyEnabled, pristine.isGloballyEnabled)
        XCTAssertEqual(reloaded.userName, pristine.userName)
        XCTAssertEqual(reloaded.mirrorPreference, pristine.mirrorPreference)
        XCTAssertEqual(reloaded.acceptanceKeyCode, pristine.acceptanceKeyCode)
        XCTAssertTrue(reloaded.disabledAppRules.isEmpty)
    }

    // MARK: - Power profiles

    /// The search for Ghostty's cursor takes pictures of the terminal, so every way to turn suggestions off
    /// there has to stop it.
    func test_suggestsInGhosttyOnlyWithItsOwnSwitchOn() {
        let model = makeModel()
        let ghostty = TerminalAppDetector.ghosttyBundleIdentifier
        XCTAssertTrue(model.suggests(inApplication: "com.example.Editor"))
        XCTAssertFalse(model.suggests(inApplication: ghostty), "Off until the user turns it on")

        model.setSuggestInGhostty(true)
        XCTAssertTrue(model.suggests(inApplication: ghostty))

        model.disableApplication(bundleIdentifier: ghostty, displayName: "Ghostty")
        XCTAssertFalse(model.suggests(inApplication: ghostty))
    }

    func test_looksForGhosttyCursorOnlyWhileSuggestionsRunThere() {
        let ghostty = "com.mitchellh.ghostty"
        let model = makeModel()
        XCTAssertFalse(model.looksForGhosttyCursor(isLowPowerModeEnabled: false), "off by default")
        model.setSuggestInGhostty(true)
        XCTAssertTrue(model.looksForGhosttyCursor(isLowPowerModeEnabled: false))

        model.setGloballyEnabled(false)
        XCTAssertFalse(model.looksForGhosttyCursor(isLowPowerModeEnabled: false), "off")
        model.setGloballyEnabled(true)
        model.pauseSuggestions(for: .oneHour)
        XCTAssertFalse(model.looksForGhosttyCursor(isLowPowerModeEnabled: false), "paused")
        model.clearPause()
        model.disableApplication(bundleIdentifier: ghostty, displayName: "Ghostty")
        XCTAssertFalse(model.looksForGhosttyCursor(isLowPowerModeEnabled: false), "off in Ghostty")
        XCTAssertFalse(model.isTurnedOff(forBundleIdentifier: "com.apple.TextEdit"))
        XCTAssertFalse(model.isTurnedOff(forBundleIdentifier: nil))
        model.removeDisabledApplication(bundleIdentifier: ghostty)
        XCTAssertTrue(model.looksForGhosttyCursor(isLowPowerModeEnabled: false))

        model.setLowPowerModeAutoDisableEnabled(true)
        XCTAssertFalse(model.looksForGhosttyCursor(isLowPowerModeEnabled: true), "Low Power Mode")
    }

    func test_powerProfiles_mapEngineAndFilenameIntoProfileValues() {
        let model = makeModel()
        model.setPowerProfileEngine(.appleIntelligence, for: .battery)
        model.setPowerProfileEngine(.llamaOpenSource, for: .pluggedIn)
        model.setPowerProfileModelFilename("qwen.gguf", for: .pluggedIn)

        XCTAssertEqual(model.powerProfile(for: .battery), .appleIntelligence)
        XCTAssertEqual(model.powerProfile(for: .pluggedIn), .llama(filename: "qwen.gguf"))
    }

    func test_setPowerProfiles_applyEngineAndLlamaFilename() {
        let model = makeModel()

        model.setPowerProfile(.llama(filename: "tiny.gguf"), for: .battery)
        XCTAssertEqual(model.batteryEngine, .llamaOpenSource)
        XCTAssertEqual(model.batteryModelFilename, "tiny.gguf")

        // Switching to Apple Intelligence keeps the stored llama filename so flipping back does
        // not lose the previous model choice.
        model.setPowerProfile(.llama(filename: "large.gguf"), for: .pluggedIn)
        model.setPowerProfile(.appleIntelligence, for: .pluggedIn)
        XCTAssertEqual(model.pluggedInEngine, .appleIntelligence)
        XCTAssertEqual(model.pluggedInModelFilename, "large.gguf")
    }

    func test_endpointPowerProfileAndCredentialReset() throws {
        let credentials = InMemoryOpenAICompatibleCredentialStore(legacyAPIKey: "secret")
        let model = makeModel(credentials: credentials)
        model.selectEngine(.openAICompatible)
        model.restoreOpenAICompatibleOriginApproval()

        model.setPowerProfile(.openAICompatible(modelName: "gemma4:12b-mlx"), for: .battery)
        XCTAssertEqual(model.powerProfile(for: .battery), .openAICompatible(modelName: "gemma4:12b-mlx"))
        XCTAssertEqual(try model.openAICompatibleAPIKey(), "secret")
        XCTAssertEqual(try credentials.readAPIKey(for: .ollama)?.origin, "http://127.0.0.1:11434")

        model.resetToDefaults()

        XCTAssertNil(try credentials.readAPIKey(for: .ollama))
    }

    func test_legacyAPIKey_movesToTheProviderOfTheSavedAddressOnce() throws {
        defaults.set("https://api.openai.com/v1", forKey: "cotabbyOpenAICompatibleBaseURL")
        let credentials = InMemoryOpenAICompatibleCredentialStore(legacyAPIKey: "sk-old")
        let model = SuggestionSettingsModel(
            configuration: .standard,
            userDefaults: defaults,
            endpointCredentialStore: credentials
        )

        XCTAssertEqual(model.openAICompatibleProvider, .openAI, "Derived from the saved address")
        model.migrateLegacyEndpointAPIKey()

        XCTAssertEqual(try credentials.readAPIKey(for: .openAI), openAIKey("sk-old"))
        XCTAssertNil(try credentials.readLegacyAPIKey())
        XCTAssertNil(try credentials.readAPIKey(for: .ollama), "No other provider receives the key")

        model.migrateLegacyEndpointAPIKey()
        XCTAssertEqual(try credentials.readAPIKey(for: .openAI), openAIKey("sk-old"), "Running again changes nothing")
    }

    func test_legacyAPIKey_neverReplacesAProvidersOwnKey() throws {
        let credentials = InMemoryOpenAICompatibleCredentialStore(legacyAPIKey: "old")
        try credentials.saveAPIKey(.init(origin: "http://127.0.0.1:11434", key: "current"), for: .ollama)
        let model = SuggestionSettingsModel(
            configuration: .standard,
            userDefaults: defaults,
            endpointCredentialStore: credentials
        )

        model.migrateLegacyEndpointAPIKey()

        XCTAssertEqual(try credentials.readAPIKey(for: .ollama)?.key, "current")
        XCTAssertNil(try credentials.readLegacyAPIKey())
    }

    func test_extraParameters_areValidatedAndOnlySentToTheirProvider() throws {
        let model = SuggestionSettingsModel(
            configuration: .standard,
            userDefaults: defaults,
            endpointCredentialStore: InMemoryOpenAICompatibleCredentialStore()
        )
        try model.approveOpenAICompatibleEndpoint(baseURLString: "https://api.deepseek.com/v1", provider: .deepSeek)

        try model.setOpenAICompatibleExtraParameters(#"{"thinking": {"type": "disabled"}}"#, for: owner(.deepSeek))
        XCTAssertEqual(try model.openAICompatibleConfiguration.extraParameters.fieldNames, ["thinking"])

        XCTAssertThrowsError(try model.setOpenAICompatibleExtraParameters(#"{"stream": false}"#, for: owner(.deepSeek)))
        XCTAssertEqual(
            try model.openAICompatibleConfiguration.extraParameters.fieldNames,
            ["thinking"],
            "Invalid text changes nothing"
        )

        try model.approveOpenAICompatibleEndpoint(baseURLString: "https://api.openai.com/v1", provider: .openAI)
        XCTAssertTrue(try model.openAICompatibleConfiguration.extraParameters.isEmpty, "DeepSeek's fields stay with DeepSeek")

        let reloaded = SuggestionSettingsModel(
            configuration: .standard,
            userDefaults: defaults,
            endpointCredentialStore: InMemoryOpenAICompatibleCredentialStore()
        )
        XCTAssertEqual(reloaded.openAICompatibleExtraParameters(for: owner(.deepSeek)), #"{"thinking": {"type": "disabled"}}"#)

        try model.setOpenAICompatibleExtraParameters("  ", for: owner(.deepSeek))
        XCTAssertEqual(model.openAICompatibleExtraParameters(for: owner(.deepSeek)), "")
    }

    func test_extraParameters_signalOnlyChangesToTheConnectedProvider() throws {
        let model = SuggestionSettingsModel(
            configuration: .standard,
            userDefaults: defaults,
            endpointCredentialStore: InMemoryOpenAICompatibleCredentialStore()
        )
        try model.approveOpenAICompatibleEndpoint(baseURLString: "https://api.deepseek.com/v1", provider: .deepSeek)
        var changes = 0
        let subscription = model.connectedExtraParametersChanges.sink { changes += 1 }
        defer { subscription.cancel() }

        try model.setOpenAICompatibleExtraParameters(#"{"top_k": 1}"#, for: owner(.openAI))
        XCTAssertEqual(changes, 0, "Another provider's fields are not part of the connected server's requests")

        try model.setOpenAICompatibleExtraParameters(#"{"top_k": 1}"#, for: owner(.deepSeek))
        XCTAssertEqual(changes, 1)
    }

    func test_extraParameters_reformattingIsNotAChangeButADifferentValueIs() throws {
        let model = SuggestionSettingsModel(
            configuration: .standard,
            userDefaults: defaults,
            endpointCredentialStore: InMemoryOpenAICompatibleCredentialStore()
        )
        try model.approveOpenAICompatibleEndpoint(baseURLString: "https://api.deepseek.com/v1", provider: .deepSeek)
        try model.setOpenAICompatibleExtraParameters(#"{"a": 1, "b": {"c": 2, "d": 3}}"#, for: owner(.deepSeek))
        var changes = 0
        let subscription = model.connectedExtraParametersChanges.sink { changes += 1 }
        defer { subscription.cancel() }

        let reformatted = "{\n  \"b\": {\"d\":3, \"c\":2},\n  \"a\": 1\n}"
        try model.setOpenAICompatibleExtraParameters(reformatted, for: owner(.deepSeek))
        XCTAssertEqual(changes, 0, "The same request is sent, so health still describes it")
        XCTAssertEqual(model.openAICompatibleExtraParameters(for: owner(.deepSeek)), reformatted, "The user's layout is kept")

        try model.setOpenAICompatibleExtraParameters(#"{"a": true, "b": {"c": 2, "d": 3}}"#, for: owner(.deepSeek))
        XCTAssertEqual(changes, 1, "true is not 1")
    }

    func test_extraParameters_neverFollowTheProviderToAnotherServer() throws {
        let model = SuggestionSettingsModel(
            configuration: .standard,
            userDefaults: defaults,
            endpointCredentialStore: InMemoryOpenAICompatibleCredentialStore()
        )
        let secret = #"{"token": "secret"}"#
        // DeepSeek stands for any known provider whose address the user overrode.
        for provider in [OpenAICompatibleProvider.custom, .deepSeek] {
            let first = "https://first.example.com/v1"
            try model.approveOpenAICompatibleEndpoint(baseURLString: first, provider: provider)
            try model.setOpenAICompatibleExtraParameters(secret, for: owner(provider, first))
            XCTAssertEqual(try model.openAICompatibleConfiguration.extraParameters.fieldNames, ["token"])

            let second = "https://second.example.com/v1"
            try model.approveOpenAICompatibleEndpoint(baseURLString: second, provider: provider)
            XCTAssertTrue(try model.openAICompatibleConfiguration.extraParameters.isEmpty, provider.rawValue)
            XCTAssertEqual(model.openAICompatibleExtraParameters(for: owner(provider, second)), "")

            try model.approveOpenAICompatibleEndpoint(baseURLString: "https://first.example.com/other", provider: provider)
            XCTAssertEqual(
                try model.openAICompatibleConfiguration.extraParameters.fieldNames, ["token"], "The first server keeps its own"
            )
        }

        XCTAssertThrowsError(try model.setOpenAICompatibleExtraParameters(secret, for: owner(.custom, "not a server"))) {
            XCTAssertEqual($0 as? OpenAICompatibleEndpointError, .invalidBaseURL)
        }
    }

    func test_extraParameters_savedForAProviderAloneAreDropped() throws {
        defaults.set("custom", forKey: "cotabbyOpenAICompatibleProvider")
        defaults.set("https://first.example.com/v1", forKey: "cotabbyOpenAICompatibleBaseURL")
        let key = try XCTUnwrap(
            OpenAICompatibleExtraParameters.storageKey(for: owner(.custom, "https://second.example.com/v1"))
        )
        defaults.set(["custom": #"{"token": "secret"}"#, key: #"{"top_k": 1}"#],
                     forKey: "cotabbyOpenAICompatibleExtraParameters")

        let model = SuggestionSettingsModel(
            configuration: .standard,
            userDefaults: defaults,
            endpointCredentialStore: InMemoryOpenAICompatibleCredentialStore()
        )
        XCTAssertTrue(
            try model.openAICompatibleConfiguration.extraParameters.isEmpty, "Nothing says which server it was for"
        )
        XCTAssertEqual(model.endpointExtraParametersByServer, [key: #"{"top_k": 1}"#])
    }

    /// A server for extra parameters: `baseURL`, or the provider's own address.
    private func owner(_ provider: OpenAICompatibleProvider, _ baseURL: String? = nil) -> OpenAICompatibleAPIKeyOwner {
        SuggestionSettingsModel.apiKeyOwner(
            provider: provider,
            baseURLString: baseURL ?? provider.profile.defaultBaseURL ?? ""
        )
    }

    func test_extraParameters_editedOutsideSettingsAreDroppedWhenInvalid() {
        let deepSeek = OpenAICompatibleExtraParameters.storageKey(for: owner(.deepSeek)) ?? ""
        let ollama = OpenAICompatibleExtraParameters.storageKey(for: owner(.ollama)) ?? ""
        defaults.set([deepSeek: #"{"model": "other"}"#, ollama: #"{"keep_alive": -1}"#],
                     forKey: "cotabbyOpenAICompatibleExtraParameters")
        let model = SuggestionSettingsModel(
            configuration: .standard,
            userDefaults: defaults,
            endpointCredentialStore: InMemoryOpenAICompatibleCredentialStore()
        )
        XCTAssertEqual(model.openAICompatibleExtraParameters(for: owner(.deepSeek)), "", "A reserved field is never loaded")
        XCTAssertEqual(model.openAICompatibleExtraParameters(for: owner(.ollama)), #"{"keep_alive": -1}"#)
    }

    func test_connect_switchesProviderWithTheAddressAndKeepsKeysApart() throws {
        let credentials = InMemoryOpenAICompatibleCredentialStore()
        let model = SuggestionSettingsModel(
            configuration: .standard,
            userDefaults: defaults,
            endpointCredentialStore: credentials
        )
        XCTAssertEqual(model.openAICompatibleProvider, .ollama, "The default address is Ollama's")
        try model.saveOpenAICompatibleAPIKey("local-key", for: .init(provider: .ollama, origin: "http://127.0.0.1:11434"))

        try model.approveOpenAICompatibleEndpoint(baseURLString: "https://openrouter.ai/api/v1", provider: .openRouter)
        XCTAssertEqual(model.openAICompatibleProvider, .openRouter)
        XCTAssertEqual(defaults.string(forKey: "cotabbyOpenAICompatibleProvider"), "openRouter")
        XCTAssertNil(try model.openAICompatibleAPIKey(), "Ollama's key is not OpenRouter's")

        try model.saveOpenAICompatibleAPIKey("router-key", for: .init(provider: .openRouter, origin: "https://openrouter.ai:443"))
        try model.approveOpenAICompatibleEndpoint(baseURLString: OpenAICompatibleEndpointConfiguration.defaultBaseURLString)
        XCTAssertEqual(model.openAICompatibleProvider, .ollama, "Detected from the address when none is given")
        XCTAssertEqual(try model.openAICompatibleAPIKey(), "local-key")
        XCTAssertEqual(try model.savedOpenAICompatibleAPIKey(for: .openRouter)?.key, "router-key")
    }

    // MARK: - An API key only reaches its own provider's server

    func test_connect_switchingProvidersNeitherSendsNorSavesThePreviousProvidersKey() throws {
        let credentials = InMemoryOpenAICompatibleCredentialStore()
        try credentials.saveAPIKey(openAIKey("openai-key"), for: .openAI)
        try credentials.saveAPIKey(.init(origin: "https://openrouter.ai:443", key: "router-key"), for: .openRouter)
        let model = makeModel(credentials: credentials)
        try model.approveOpenAICompatibleEndpoint(baseURLString: "https://api.openai.com/v1")

        // The field shows OpenAI's key, then the address changes and the user types no key.
        var drafts = OpenAICompatibleAPIKeyDrafts()
        drafts.setSavedKey(try model.savedOpenAICompatibleAPIKey(for: .openAI), for: .openAI)
        let connection = try model.connectOpenAICompatibleEndpoint(
            baseURLString: "https://openrouter.ai/api/v1",
            provider: .openRouter,
            typedAPIKey: drafts.typedKey(for: .init(provider: .openRouter, origin: "https://openrouter.ai:443"))
        )

        XCTAssertEqual(connection.apiKey, "router-key")
        XCTAssertEqual(try credentials.readAPIKey(for: .openRouter)?.key, "router-key", "Not overwritten")

        let keyless = try model.connectOpenAICompatibleEndpoint(
            baseURLString: "https://models.example.com/v1",
            provider: .custom,
            typedAPIKey: drafts.typedKey(for: .init(provider: .custom, origin: "https://models.example.com:443"))
        )
        XCTAssertNil(keyless.apiKey)
        XCTAssertNil(try credentials.readAPIKey(for: .custom))
    }

    func test_connect_savesAndSendsAKeyTypedForTheNewProvider() throws {
        let credentials = InMemoryOpenAICompatibleCredentialStore()
        try credentials.saveAPIKey(openAIKey("openai-key"), for: .openAI)
        let model = makeModel(credentials: credentials)

        let typed = try model.connectOpenAICompatibleEndpoint(
            baseURLString: "https://api.groq.com/openai/v1", provider: .groq, typedAPIKey: "groq-key"
        )
        XCTAssertEqual(typed.apiKey, "groq-key")
        XCTAssertEqual(try model.openAICompatibleAPIKey(), "groq-key")
        XCTAssertEqual(try credentials.readAPIKey(for: .openAI), openAIKey("openai-key"))

        let cleared = try model.connectOpenAICompatibleEndpoint(
            baseURLString: "https://api.groq.com/openai/v1", provider: .groq, typedAPIKey: ""
        )
        XCTAssertNil(cleared.apiKey, "Emptying the field removes the key")
    }

    func test_providerRewrittenInDefaults_doesNotUnlockAnotherProvidersKey() throws {
        let credentials = InMemoryOpenAICompatibleCredentialStore()
        try credentials.saveAPIKey(openAIKey("openai-key"), for: .openAI)
        let model = makeModel(credentials: credentials)
        try model.approveOpenAICompatibleEndpoint(baseURLString: "https://models.example.com/v1")
        XCTAssertNoThrow(try model.openAICompatibleAPIKey())

        defaults.set("openAI", forKey: "cotabbyOpenAICompatibleProvider")
        let relaunched = makeModel(credentials: credentials)
        relaunched.restoreOpenAICompatibleOriginApproval()

        XCTAssertThrowsError(try relaunched.openAICompatibleApprovedConfiguration)
        XCTAssertThrowsError(try relaunched.openAICompatibleAPIKey())
        XCTAssertTrue(relaunched.openAICompatibleServerNeedsApproval, "Settings asks for Connect")
    }

    func test_upgrade_fromAnOriginOnlyApprovalKeepsWorkingUnlessTheProviderDisagrees() throws {
        defaults.set("https://api.openai.com/v1", forKey: "cotabbyOpenAICompatibleBaseURL")
        let credentials = InMemoryOpenAICompatibleCredentialStore(
            legacyAPIKey: "openai-key", approvedOriginRecord: "https://api.openai.com:443"
        )
        let model = makeModel(credentials: credentials)
        model.restoreOpenAICompatibleOriginApproval()
        XCTAssertEqual(try model.openAICompatibleAPIKey(), "openai-key", "No Connect needed after the update")
        XCTAssertEqual(try credentials.readApprovedOriginRecord(), "https://api.openai.com:443 openAI")

        defaults.set("https://models.example.com/v1", forKey: "cotabbyOpenAICompatibleBaseURL")
        defaults.set("openAI", forKey: "cotabbyOpenAICompatibleProvider")
        let tampered = InMemoryOpenAICompatibleCredentialStore(approvedOriginRecord: "https://models.example.com:443")
        try tampered.saveAPIKey(openAIKey("openai-key"), for: .openAI)
        let refused = makeModel(credentials: tampered)
        refused.restoreOpenAICompatibleOriginApproval()
        XCTAssertThrowsError(try refused.openAICompatibleAPIKey())
    }

    func test_connect_persistsAnExplicitProviderTheAddressWouldNotDetect() throws {
        let credentials = InMemoryOpenAICompatibleCredentialStore()
        let model = makeModel(credentials: credentials)
        XCTAssertEqual(model.openAICompatibleProvider, .ollama)
        try model.approveOpenAICompatibleEndpoint(baseURLString: "http://192.168.1.20:11434/v1", provider: .ollama)

        let relaunched = makeModel(credentials: credentials)
        relaunched.restoreOpenAICompatibleOriginApproval()
        XCTAssertNoThrow(try relaunched.openAICompatibleApprovedConfiguration)
    }

    func test_legacyAPIKey_retryAfterAFailureStillGoesToItsOriginalProvider() throws {
        defaults.set("https://api.openai.com/v1", forKey: "cotabbyOpenAICompatibleBaseURL")
        let credentials = TestLifetime.retain(FlakyCredentialStore(legacyAPIKey: "openai-key"))
        let model = SuggestionSettingsModel(configuration: .standard, userDefaults: defaults, endpointCredentialStore: credentials)
        model.selectEngine(.openAICompatible)
        credentials.failing = [.readLegacy, .saveKey]
        model.restoreOpenAICompatibleOriginApproval()
        XCTAssertNil(try credentials.readAPIKey(for: .openAI))
        try model.approveOpenAICompatibleEndpoint(baseURLString: "http://127.0.0.1:1234/v1")

        credentials.failing = []
        let relaunched = SuggestionSettingsModel(
            configuration: .standard, userDefaults: defaults, endpointCredentialStore: credentials
        )
        relaunched.restoreOpenAICompatibleOriginApproval()

        XCTAssertNil(try credentials.readAPIKey(for: .lmStudio), "The new provider must not adopt the old key")
        XCTAssertNil(try relaunched.openAICompatibleAPIKey())
        XCTAssertEqual(try credentials.readAPIKey(for: .openAI), openAIKey("openai-key"))
        XCTAssertNil(try credentials.readLegacyAPIKey())
        XCTAssertNil(try credentials.readLegacyAPIKeyOwnerRecord(), "Nothing left to remember")
    }

    func test_legacyAPIKey_retryNeverHandsOneCustomServersKeyToAnother() throws {
        defaults.set("https://first.example.com/v1", forKey: "cotabbyOpenAICompatibleBaseURL")
        let credentials = TestLifetime.retain(FlakyCredentialStore(legacyAPIKey: "first-key"))
        let model = SuggestionSettingsModel(configuration: .standard, userDefaults: defaults, endpointCredentialStore: credentials)
        model.selectEngine(.openAICompatible)
        credentials.failing = [.readLegacy, .saveKey]
        model.restoreOpenAICompatibleOriginApproval()
        try model.approveOpenAICompatibleEndpoint(baseURLString: "https://second.example.com/v1")

        credentials.failing = []
        let relaunched = SuggestionSettingsModel(
            configuration: .standard, userDefaults: defaults, endpointCredentialStore: credentials
        )
        relaunched.restoreOpenAICompatibleOriginApproval()
        XCTAssertNil(try relaunched.openAICompatibleAPIKey())
        XCTAssertEqual(try credentials.readAPIKey(for: .custom), .init(origin: "https://first.example.com:443", key: "first-key"))
    }

    func test_legacyAPIKey_ownerIsNeverGuessedWhenTheApprovalCannotBeRead() throws {
        defaults.set("https://models.example.com/v1", forKey: "cotabbyOpenAICompatibleBaseURL")
        let credentials = TestLifetime.retain(
            FlakyCredentialStore(legacyAPIKey: "openai-key", approvedOriginRecord: "https://api.openai.com:443 openAI")
        )
        let model = makeModel(credentials: credentials)
        credentials.failing = [.readApproval]
        model.restoreOpenAICompatibleOriginApproval()

        XCTAssertThrowsError(try model.approveOpenAICompatibleEndpoint(baseURLString: "http://127.0.0.1:1234/v1"))
        XCTAssertEqual(model.openAICompatibleBaseURL, "https://models.example.com/v1", "Connect failed without switching")
        XCTAssertNil(try credentials.readLegacyAPIKeyOwnerRecord())

        // The Keychain is back before Connect: the real record names the owner, not the defaults.
        credentials.failing = []
        try model.approveOpenAICompatibleEndpoint(baseURLString: "http://127.0.0.1:1234/v1")
        XCTAssertEqual(try credentials.readLegacyAPIKeyOwnerRecord(), "https://api.openai.com:443 openAI")
    }

    func test_legacyAPIKey_withoutAKnownOwnerIsNeverUsed() throws {
        defaults.set("https://models.example.com/v1", forKey: "cotabbyOpenAICompatibleBaseURL")
        let credentials = InMemoryOpenAICompatibleCredentialStore(legacyAPIKey: "old", approvedOriginRecord: "none")
        let model = makeModel(credentials: credentials)
        model.restoreOpenAICompatibleOriginApproval()
        try model.approveOpenAICompatibleEndpoint(baseURLString: "https://models.example.com/v1")
        model.migrateLegacyEndpointAPIKey()
        XCTAssertNil(try model.openAICompatibleAPIKey())
    }

    func test_legacyAPIKey_firstLaunchRecordsTheOwnerBeforeTheSentinel() throws {
        defaults.set("https://api.openai.com/v1", forKey: "cotabbyOpenAICompatibleBaseURL")
        let credentials = TestLifetime.retain(FlakyCredentialStore(legacyAPIKey: "openai-key"))
        credentials.failing = [.saveOwner]
        makeModel(credentials: credentials).restoreOpenAICompatibleOriginApproval()
        XCTAssertNil(try credentials.readApprovedOriginRecord(), "Retried as a first launch")

        credentials.failing = []
        makeModel(credentials: credentials).restoreOpenAICompatibleOriginApproval()
        XCTAssertEqual(try credentials.readAPIKey(for: .openAI), openAIKey("openai-key"))
    }

    func test_restoreApproval_survivesAFailedFormatUpgradeButNotAFailedAdoption() throws {
        defaults.set("https://api.openai.com/v1", forKey: "cotabbyOpenAICompatibleBaseURL")
        let credentials = TestLifetime.retain(
            FlakyCredentialStore(legacyAPIKey: "openai-key", approvedOriginRecord: "https://api.openai.com:443")
        )
        credentials.failing = [.saveApproval]
        let upgraded = makeModel(credentials: credentials)
        upgraded.restoreOpenAICompatibleOriginApproval()
        XCTAssertEqual(try upgraded.openAICompatibleAPIKey(), "openai-key")

        credentials.failing = []
        makeModel(credentials: credentials).restoreOpenAICompatibleOriginApproval()
        XCTAssertEqual(try credentials.readApprovedOriginRecord(), "https://api.openai.com:443 openAI")

        let fresh = TestLifetime.retain(FlakyCredentialStore())
        fresh.failing = [.saveApproval]
        let adopting = makeModel(credentials: fresh)
        adopting.selectEngine(.openAICompatible)
        adopting.restoreOpenAICompatibleOriginApproval()
        XCTAssertEqual(adopting.openAICompatibleOriginApproval, .nothingApproved)
    }

    func test_connect_thatFailsLeavesThePreviousEndpointAndItsKeyInUse() throws {
        let first = "https://first.example.com/v1"
        let second = "https://second.example.com/v1"
        for (failure, typed) in [(FlakyCredentialStore.Step.readKey, nil), (.saveKey, "second-key"), (.saveApproval, "second-key")] {
            let credentials = TestLifetime.retain(FlakyCredentialStore())
            let model = makeModel(credentials: credentials)
            _ = try model.connectOpenAICompatibleEndpoint(baseURLString: first, provider: .custom, typedAPIKey: "first-key")

            let revision = model.endpointCredentialRevision
            credentials.failing = [failure]
            XCTAssertThrowsError(
                try model.connectOpenAICompatibleEndpoint(baseURLString: second, provider: .custom, typedAPIKey: typed),
                "\(failure)"
            )
            credentials.failing = []
            XCTAssertEqual(model.endpointCredentialRevision, revision, "Nothing changed for it: \(failure)")
            XCTAssertEqual(model.openAICompatibleBaseURL, first, "\(failure)")
            XCTAssertEqual(try model.openAICompatibleAPIKey(), "first-key", "\(failure)")
        }
    }

    func test_customServers_neverShareAKey() throws {
        let credentials = InMemoryOpenAICompatibleCredentialStore()
        let model = makeModel(credentials: credentials)
        func connect(_ url: String, typed: String? = nil) throws -> String? {
            try model.connectOpenAICompatibleEndpoint(baseURLString: url, provider: .custom, typedAPIKey: typed).apiKey
        }
        XCTAssertEqual(try connect("https://first.example.com/v1", typed: "first-key"), "first-key")
        XCTAssertNil(try connect("https://second.example.com/v1"))
        XCTAssertNil(try model.openAICompatibleAPIKey())

        try model.saveOpenAICompatibleAPIKey(nil, for: .init(provider: .custom, origin: "https://second.example.com:443"))
        XCTAssertEqual(try connect("https://FIRST.example.com/other/v1"), "first-key", "Its own server still has it")
        XCTAssertEqual(try connect("https://second.example.com/v1", typed: "second-key"), "second-key")
        XCTAssertNil(try connect("https://first.example.com/v1"))
    }

    func test_reset_attemptsEveryDeletionAndDisownsAnOldKeyItCannotDelete() throws {
        let credentials = TestLifetime.retain(FlakyCredentialStore(legacyAPIKey: "old"))
        try credentials.saveAPIKey(.init(origin: "http://127.0.0.1:11434", key: "local"), for: .ollama)
        try credentials.saveAPIKey(openAIKey("openai-key"), for: .openAI)
        let model = makeModel(credentials: credentials)
        credentials.undeletableProvider = .ollama
        credentials.failing = [.deleteLegacy]
        model.resetToDefaults()
        XCTAssertNotNil(try credentials.readAPIKey(for: .ollama))
        XCTAssertNil(try credentials.readAPIKey(for: .openAI), "One failure does not keep the others")

        credentials.failing = []
        credentials.undeletableProvider = nil
        model.resetToDefaults()
        XCTAssertNil(try credentials.readLegacyAPIKey())

        let stuck = TestLifetime.retain(FlakyCredentialStore(legacyAPIKey: "old"))
        stuck.failing = [.deleteLegacy]
        makeModel(credentials: stuck).resetToDefaults()
        stuck.failing = []
        makeModel(credentials: stuck).restoreOpenAICompatibleOriginApproval()
        XCTAssertNil(try stuck.readAPIKey(for: .ollama), "Reset keys never come back")
    }

    func test_clear_retiresAnOldKeyOfTheSameServerOnly() throws {
        defaults.set("https://api.openai.com/v1", forKey: "cotabbyOpenAICompatibleBaseURL")
        let credentials = TestLifetime.retain(
            FlakyCredentialStore(legacyAPIKey: "openai-key", approvedOriginRecord: "https://api.openai.com:443 openAI")
        )
        // Migration copies the key but cannot delete the original.
        credentials.failing = [.deleteLegacy]
        let model = makeModel(credentials: credentials)
        model.restoreOpenAICompatibleOriginApproval()
        XCTAssertEqual(try model.openAICompatibleAPIKey(), "openai-key")
        let openAI = OpenAICompatibleAPIKeyOwner(provider: .openAI, origin: "https://api.openai.com:443")

        XCTAssertThrowsError(try model.saveOpenAICompatibleAPIKey(nil, for: openAI))
        XCTAssertEqual(try model.openAICompatibleAPIKey(), "openai-key", "A Clear that fails has cleared nothing")

        credentials.failing = []
        try model.saveOpenAICompatibleAPIKey(nil, for: .init(provider: .groq, origin: "https://api.groq.com:443"))
        XCTAssertEqual(try credentials.readLegacyAPIKey(), "openai-key", "Another server's key stays")

        try model.saveOpenAICompatibleAPIKey(nil, for: openAI)
        let relaunched = makeModel(credentials: credentials)
        relaunched.restoreOpenAICompatibleOriginApproval()
        XCTAssertNil(try relaunched.openAICompatibleAPIKey(), "A cleared key does not come back")
    }

    func test_clear_isNotBlockedByAnotherServersUnreadableOldKey() throws {
        let groq = OpenAICompatibleAPIKeyOwner(provider: .groq, origin: "https://api.groq.com:443")
        // With the owner on record, and without: then the approval record names it.
        for ownerRecord in ["https://api.openai.com:443 openAI", nil] {
            let credentials = TestLifetime.retain(
                FlakyCredentialStore(legacyAPIKey: "openai-key", approvedOriginRecord: "https://api.openai.com:443 openAI")
            )
            if let ownerRecord { try credentials.saveLegacyAPIKeyOwnerRecord(ownerRecord) }
            try credentials.saveAPIKey(.init(origin: "https://api.groq.com:443", key: "groq-key"), for: .groq)
            let model = makeModel(credentials: credentials)
            credentials.failing = [.readLegacy]
            try model.saveOpenAICompatibleAPIKey(nil, for: groq)

            credentials.failing = []
            XCTAssertNil(try credentials.readAPIKey(for: .groq))
            XCTAssertEqual(try credentials.readLegacyAPIKey(), "openai-key", "Another server's key stays")
        }
    }

    func test_credentialRevision_changesOnlyWithTheApprovedServersKey() throws {
        let model = makeModel(credentials: InMemoryOpenAICompatibleCredentialStore())
        let first = OpenAICompatibleAPIKeyOwner(provider: .custom, origin: "https://first.example.com:443")
        let groq = OpenAICompatibleAPIKeyOwner(provider: .groq, origin: "https://api.groq.com:443")
        _ = try model.connectOpenAICompatibleEndpoint(
            baseURLString: "https://first.example.com/v1", provider: .custom, typedAPIKey: "first-key"
        )
        let connected = model.endpointCredentialRevision

        try model.saveOpenAICompatibleAPIKey("groq-key", for: groq)
        try model.saveOpenAICompatibleAPIKey(nil, for: groq)
        try model.saveOpenAICompatibleAPIKey(nil, for: .init(provider: .custom, origin: "https://second.example.com:443"))
        XCTAssertEqual(model.endpointCredentialRevision, connected)

        try model.saveOpenAICompatibleAPIKey("replacement", for: first)
        XCTAssertEqual(model.endpointCredentialRevision, connected + 1)
        try model.saveOpenAICompatibleAPIKey(nil, for: first)
        XCTAssertEqual(model.endpointCredentialRevision, connected + 2)

        _ = try model.connectOpenAICompatibleEndpoint(
            baseURLString: "https://first.example.com/v1", provider: .custom, typedAPIKey: "typed"
        )
        XCTAssertEqual(model.endpointCredentialRevision, connected + 3, "Connecting with a new key signals once")
    }

    private func openAIKey(_ key: String) -> OpenAICompatibleSavedAPIKey {
        OpenAICompatibleSavedAPIKey(origin: "https://api.openai.com:443", key: key)
    }

    func test_powerProfile_roundTripsPerSourceWithoutTouchingTheOther() {
        let profiles: [PowerProfile] = [
            .appleIntelligence,
            .llama(filename: "tiny.gguf"),
            .openAICompatible(modelName: "gemma4")
        ]

        for source in PowerSource.allCases {
            let model = makeModel()
            let other: PowerSource = source == .battery ? .pluggedIn : .battery
            let untouched = model.powerProfile(for: other)

            for profile in profiles {
                model.setPowerProfile(profile, for: source)

                XCTAssertEqual(model.powerProfile(for: source), profile)
                XCTAssertEqual(makeModel().powerProfile(for: source), profile, "must persist")
                XCTAssertEqual(model.powerProfile(for: other), untouched)
            }
            model.resetToDefaults()
        }
    }

    func test_powerProfile_isUnconfiguredOnlyForOpenSourceWithNoModel() {
        XCTAssertTrue(makeModel().powerProfile(for: .battery).isUnconfigured)
        XCTAssertTrue(PowerProfile.llama(filename: "").isUnconfigured)
        XCTAssertFalse(PowerProfile.llama(filename: "tiny.gguf").isUnconfigured)
        XCTAssertFalse(PowerProfile.appleIntelligence.isUnconfigured)
        XCTAssertFalse(PowerProfile.openAICompatible(modelName: "").isUnconfigured)
    }

    func test_powerSource_followsThePluggedInFlag() {
        XCTAssertEqual(PowerSource(isPluggedIn: true), .pluggedIn)
        XCTAssertEqual(PowerSource(isPluggedIn: false), .battery)
    }

    func test_initializePowerProfiles_seedsOnlyPristineProfiles() {
        let model = makeModel()

        // Battery profile made non-pristine by an explicit engine choice; plugged-in stays pristine.
        model.setPowerProfileEngine(.appleIntelligence, for: .battery)
        model.initializePowerProfiles(currentEngine: .llamaOpenSource, currentModelFilename: "active.gguf")

        XCTAssertEqual(model.batteryEngine, .appleIntelligence, "an explicit choice must never be reseeded")
        XCTAssertEqual(model.batteryModelFilename, "")
        XCTAssertEqual(model.pluggedInEngine, .llamaOpenSource)
        XCTAssertEqual(model.pluggedInModelFilename, "active.gguf")
    }

    func test_initializePowerProfiles_withNilFilenameSeedsEngineOnly() {
        let model = makeModel()
        model.initializePowerProfiles(currentEngine: .appleIntelligence, currentModelFilename: nil)

        XCTAssertEqual(model.batteryEngine, .appleIntelligence)
        XCTAssertEqual(model.batteryModelFilename, "")
        XCTAssertEqual(model.pluggedInEngine, .appleIntelligence)
        XCTAssertEqual(model.pluggedInModelFilename, "")
    }

    func test_initializePowerProfiles_seedsEndpointModelNameForEndpointEngine() {
        let model = makeModel()

        model.initializePowerProfiles(
            currentEngine: .openAICompatible,
            currentModelFilename: "ignored.gguf",
            currentEndpointModelName: "gemma4"
        )

        XCTAssertEqual(model.powerProfile(for: .battery), .openAICompatible(modelName: "gemma4"))
        XCTAssertEqual(model.powerProfile(for: .pluggedIn), .openAICompatible(modelName: "gemma4"))
        // The llama filename is only seeded for the Open Source engine.
        XCTAssertEqual(model.batteryModelFilename, "")
        XCTAssertEqual(model.pluggedInModelFilename, "")
    }

    // MARK: - Local runtime residency

    /// `AppDelegate` starts or stops the runtime from these emissions. Each one must reflect the
    /// setting that was just written, not the value it replaced: `@Published` sends from `willSet`,
    /// so a decision built by reading the properties back would turn "Keep Fallback Model Loaded"
    /// into its opposite.
    func test_localRuntimeResidencyPublisher_emitsTheDecisionForTheNewSettings() {
        let model = makeModel()
        model.selectEngine(.appleIntelligence)
        var decisions: [Bool] = []
        let subscription = model.localRuntimeResidencyPublisher.sink { decisions.append($0) }
        defer { subscription.cancel() }
        XCTAssertEqual(decisions, [false], "Defaults keep the fallback on but do not preload its model")

        model.setKeepsFallbackModelLoaded(true)
        XCTAssertEqual(decisions, [false, true])
        XCTAssertTrue(model.keepsLocalRuntimeLoaded)

        model.setAppleLanguageFallbackEnabled(false)
        XCTAssertEqual(decisions, [false, true, false], "Keep-loaded means nothing once the fallback is off")

        model.setAppleLanguageFallbackEnabled(true)
        model.selectEngine(.openAICompatible)
        XCTAssertEqual(decisions, [false, true, false, true, false])
        XCTAssertFalse(model.keepsLocalRuntimeLoaded)

        model.selectEngine(.llamaOpenSource)
        XCTAssertEqual(decisions.last, true)
        XCTAssertTrue(model.keepsLocalRuntimeLoaded)
    }

    func test_localRuntimeResidencyPublisher_repeatsAnUnchangedDecisionOnEngineSwitch() {
        // Apple Intelligence without keep-loaded and the endpoint both answer "not resident". The
        // repeat must still arrive: it is what stops a model the fallback loaded on demand.
        let model = makeModel()
        model.selectEngine(.appleIntelligence)
        var decisions: [Bool] = []
        let subscription = model.localRuntimeResidencyPublisher.sink { decisions.append($0) }
        defer { subscription.cancel() }

        model.selectEngine(.openAICompatible)
        model.selectEngine(.openAICompatible)

        XCTAssertEqual(decisions, [false, false], "A repeated write of the same engine is not a change")
    }

    /// `snapshot` and `snapshotPublisher` build the same value from two hand-written field lists.
    /// Dirtying a field from every publisher group and comparing the two catches a setting that was
    /// added to one list but not the other, or wired to the wrong slot in the publisher's tuples.
    func test_snapshotPublisher_emitsTheSameSnapshotTheModelReports() {
        let model = makeModel()
        var latest: SuggestionSettingsSnapshot?
        let subscription = model.snapshotPublisher.sink { latest = $0 }
        defer { subscription.cancel() }

        model.setGloballyEnabled(false)
        model.pauseSuggestions(for: .indefinitely)
        model.disableApplication(bundleIdentifier: "com.example.app", displayName: "Example")
        model.selectEngine(.appleIntelligence)
        model.selectWordCountPreset(.fourToSeven)
        model.setUsingCustomWordCountRange(true)
        model.setCustomWordCountRange(low: 3, high: 9)
        model.setClipboardContextEnabled(true)
        model.setSurfaceContextEnabled(false)
        model.setFastModeEnabled(true)
        model.setMirrorPreference(.alwaysMirror)
        model.setSuppressCompletionsOnTypo(false)
        model.setOfferTypoCorrections(false)
        model.setAutomaticallyFixTypos(true)
        model.setSpellingDictionary(.german, enabled: true)
        model.setUserName("Ada")
        model.setRules(["Be terse"])
        model.setLanguages(["French"])
        model.setExtendedContext("Glossary")
        model.setMultiLineEnabled(true)
        model.setSuggestWithinWords(false)
        model.setShowFollowingWords(false)
        model.setAutoAcceptTrailingPunctuation(false)
        model.setAddSpaceAfterAccept(true)
        model.setStreamSuggestionsWhileGenerating(true)
        model.setPredictAheadWhileTyping(false)
        model.setAcceptanceGranularity(.phrase)
        model.setDoubleTapFullAcceptance()
        model.setTabLeavesSingleLineFields(true)
        model.setPerAppFullAcceptKey(
            bundleIdentifier: "com.apple.Terminal",
            displayName: "Terminal",
            keyCode: 36,
            modifiers: [],
            label: "Return"
        )
        model.setSuggestInIntegratedTerminals(true)
        model.setSuggestInGhostty(true)
        model.setLowPowerModeAutoDisableEnabled(true)

        XCTAssertEqual(latest, model.snapshot)
        // Guards against the comparison passing only because nothing above reached the snapshot.
        XCTAssertNotEqual(latest, makePristineModel().snapshot)
    }

    private func makePristineModel() -> SuggestionSettingsModel {
        SuggestionSettingsModel(configuration: .standard, userDefaults: IsolatedUserDefaults.make())
    }

    // MARK: - Endpoint configuration

    func test_openAICompatibleConfiguration_validatesTheStoredEndpointFields() throws {
        let model = makeModel()
        model.setOpenAICompatibleBaseURL("http://localhost:1234/")
        model.setOpenAICompatibleModelName("  local-model  ")
        model.setOpenAICompatibleAPIMode(.chatCompletions)

        let configuration = try model.openAICompatibleConfiguration

        XCTAssertEqual(configuration.baseURL.absoluteString, "http://localhost:1234/v1")
        XCTAssertEqual(configuration.modelName, "local-model")
        XCTAssertEqual(configuration.apiMode, .chatCompletions)

        model.setOpenAICompatibleBaseURL("ftp://example.com/v1")
        XCTAssertThrowsError(try model.openAICompatibleConfiguration) { error in
            XCTAssertEqual(error as? OpenAICompatibleEndpointError, .invalidBaseURL)
        }
    }

    func test_openAICompatibleConfigurationError_namesWhatBlocksTheEndpoint() throws {
        let model = makeModel()

        // Nothing approved yet: the error asks the user to confirm the server before anything else.
        XCTAssertEqual(
            model.openAICompatibleConfigurationError,
            OpenAICompatibleEndpointError.unapprovedServer(
                OpenAICompatibleEndpointConfiguration.defaultBaseURLString
            ).localizedDescription
        )

        try model.approveOpenAICompatibleEndpoint(baseURLString: "http://localhost:1234/v1")

        // A valid, approved URL with no model chosen still cannot serve a request.
        XCTAssertEqual(
            model.openAICompatibleConfigurationError,
            OpenAICompatibleEndpointError.emptyModelName.localizedDescription
        )

        model.setOpenAICompatibleModelName("local-model")
        XCTAssertNil(model.openAICompatibleConfigurationError)

        model.setOpenAICompatibleBaseURL("ftp://example.com/v1")
        XCTAssertEqual(
            model.openAICompatibleConfigurationError,
            OpenAICompatibleEndpointError.invalidBaseURL.localizedDescription
        )
    }

    // MARK: - Endpoint server approval

    func test_endpointServer_isRefusedUntilConnectApprovesIt() throws {
        let credentials = InMemoryOpenAICompatibleCredentialStore()
        let model = makeModel(credentials: credentials)
        model.setOpenAICompatibleModelName("local-model")

        // A model that never restored or approved anything sends nothing, not even to loopback.
        XCTAssertTrue(model.openAICompatibleServerNeedsApproval)
        XCTAssertThrowsError(try model.openAICompatibleApprovedConfiguration) { error in
            XCTAssertEqual(
                error as? OpenAICompatibleEndpointError,
                .unapprovedServer(OpenAICompatibleEndpointConfiguration.defaultBaseURLString)
            )
        }

        let approved = try model.approveOpenAICompatibleEndpoint(baseURLString: "http://localhost:1234/")
        XCTAssertEqual(approved.baseURL.absoluteString, "http://localhost:1234/v1")
        XCTAssertEqual(model.openAICompatibleBaseURL, "http://localhost:1234/", "Connect commits the typed address")
        XCTAssertEqual(try credentials.readApprovedOriginRecord(), "http://localhost:1234 lmStudio")
        XCTAssertEqual(try model.openAICompatibleApprovedConfiguration.baseURL, approved.baseURL)
        XCTAssertFalse(model.openAICompatibleServerNeedsApproval)

        // Another path on the same server stays approved; another server does not.
        model.setOpenAICompatibleBaseURL("http://LOCALHOST:1234/custom/v1")
        XCTAssertNoThrow(try model.openAICompatibleApprovedConfiguration)
        model.setOpenAICompatibleBaseURL("https://models.example.com/v1")
        XCTAssertThrowsError(try model.openAICompatibleApprovedConfiguration) { error in
            XCTAssertEqual(error as? OpenAICompatibleEndpointError, .unapprovedServer("https://models.example.com/v1"))
        }
    }

    func test_approveEndpoint_rejectsAnInvalidAddressWithoutChangingAnything() throws {
        defaults.set("http://localhost:1234/v1", forKey: "cotabbyOpenAICompatibleBaseURL")
        let credentials = InMemoryOpenAICompatibleCredentialStore(approvedOriginRecord: "http://localhost:1234 lmStudio")
        let model = makeModel(credentials: credentials)
        model.restoreOpenAICompatibleOriginApproval()

        XCTAssertThrowsError(try model.approveOpenAICompatibleEndpoint(baseURLString: "http://models.example.com/v1")) { error in
            XCTAssertEqual(error as? OpenAICompatibleEndpointError, .insecurePublicHTTP)
        }
        XCTAssertEqual(model.openAICompatibleBaseURL, "http://localhost:1234/v1")
        XCTAssertEqual(try credentials.readApprovedOriginRecord(), "http://localhost:1234 lmStudio")
        XCTAssertNoThrow(try model.openAICompatibleApprovedConfiguration)
    }

    func test_restoreApproval_adoptsAnUpgradingEndpointUsersServerExactlyOnce() throws {
        defaults.set("http://192.168.1.50:8000/v1", forKey: "cotabbyOpenAICompatibleBaseURL")
        let credentials = InMemoryOpenAICompatibleCredentialStore()
        let model = makeModel(credentials: credentials)
        model.selectEngine(.openAICompatible)

        model.restoreOpenAICompatibleOriginApproval()

        XCTAssertEqual(
            model.openAICompatibleOriginApproval,
            .approved(origin: "http://192.168.1.50:8000", provider: .custom)
        )
        XCTAssertEqual(try credentials.readApprovedOriginRecord(), "http://192.168.1.50:8000 custom")
        XCTAssertNoThrow(try model.openAICompatibleApprovedConfiguration)

        // A later launch finds the record and never re-adopts, even if the defaults now name
        // another server.
        let relaunched = makeModel(credentials: credentials)
        relaunched.setOpenAICompatibleBaseURL("https://models.example.com/v1")
        relaunched.restoreOpenAICompatibleOriginApproval()
        XCTAssertEqual(
            relaunched.openAICompatibleOriginApproval,
            .approved(origin: "http://192.168.1.50:8000", provider: .custom)
        )
        XCTAssertTrue(relaunched.openAICompatibleServerNeedsApproval)
    }

    func test_restoreApproval_recordsTheSentinelForUsersWithoutAnEndpoint() throws {
        let credentials = InMemoryOpenAICompatibleCredentialStore()
        let model = makeModel(credentials: credentials)

        model.restoreOpenAICompatibleOriginApproval()
        XCTAssertEqual(model.openAICompatibleOriginApproval, .nothingApproved)
        XCTAssertEqual(try credentials.readApprovedOriginRecord(), "none")

        // Selecting the endpoint after the first launch (for example by rewriting the defaults)
        // does not trigger the upgrade adoption.
        let relaunched = makeModel(credentials: credentials)
        relaunched.selectEngine(.openAICompatible)
        relaunched.restoreOpenAICompatibleOriginApproval()
        XCTAssertEqual(relaunched.openAICompatibleOriginApproval, .nothingApproved)
        XCTAssertTrue(relaunched.openAICompatibleServerNeedsApproval)
    }

    func test_restoreApproval_keychainFailureApprovesNothingAndWritesNothing() {
        let credentials = TestLifetime.retain(UnreadableApprovalCredentialStore())
        let model = SuggestionSettingsModel(configuration: .standard, userDefaults: defaults, endpointCredentialStore: credentials)
        model.selectEngine(.openAICompatible)

        model.restoreOpenAICompatibleOriginApproval()

        XCTAssertEqual(model.openAICompatibleOriginApproval, .nothingApproved)
        XCTAssertTrue(credentials.savedRecords.isEmpty, "An unreadable record must never be replaced by a guess")
    }

    func test_resetToDefaults_withdrawsTheApprovalWithTheSentinel() throws {
        let credentials = InMemoryOpenAICompatibleCredentialStore()
        let model = makeModel(credentials: credentials)
        try model.approveOpenAICompatibleEndpoint(baseURLString: OpenAICompatibleEndpointConfiguration.defaultBaseURLString)

        model.resetToDefaults()

        XCTAssertEqual(model.openAICompatibleOriginApproval, .nothingApproved)
        XCTAssertEqual(try credentials.readApprovedOriginRecord(), "none")
        XCTAssertThrowsError(try model.openAICompatibleApprovedConfiguration)
    }

    private func makeModel(credentials: OpenAICompatibleCredentialStoring) -> SuggestionSettingsModel {
        SuggestionSettingsModel(configuration: .standard, userDefaults: defaults, endpointCredentialStore: credentials)
    }

    // MARK: - Spelling dictionaries

    func test_setSpellingDictionary_togglesMembershipKeepsCatalogOrderAndPersists() {
        let model = makeModel()

        // Enabled out of catalog order on purpose: storage must come back in the stable
        // `SpellingDictionaryLanguage.allCases` order regardless of toggle sequence.
        model.setSpellingDictionary(.russian, enabled: true)
        model.setSpellingDictionary(.german, enabled: true)
        XCTAssertEqual(model.enabledSpellingDictionaryCodes, ["en", "de", "ru"])

        model.setSpellingDictionary(.english, enabled: false)
        XCTAssertFalse(model.isSpellingDictionaryEnabled(.english))
        XCTAssertTrue(model.isSpellingDictionaryEnabled(.german))
        XCTAssertEqual(makeModel().enabledSpellingDictionaryCodes, ["de", "ru"])
    }

    /// Clipboard text only reaches a prompt after an explicit opt-in, so a fresh install must start
    /// with it off both in the model and in the snapshot the request factory reads.
    func test_freshModel_keepsClipboardContextAndFastModeOffAndMirrorAutomatic() {
        let model = makeModel()

        XCTAssertFalse(model.isClipboardContextEnabled)
        XCTAssertFalse(model.snapshot.isClipboardContextEnabled)
        XCTAssertFalse(model.isFastModeEnabled)
        XCTAssertFalse(model.snapshot.isFastModeEnabled)
        XCTAssertEqual(model.mirrorPreference, .auto)
        XCTAssertEqual(model.snapshot.mirrorPreference, .auto)
    }

    // MARK: - Disabled application rules

    func test_disableApplication_addsNormalizedRuleAndDedupesByBundleIdentifier() {
        let model = makeModel()

        model.disableApplication(bundleIdentifier: "  com.example.app  ", displayName: "   ")
        XCTAssertTrue(model.isApplicationDisabled(bundleIdentifier: "com.example.app"))
        // A blank display name falls back to the bundle identifier.
        XCTAssertEqual(model.disabledAppRules.first?.displayName, "com.example.app")

        // Re-disabling the same bundle replaces the rule instead of appending a duplicate.
        model.disableApplication(bundleIdentifier: "com.example.app", displayName: "Example")
        XCTAssertEqual(model.disabledAppRules.count, 1)
        XCTAssertEqual(model.disabledAppRules.first?.displayName, "Example")
    }

    func test_disableAndRemoveApplication_ignoreInvalidBundles() {
        let model = makeModel()

        model.disableApplication(bundleIdentifier: "   ", displayName: "Blank")
        XCTAssertTrue(model.disabledAppRules.isEmpty)

        model.disableApplication(bundleIdentifier: "com.example.one", displayName: "One")
        XCTAssertTrue(model.isApplicationDisabled(bundleIdentifier: "com.example.one"))

        model.removeDisabledApplication(bundleIdentifier: "com.example.one")
        XCTAssertFalse(model.isApplicationDisabled(bundleIdentifier: "com.example.one"))

        // Removing a bundle that was never disabled must not dirty the rule list.
        model.removeDisabledApplication(bundleIdentifier: "com.example.never")
        model.removeDisabledApplication(bundleIdentifier: nil)
        XCTAssertTrue(model.disabledAppRules.isEmpty)
    }

    func test_isApplicationDisabled_nilOrUnknownBundleIsNotDisabled() {
        let model = makeModel()
        XCTAssertFalse(model.isApplicationDisabled(bundleIdentifier: nil))
        XCTAssertFalse(model.isApplicationDisabled(bundleIdentifier: "com.example.unknown"))
    }

    func test_disabledAppRules_surviveModelRecreation() {
        makeModel().disableApplication(bundleIdentifier: "com.apple.Safari", displayName: "Safari")

        XCTAssertEqual(
            makeModel().disabledAppRules,
            [DisabledApplicationRule(bundleIdentifier: "com.apple.Safari", displayName: "Safari")]
        )
    }

    /// The path a per-app switch takes: off, then on, with each state read back from storage the way
    /// Settings > Apps would show it after a relaunch.
    func test_disablingThenEnablingAnApp_roundTripsThroughStoredRules() {
        let slack = ExternalApplicationIdentity(bundleIdentifier: "com.tinyspeck.slackmacgap", displayName: "Slack")
        let model = makeModel()

        model.disableApplication(bundleIdentifier: slack.bundleIdentifier, displayName: slack.displayName)
        let afterDisabling = makeModel()
        XCTAssertTrue(afterDisabling.isApplicationDisabled(bundleIdentifier: slack.bundleIdentifier))
        XCTAssertEqual(afterDisabling.disabledAppRules.map(\.displayName), ["Slack"])

        model.removeDisabledApplication(bundleIdentifier: slack.bundleIdentifier)
        let afterEnabling = makeModel()
        XCTAssertFalse(afterEnabling.isApplicationDisabled(bundleIdentifier: slack.bundleIdentifier))
        XCTAssertTrue(afterEnabling.disabledAppRules.isEmpty)
    }

    func test_removeDisabledApplication_deletesOnlyMatchingBundleIdentifier() {
        let model = makeModel()
        model.disableApplication(bundleIdentifier: "com.apple.Safari", displayName: "Safari")
        model.disableApplication(bundleIdentifier: "com.tinyspeck.slackmacgap", displayName: "Slack")

        model.removeDisabledApplication(bundleIdentifier: "com.apple.Safari")

        XCTAssertFalse(model.isApplicationDisabled(bundleIdentifier: "com.apple.Safari"))
        XCTAssertTrue(model.isApplicationDisabled(bundleIdentifier: "com.tinyspeck.slackmacgap"))
        XCTAssertEqual(model.disabledAppRules.map(\.bundleIdentifier), ["com.tinyspeck.slackmacgap"])
    }

    // MARK: - Acceptance hint label

    func test_acceptanceHintLabel_prefersWordKeyThenFullKeyThenNil() {
        let model = makeModel()

        // Default state: word-accept key bound, hint shown.
        XCTAssertEqual(model.acceptanceHintLabel, model.acceptanceKeyLabel)

        // Word key cleared: the hint falls back to the full-accept key so it still teaches a
        // working gesture.
        model.clearAcceptanceKey()
        XCTAssertEqual(model.acceptanceHintLabel, model.fullAcceptanceKeyLabel)
        XCTAssertNil(model.emojiPickerAcceptKeyLabel)

        // Both cleared: nothing to teach.
        model.clearFullAcceptanceKey()
        XCTAssertNil(model.acceptanceHintLabel)
    }

    func test_acceptanceHintLabel_hiddenWhenHintDisabled() {
        let model = makeModel()
        model.setShowAcceptanceHint(false)
        XCTAssertNil(model.acceptanceHintLabel)
        // The emoji picker instruction is independent of the ghost-text hint toggle.
        XCTAssertEqual(model.emojiPickerAcceptKeyLabel, model.acceptanceKeyLabel)
    }

    func test_acceptanceHint_defaultsToOnAndFollowsARebind() {
        let model = makeModel()
        XCTAssertTrue(model.showAcceptanceHint)
        XCTAssertEqual(model.acceptanceHintLabel, SuggestionSettingsStore.defaultAcceptanceKeyLabel)

        model.setAcceptanceKey(keyCode: 49, modifiers: [], label: "Space")
        XCTAssertEqual(model.acceptanceHintLabel, "Space", "Hint should follow the rebound word-accept key")
    }

    func test_acceptanceLabels_resolvePerAppOverrides() {
        let model = makeModel()
        model.setPerAppAcceptKey(
            bundleIdentifier: "com.apple.notes",
            displayName: "Notes",
            keyCode: 49,
            modifiers: [.shift],
            label: "⇧Space"
        )

        XCTAssertEqual(
            model.acceptanceHintLabel(forBundleIdentifier: "com.apple.notes"),
            "⇧Space"
        )
        XCTAssertEqual(
            model.emojiPickerAcceptKeyLabel(forBundleIdentifier: "com.apple.notes"),
            "⇧Space"
        )
        XCTAssertEqual(
            model.acceptanceHintLabel(forBundleIdentifier: "com.apple.TextEdit"),
            model.acceptanceKeyLabel
        )
    }

    func test_acceptanceLabels_honorPerAppDisabledBinding() {
        let model = makeModel()
        model.setPerAppAcceptKey(
            bundleIdentifier: "com.apple.notes",
            displayName: "Notes",
            keyCode: SuggestionSettingsStore.disabledKeyCode,
            modifiers: [],
            label: SuggestionSettingsStore.disabledKeyLabel
        )

        XCTAssertEqual(
            model.acceptanceHintLabel(forBundleIdentifier: "com.apple.notes"),
            model.fullAcceptanceKeyLabel,
            "Ghost hints fall back to the still-working full-accept action."
        )
        XCTAssertNil(
            model.emojiPickerAcceptKeyLabel(forBundleIdentifier: "com.apple.notes"),
            "Inline commands commit with word accept specifically."
        )
    }

    // MARK: - Keybinding rules

    func test_setAcceptanceKey_stealingTheFullAcceptComboClearsFullAccept() {
        let model = makeModel()
        model.setFullAcceptanceKey(keyCode: 36, modifiers: [.command], label: "⌘Return")

        model.setAcceptanceKey(keyCode: 36, modifiers: [.command], label: "⌘Return")

        XCTAssertEqual(model.acceptanceKeyCode, 36)
        XCTAssertEqual(model.fullAcceptanceKeyCode, SuggestionSettingsStore.disabledKeyCode)
        XCTAssertEqual(model.fullAcceptanceKeyLabel, SuggestionSettingsStore.disabledKeyLabel)
    }

    func test_setFullAcceptanceKey_stealingTheAcceptComboClearsAccept() {
        let model = makeModel()
        model.setAcceptanceKey(keyCode: 48, modifiers: [], label: "Tab")

        model.setFullAcceptanceKey(keyCode: 48, modifiers: [], label: "Tab")

        XCTAssertEqual(model.fullAcceptanceKeyCode, 48)
        XCTAssertEqual(model.acceptanceKeyCode, SuggestionSettingsStore.disabledKeyCode)
    }

    func test_setAcceptanceKey_sameKeyDifferentModifiersCoexists() {
        // Tab and Shift-Tab are distinct bindings; only an exact (keyCode, modifiers) match is a
        // conflict.
        let model = makeModel()
        model.setFullAcceptanceKey(keyCode: 48, modifiers: [.shift], label: "⇧Tab")
        model.setAcceptanceKey(keyCode: 48, modifiers: [], label: "Tab")

        XCTAssertEqual(model.acceptanceKeyCode, 48)
        XCTAssertEqual(model.fullAcceptanceKeyCode, 48)
        XCTAssertEqual(model.fullAcceptanceKeyModifiers, [.shift])
    }

    func test_resetAcceptanceKey_restoresAndPersistsPlainTab() {
        let model = makeModel()
        XCTAssertTrue(model.isAcceptanceShortcutDefault)
        model.setAcceptanceKey(keyCode: 48, modifiers: [.shift], label: "⇧Tab")
        XCTAssertFalse(model.isAcceptanceShortcutDefault)

        model.resetAcceptanceKey()

        XCTAssertTrue(model.isAcceptanceShortcutDefault)
        XCTAssertEqual(model.acceptanceKeyLabel, SuggestionSettingsStore.defaultAcceptanceKeyLabel)
        XCTAssertTrue(makeModel().isAcceptanceShortcutDefault)
    }

    func test_disabledKeyCode_normalizesModifiersToEmpty() {
        let model = makeModel()
        model.setAcceptanceKey(
            keyCode: SuggestionSettingsStore.disabledKeyCode,
            modifiers: [.command, .shift],
            label: SuggestionSettingsStore.disabledKeyLabel
        )
        XCTAssertEqual(model.acceptanceKeyModifiers, [])

        model.setGlobalToggleKey(
            keyCode: SuggestionSettingsStore.disabledKeyCode,
            modifiers: [.option],
            label: SuggestionSettingsStore.disabledKeyLabel
        )
        XCTAssertEqual(model.globalToggleKeyModifiers, [])
    }

    func test_globalToggleKey_setAndClearPersist() {
        let model = makeModel()
        model.setGlobalToggleKey(keyCode: 11, modifiers: [.command, .option], label: "⌘⌥B")

        let reloaded = makeModel()
        XCTAssertEqual(reloaded.globalToggleKeyCode, 11)
        XCTAssertEqual(reloaded.globalToggleKeyModifiers, [.command, .option])
        XCTAssertEqual(reloaded.globalToggleKeyLabel, "⌘⌥B")

        model.clearGlobalToggleKey()
        XCTAssertEqual(model.globalToggleKeyCode, SuggestionSettingsStore.disabledKeyCode)
        XCTAssertEqual(model.globalToggleKeyLabel, SuggestionSettingsStore.disabledKeyLabel)
    }

    func test_toggleGloballyEnabled_flipsAndPersists() {
        let model = makeModel()
        let initial = model.isGloballyEnabled

        model.toggleGloballyEnabled()
        XCTAssertEqual(model.isGloballyEnabled, !initial)
        XCTAssertEqual(makeModel().isGloballyEnabled, !initial)

        model.toggleGloballyEnabled()
        XCTAssertEqual(model.isGloballyEnabled, initial)
    }

    func test_toggleGloballyEnabled_whilePausedResumesInsteadOfDisabling() {
        let model = makeModel()
        model.pauseSuggestions(for: .indefinitely)
        XCTAssertTrue(model.isTemporarilyPaused)

        // The hotkey's job while paused is "turn Cotabby back on"; flipping the global switch off
        // would leave the user with no suggestions after pressing it.
        model.toggleGloballyEnabled()

        XCTAssertFalse(model.isTemporarilyPaused)
        XCTAssertTrue(model.isGloballyEnabled)
    }

    func test_timedPause_persistsWhileActiveAndClearPauseRemovesIt() {
        let model = makeModel()

        model.pauseSuggestions(for: .oneHour)

        XCTAssertNotNil(model.pauseState?.expirationDate)
        XCTAssertTrue(model.isTemporarilyPaused)
        let reloaded = makeModel()
        XCTAssertTrue(reloaded.isTemporarilyPaused, "An unexpired pause must survive a relaunch")
        reloaded.clearPause()

        model.clearPause()

        XCTAssertNil(model.pauseState)
        XCTAssertFalse(model.isTemporarilyPaused)
        XCTAssertFalse(makeModel().isTemporarilyPaused)
    }

    // MARK: - Normalization funnels

    func test_rules_addRemoveResetFunnelThroughNormalization() {
        let model = makeModel()

        model.addRule("  Always answer briefly.  ")
        model.addRule("Always answer briefly.")
        XCTAssertEqual(model.customRules, ["Always answer briefly."], "rules are trimmed and deduped")

        model.addRule("Prefer plain prose.")
        model.removeRule("Always answer briefly.")
        XCTAssertEqual(model.customRules, ["Prefer plain prose."])

        model.resetRules()
        XCTAssertEqual(model.customRules, CustomRulesCatalog.defaultRules)
    }

    func test_languages_addRemoveResetFunnelThroughNormalization() {
        let model = makeModel()

        model.addLanguage("French")
        model.addLanguage("French")
        XCTAssertEqual(model.responseLanguages.filter { $0 == "French" }.count, 1)

        model.removeLanguage("French")
        XCTAssertFalse(model.responseLanguages.contains("French"))

        model.addLanguage("Japanese")
        model.resetLanguages()
        XCTAssertEqual(model.responseLanguages, LanguageCatalog.defaultLanguages)
    }

    func test_suppressedTriggerPrefixes_addRemoveResetFunnelThroughNormalizationAndPublish() {
        let model = makeModel()
        var published: [[String]] = []
        let subscription = model.snapshotPublisher.sink { published.append($0.suppressedTriggerPrefixes) }
        defer { subscription.cancel() }

        XCTAssertEqual(model.suppressedTriggerPrefixes, ["@"])
        XCTAssertEqual(published, [["@"]])

        model.addSuppressedTriggerPrefix("  #  ")
        model.addSuppressedTriggerPrefix("#")
        XCTAssertEqual(model.suppressedTriggerPrefixes, ["@", "#"])
        XCTAssertEqual(model.domainSettings.completion.suppressedTriggerPrefixes, ["@", "#"])
        XCTAssertEqual(published, [["@"], ["@", "#"]])

        model.removeSuppressedTriggerPrefix("@")
        model.removeSuppressedTriggerPrefix("#")
        XCTAssertEqual(model.suppressedTriggerPrefixes, [])
        XCTAssertEqual(makeModel().suppressedTriggerPrefixes, [], "An explicit empty list must persist")

        model.resetSuppressedTriggerPrefixes()
        XCTAssertEqual(model.suppressedTriggerPrefixes, TriggerPrefixSuppressionPolicy.defaultPrefixes)
        XCTAssertEqual(published.last, ["@"])
    }

    // MARK: - Clamps

    func test_setCustomWordCountRange_clampsAndOrders() {
        let model = makeModel()

        model.setCustomWordCountRange(low: -10, high: 9_999)
        XCTAssertEqual(model.customWordCountLowWords, SuggestionWordRange.minimumWord)
        XCTAssertEqual(model.customWordCountHighWords, SuggestionWordRange.maximumWord)

        // An inverted pair snaps high up to low rather than crossing.
        model.setCustomWordCountRange(low: 20, high: 5)
        XCTAssertEqual(model.customWordCountLowWords, 20)
        XCTAssertEqual(model.customWordCountHighWords, 20)
    }

    func test_ghostTextAppearanceSetters_clampToDocumentedBounds() {
        let model = makeModel()

        model.setGhostTextOpacity(5.0)
        XCTAssertEqual(model.ghostTextOpacity, SuggestionSettingsStore.maximumGhostTextOpacity)
        model.setGhostTextOpacity(-1)
        XCTAssertEqual(model.ghostTextOpacity, SuggestionSettingsStore.minimumGhostTextOpacity)

        model.setGhostTextSizeMultiplier(100)
        XCTAssertEqual(model.ghostTextSizeMultiplier, SuggestionSettingsStore.maximumGhostTextSizeMultiplier)
        model.setGhostTextSizeMultiplier(0)
        XCTAssertEqual(model.ghostTextSizeMultiplier, SuggestionSettingsStore.minimumGhostTextSizeMultiplier)
    }

    func test_ghostTextAppearanceDefaultsAreFullyOpaqueAndUnscaled() {
        let model = makeModel()
        XCTAssertEqual(model.ghostTextOpacity, 1.0)
        XCTAssertEqual(model.ghostTextSizeMultiplier, 1.0)
    }

    func test_setFadeInDurationSeconds_clampsToDocumentedBounds() {
        let model = makeModel()

        model.setFadeInDurationSeconds(10)
        XCTAssertEqual(model.fadeInDurationSeconds, SuggestionSettingsStore.maximumFadeInDuration)
        model.setFadeInDurationSeconds(0)
        XCTAssertEqual(model.fadeInDurationSeconds, SuggestionSettingsStore.minimumFadeInDuration)
    }

    func test_ghostFontSizeLimits_clampToTheirOwnRanges() {
        let model = makeModel()

        model.setGhostFontSizeFloor(1000)
        XCTAssertEqual(model.ghostFontSizeFloor, SuggestionSettingsStore.maximumGhostFontSizeFloor)
        model.setGhostFontSizeFloor(0)
        XCTAssertEqual(model.ghostFontSizeFloor, SuggestionSettingsStore.minimumGhostFontSizeFloor)

        model.setGhostFontSizeCeiling(1000)
        XCTAssertEqual(model.ghostFontSizeCeiling, SuggestionSettingsStore.maximumGhostFontSizeCeiling)
        model.setGhostFontSizeCeiling(0)
        XCTAssertEqual(model.ghostFontSizeCeiling, SuggestionSettingsStore.minimumGhostFontSizeCeiling)
    }

    func test_ghostFontSizeFloorPushesCeilingUpRatherThanInvertingTheRange() {
        let model = makeModel()
        model.setGhostFontSizeCeiling(SuggestionSettingsStore.minimumGhostFontSizeCeiling)

        // Raising the floor above the ceiling must not leave an empty range, where the ceiling would
        // silently win and the control the user just moved would appear to do nothing.
        model.setGhostFontSizeFloor(SuggestionSettingsStore.maximumGhostFontSizeFloor)

        XCTAssertEqual(model.ghostFontSizeFloor, SuggestionSettingsStore.maximumGhostFontSizeFloor)
        XCTAssertGreaterThanOrEqual(model.ghostFontSizeCeiling, model.ghostFontSizeFloor)
    }

    func test_ghostFontSizeCeilingPullsFloorDownRatherThanInvertingTheRange() {
        let model = makeModel()
        model.setGhostFontSizeFloor(SuggestionSettingsStore.maximumGhostFontSizeFloor)

        model.setGhostFontSizeCeiling(SuggestionSettingsStore.minimumGhostFontSizeCeiling)

        XCTAssertEqual(model.ghostFontSizeCeiling, SuggestionSettingsStore.minimumGhostFontSizeCeiling)
        XCTAssertLessThanOrEqual(model.ghostFontSizeFloor, model.ghostFontSizeCeiling)
    }

    func test_ghostFontSizeLimitsDefaultTo11And48() {
        // Deliberately not the 14/24 the overlay hard-coded before these were settings: a 24pt
        // ceiling silently shrank zoomed or large text, and a 14pt floor enlarged ghost text past
        // hosts that render at 11-13pt. Pinned so a change to either default is a deliberate one.
        let model = makeModel()
        XCTAssertEqual(model.ghostFontSizeFloor, 11)
        XCTAssertEqual(model.ghostFontSizeCeiling, 48)
    }

    func test_ghostFontSizeFloorMinimumMatchesTheLegibilityBackstop() {
        // Below `absoluteMinimumPointSize` the backstop wins anyway, so a lower slider minimum would
        // offer settings that silently do nothing.
        XCTAssertEqual(
            SuggestionSettingsStore.minimumGhostFontSizeFloor,
            Double(GhostFontSizeLimits.absoluteMinimumPointSize)
        )
    }

    func test_ghostFontSizeLimitsSurviveAReload() {
        let model = makeModel()
        model.setGhostFontSizeFloor(14)
        model.setGhostFontSizeCeiling(30)

        // A fresh model over the same defaults suite is the reload: it catches a renamed key or a
        // dropped save call, which is the whole point of this test class.
        let reloaded = makeModel()
        XCTAssertEqual(reloaded.ghostFontSizeFloor, 14)
        XCTAssertEqual(reloaded.ghostFontSizeCeiling, 30)
    }

    func test_setCustomSuggestionTextColorHex_normalizesAndClears() {
        let model = makeModel()

        model.setCustomSuggestionTextColorHex("#a1b2c3")
        XCTAssertEqual(model.customSuggestionTextColorHex, "A1B2C3")

        model.setCustomSuggestionTextColorHex(nil)
        XCTAssertNil(model.customSuggestionTextColorHex)
    }

    func test_emojiVariantPreferences_reflectLiveSkinToneAndGender() {
        let model = makeModel()
        model.setPreferredEmojiSkinTone(.dark)
        model.setPreferredEmojiGender(.male)

        XCTAssertEqual(model.emojiVariantPreferences, EmojiVariantPreferences(skinTone: .dark, gender: .male))
    }

    // MARK: - Snapshot publisher

    func test_suggestWithinWords_publishesLivePolicyAndResetWithoutDuplicateEmissions() {
        let model = makeModel()
        var snapshots: [SuggestionSettingsSnapshot] = []
        let subscription = model.snapshotPublisher.sink { snapshots.append($0) }
        defer { subscription.cancel() }

        XCTAssertEqual(snapshots.map(\.suggestWithinWords), [true])
        model.setSuggestWithinWords(false)
        XCTAssertEqual(snapshots.map(\.suggestWithinWords), [true, false])
        XCTAssertEqual(snapshots.last, model.snapshot)
        XCTAssertFalse(model.domainSettings.completion.suggestWithinWords)

        model.setSuggestWithinWords(false)
        XCTAssertEqual(snapshots.count, 2, "A repeated toggle value must not restart suggestion work")

        model.resetToDefaults()
        XCTAssertEqual(snapshots.map(\.suggestWithinWords), [true, false, true])
        XCTAssertEqual(snapshots.last, model.snapshot)
        XCTAssertTrue(makeModel().suggestWithinWords)
    }

    func test_showFollowingWords_publishesLivePolicyAndResetWithoutDuplicateEmissions() {
        let model = makeModel()
        var snapshots: [SuggestionSettingsSnapshot] = []
        let subscription = model.snapshotPublisher.sink { snapshots.append($0) }
        defer { subscription.cancel() }

        XCTAssertEqual(snapshots.map(\.showFollowingWords), [true])
        model.setShowFollowingWords(false)
        XCTAssertEqual(snapshots.map(\.showFollowingWords), [true, false])
        XCTAssertEqual(snapshots.last, model.snapshot)
        XCTAssertFalse(model.domainSettings.completion.showFollowingWords)
        XCTAssertTrue(model.snapshot.suggestWithinWords, "Preview length must not change generation timing")

        model.setShowFollowingWords(false)
        XCTAssertEqual(snapshots.count, 2, "A repeated toggle value must not restart suggestion work")

        model.resetToDefaults()
        XCTAssertEqual(snapshots.map(\.showFollowingWords), [true, false, true])
        XCTAssertEqual(snapshots.last, model.snapshot)
        XCTAssertTrue(makeModel().showFollowingWords)
    }

    func test_snapshotPublisher_emitsCurrentStateThenDistinctChangesOnly() {
        let model = makeModel()
        var snapshots: [SuggestionSettingsSnapshot] = []
        var cancellables = Set<AnyCancellable>()
        model.snapshotPublisher
            .sink { snapshots.append($0) }
            .store(in: &cancellables)

        XCTAssertEqual(snapshots.count, 1, "CombineLatest must emit the current state on subscribe")
        XCTAssertEqual(snapshots.last?.isGloballyEnabled, model.isGloballyEnabled)
        XCTAssertEqual(snapshots.last?.isTemporarilyPaused, false)

        let countBeforeNoOp = snapshots.count
        model.setGloballyEnabled(model.isGloballyEnabled)
        XCTAssertEqual(snapshots.count, countBeforeNoOp, "a same-value write must not re-emit")

        model.setGloballyEnabled(!model.isGloballyEnabled)
        XCTAssertEqual(snapshots.count, countBeforeNoOp + 1)
        XCTAssertEqual(snapshots.last?.isGloballyEnabled, model.isGloballyEnabled)

        model.pauseSuggestions(for: .indefinitely)
        XCTAssertEqual(snapshots.last?.isTemporarilyPaused, true)

        model.enableCotabby()
        XCTAssertEqual(snapshots.last?.isTemporarilyPaused, false)
        XCTAssertTrue(model.isGloballyEnabled)

        // A custom-range edit flows into the snapshot pre-clamped.
        model.setUsingCustomWordCountRange(true)
        model.setCustomWordCountRange(low: 2, high: 200)
        XCTAssertEqual(snapshots.last?.customWordCountRange, SuggestionWordRange(lowWords: 2, highWords: 50))
        XCTAssertEqual(snapshots.last?.isUsingCustomWordCountRange, true)

        // The fourth grouped publisher must map to the matching snapshot field.
        XCTAssertEqual(snapshots.last?.isLowPowerModeAutoDisableEnabled, false)
        model.setLowPowerModeAutoDisableEnabled(true)
        XCTAssertEqual(snapshots.last?.isLowPowerModeAutoDisableEnabled, true)
    }

    func test_snapshot_reflectsDisabledBundlesAndExtendedContext() {
        let model = makeModel()
        model.disableApplication(bundleIdentifier: "com.example.app", displayName: "Example")
        model.setExtendedContext("context body")

        let snapshot = model.snapshot
        XCTAssertEqual(snapshot.disabledAppBundleIdentifiers, ["com.example.app"])
        XCTAssertEqual(snapshot.extendedContext, "context body")
    }

    /// `snapshotPublisher` rebuilds the snapshot from a deeply nested `CombineLatest` tuple while
    /// `snapshot` reads the properties directly. Mixed true/false values inside each tuple group mean
    /// a swapped destructuring binding produces a mismatch here instead of shipping silently.
    func test_snapshotPublisher_matchesDirectSnapshotAfterEveryGroupedFieldChanges() throws {
        let model = makeModel()
        var latest: SuggestionSettingsSnapshot?
        let subscription = model.snapshotPublisher.sink { latest = $0 }
        defer { subscription.cancel() }

        model.selectEngine(.appleIntelligence)
        model.selectWordCountPreset(.fourToSeven)
        model.disableApplication(bundleIdentifier: "com.example.blocked", displayName: "Blocked")
        model.pauseSuggestions(for: .indefinitely)
        model.setClipboardContextEnabled(true)
        model.setFastModeEnabled(false)
        model.setMirrorPreference(.alwaysMirror)
        model.setSuppressCompletionsOnTypo(true)
        model.setOfferTypoCorrections(false)
        model.setAutomaticallyFixTypos(true)
        model.setUserName("Ada")
        model.addRule("Be brief")
        model.addLanguage("German")
        model.setSpellingDictionary(.german, enabled: true)
        model.setMultiLineEnabled(true)
        model.setSuggestWithinWords(false)
        model.setShowFollowingWords(true)
        model.setSuppressedTriggerPrefixes(["@", "#"])
        model.setAutoAcceptTrailingPunctuation(false)
        model.setAddSpaceAfterAccept(true)
        model.setStreamSuggestionsWhileGenerating(true)
        model.setPredictAheadWhileTyping(false)
        model.setAcceptanceGranularity(.phrase)
        model.setDoubleTapFullAcceptance()
        model.setPerAppFullAcceptKey(bundleIdentifier: "com.example.own", displayName: "Own",
                                     keyCode: 50, modifiers: [], label: "`")
        model.setExtendedContext("notes")
        model.setSuggestInIntegratedTerminals(true)
        model.setSuggestInGhostty(true)
        model.setSurfaceContextEnabled(false)
        model.setLowPowerModeAutoDisableEnabled(true)
        model.setUsingCustomWordCountRange(true)
        model.setCustomWordCountRange(low: 3, high: 9)

        let published = try XCTUnwrap(latest)
        XCTAssertEqual(published, model.snapshot)

        XCTAssertEqual(published.selectedEngine, .appleIntelligence)
        XCTAssertEqual(published.selectedWordCountPreset, .fourToSeven)
        XCTAssertEqual(published.disabledAppBundleIdentifiers, ["com.example.blocked"])
        XCTAssertEqual(published.isGloballyEnabled, true)
        XCTAssertEqual(published.isTemporarilyPaused, true)
        XCTAssertEqual(published.isClipboardContextEnabled, true)
        XCTAssertEqual(published.isFastModeEnabled, false)
        XCTAssertEqual(published.mirrorPreference, .alwaysMirror)
        XCTAssertEqual(published.suppressCompletionsOnTypo, true)
        XCTAssertEqual(published.offerTypoCorrections, false)
        XCTAssertEqual(published.automaticallyFixTypos, true)
        XCTAssertEqual(published.userName, "Ada")
        XCTAssertEqual(published.customRules, ["Be brief"])
        XCTAssertEqual(published.responseLanguages, LanguageCatalog.defaultLanguages + ["German"])
        XCTAssertEqual(published.enabledSpellingDictionaryCodes, ["en", "de"])
        XCTAssertEqual(published.isMultiLineEnabled, true)
        XCTAssertEqual(published.suggestWithinWords, false)
        XCTAssertEqual(published.showFollowingWords, true)
        XCTAssertEqual(published.suppressedTriggerPrefixes, ["@", "#"])
        XCTAssertEqual(published.autoAcceptTrailingPunctuation, false)
        XCTAssertEqual(published.addSpaceAfterAccept, true)
        XCTAssertEqual(published.streamSuggestionsWhileGenerating, true)
        XCTAssertEqual(published.predictAheadWhileTyping, false)
        XCTAssertEqual(published.acceptanceGranularity, .phrase)
        XCTAssertEqual(published.doubleTapAcceptsEntireSuggestion, true)
        XCTAssertEqual(published.fullAcceptanceOverrideBundleIdentifiers, ["com.example.own"])
        XCTAssertEqual(published.extendedContext, "notes")
        XCTAssertEqual(published.suggestInIntegratedTerminals, true)
        XCTAssertEqual(published.suggestInGhostty, true)
        XCTAssertEqual(published.isSurfaceContextEnabled, false)
        XCTAssertEqual(published.isLowPowerModeAutoDisableEnabled, true)
        XCTAssertEqual(published.isUsingCustomWordCountRange, true)
        XCTAssertEqual(published.customWordCountRange, SuggestionWordRange(lowWords: 3, highWords: 9))
    }

    func test_invertedGhostFontBoundsOnDiskAreRepairedOnLoad() {
        // The two bounds are separate UserDefaults keys written one at a time, so a crash between
        // the writes can persist floor > ceiling. Loading that pair unrepaired would hand
        // GhostFontSizeLimits an inverted range, where the floor silently overrides the ceiling.
        defaults.set(40.0, forKey: "cotabbyGhostFontSizeFloor")
        defaults.set(16.0, forKey: "cotabbyGhostFontSizeCeiling")

        let model = makeModel()

        XCTAssertLessThanOrEqual(model.ghostFontSizeFloor, model.ghostFontSizeCeiling)
    }
}

/// Works like the in-memory store, except that the chosen steps fail: an intermittent Keychain.
@MainActor
final class FlakyCredentialStore: OpenAICompatibleCredentialStoring {
    enum Step { case readKey, saveKey, readLegacy, deleteLegacy, saveOwner, readApproval, saveApproval }

    private let base: InMemoryOpenAICompatibleCredentialStore
    var failing: Set<Step> = []
    var error: Error = URLError(.userAuthenticationRequired)
    private(set) var keyReadCount = 0
    var undeletableProvider: OpenAICompatibleProvider?

    init(legacyAPIKey: String? = nil, approvedOriginRecord: String? = nil) {
        base = InMemoryOpenAICompatibleCredentialStore(
            legacyAPIKey: legacyAPIKey, approvedOriginRecord: approvedOriginRecord
        )
    }

    // Explicit for the same Xcode 26.0–26.3 isolated-deinit bug as the production stores.
    deinit {}

    private func attempt(_ step: Step) throws {
        if failing.contains(step) { throw error }
    }

    func readAPIKey(for provider: OpenAICompatibleProvider) throws -> OpenAICompatibleSavedAPIKey? {
        keyReadCount += 1
        try attempt(.readKey)
        return try base.readAPIKey(for: provider)
    }
    func saveAPIKey(_ apiKey: OpenAICompatibleSavedAPIKey, for provider: OpenAICompatibleProvider) throws {
        try attempt(.saveKey)
        try base.saveAPIKey(apiKey, for: provider)
    }
    func deleteAPIKey(for provider: OpenAICompatibleProvider) throws {
        if provider == undeletableProvider { throw URLError(.userAuthenticationRequired) }
        try base.deleteAPIKey(for: provider)
    }
    func readLegacyAPIKey() throws -> String? {
        try attempt(.readLegacy)
        return try base.readLegacyAPIKey()
    }
    func deleteLegacyAPIKey() throws {
        try attempt(.deleteLegacy)
        try base.deleteLegacyAPIKey()
    }
    func readLegacyAPIKeyOwnerRecord() throws -> String? { try base.readLegacyAPIKeyOwnerRecord() }
    func saveLegacyAPIKeyOwnerRecord(_ record: String) throws {
        try attempt(.saveOwner)
        try base.saveLegacyAPIKeyOwnerRecord(record)
    }
    func readApprovedOriginRecord() throws -> String? {
        try attempt(.readApproval)
        return try base.readApprovedOriginRecord()
    }
    func saveApprovedOriginRecord(_ record: String) throws {
        try attempt(.saveApproval)
        try base.saveApprovedOriginRecord(record)
    }
}

/// Fails every approval read, standing in for a locked or denied Keychain.
@MainActor
private final class UnreadableApprovalCredentialStore: OpenAICompatibleCredentialStoring {
    private(set) var savedRecords: [String] = []

    // Explicit for the same Xcode 26.0–26.3 isolated-deinit bug as the production stores.
    deinit {}

    func readAPIKey(for provider: OpenAICompatibleProvider) throws -> OpenAICompatibleSavedAPIKey? { nil }
    func saveAPIKey(_ apiKey: OpenAICompatibleSavedAPIKey, for provider: OpenAICompatibleProvider) throws {}
    func deleteAPIKey(for provider: OpenAICompatibleProvider) throws {}
    func readLegacyAPIKey() throws -> String? { nil }
    func deleteLegacyAPIKey() throws {}
    func readLegacyAPIKeyOwnerRecord() throws -> String? { nil }
    func saveLegacyAPIKeyOwnerRecord(_ record: String) throws {}
    func readApprovedOriginRecord() throws -> String? { throw URLError(.userAuthenticationRequired) }
    func saveApprovedOriginRecord(_ record: String) throws { savedRecords.append(record) }
}
