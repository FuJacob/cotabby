import XCTest
@testable import Cotabby

/// Deterministic interaction replays exercise the production coordinator with synthetic focus
/// and engine boundaries. They cover what isolated model accuracy misses: correction eligibility,
/// transient bad ghosts, exact insertion, dismissal/cache reuse, and cancelled delayed display.
@MainActor
final class SuggestionCoordinatorWordCompletionTests: SuggestionCoordinatorRigTestCase {
    func testMissingSpacePredictionAppearsAndAcceptsWithoutAnotherGeneration() async {
        for streaming in [false, true] {
            let rig = retained(makeCoordinatorRig(
                snapshot: CotabbyTestFixtures.focusedInputSnapshot(precedingText: "predictions come up"),
                settingsSnapshot: CotabbyTestFixtures.settingsSnapshot(
                    debounceMilliseconds: 1, streamSuggestionsWhileGenerating: streaming)))
            defer { rig.coordinator.stop() }
            rig.engine.partialTexts = streaming ? ["and it takes time "] : []
            rig.engine.resultProvider = { request in
                .init(generation: request.generation, rawText: "and it takes time",
                      text: "and it takes time", latency: 0.01)
            }
            rig.coordinator.schedulePrediction()
            await waitUntil { if case .ready = rig.coordinator.state { return true }; return false }
            XCTAssertEqual(rig.interactionState.activeSession?.fullText, " and it takes time")
            XCTAssertTrue(rig.overlayController.shownTexts.allSatisfy { $0.hasPrefix(" and") })
            XCTAssertTrue(rig.coordinator.acceptCurrentSuggestion())
            XCTAssertEqual(rig.inserter.insertedChunks, [" and"])
            XCTAssertEqual(rig.interactionState.activeSession?.remainingText, " it takes time")
            XCTAssertEqual(rig.engine.requests.count, 1)
        }
    }

    func testPausingAfterEveryLetterCompletesWithoutReplacingTypedText() async {
        for word in ["because", "schedule", "recommend"] {
            for count in 1..<word.count {
                let prefix = String(word.prefix(count))
                let rig = retained(makeCoordinatorRig(
                    snapshot: CotabbyTestFixtures.focusedInputSnapshot(precedingText: "Please " + prefix),
                    settingsSnapshot: CotabbyTestFixtures.settingsSnapshot(debounceMilliseconds: 1,
                        suppressCompletionsOnTypo: true, offerTypoCorrections: true)))
                let suffix = String(word.dropFirst(count))
                rig.engine.resultProvider = { request in
                    let text = request.prefixText.hasSuffix(" ") ? "" : suffix
                    return .init(generation: request.generation, rawText: text, text: text, latency: 0.01)
                }
                rig.coordinator.schedulePrediction()
                await waitUntil("No word completion for \(prefix)") { rig.interactionState.activeSession != nil }
                XCTAssertEqual(rig.engine.requests.filter { $0.prefixText == "Please " + prefix }.count, 1, prefix)
                XCTAssertTrue(rig.engine.requests.dropFirst().allSatisfy { $0.prefixText == "Please " + word + " " })
                XCTAssertEqual(rig.interactionState.activeSession?.kind, .continuation, prefix)
                XCTAssertEqual(rig.interactionState.activeSession?.remainingText, suffix, prefix)
                XCTAssertTrue(rig.inserter.replacements.isEmpty, prefix)
                rig.coordinator.stop()
            }
        }
    }

    func testMalformedStreamNeverAppearsAndLocalFallbackAcceptsOnlyMissingLetters() async {
        let rig = retained(makeCoordinatorRig(snapshot: CotabbyTestFixtures.focusedInputSnapshot(precedingText: "Please schedu"),
            settingsSnapshot: CotabbyTestFixtures.settingsSnapshot(debounceMilliseconds: 1, streamSuggestionsWhileGenerating: true)))
        rig.coordinator.symSpellCorrector.loadForTesting(contents: "schedule 100\nscheduled 5\n")
        rig.engine.partialTexts = [" schedule", " schedule a meeting"]
        rig.engine.resultProvider = { request in
            let text = request.prefixText == "Please schedule " ? "a meeting" : " schedule a meeting"
            return .init(generation: request.generation, rawText: text, text: text, latency: 0.01)
        }
        rig.coordinator.schedulePrediction()
        await waitUntil { rig.interactionState.activeSession != nil }
        XCTAssertEqual(rig.overlayController.shownTexts, ["le"])
        XCTAssertTrue(rig.coordinator.acceptCurrentSuggestion())
        XCTAssertEqual(rig.inserter.insertedChunks, ["le"])
        XCTAssertTrue(rig.inserter.replacements.isEmpty)
    }

    /// A completion keeps the typed letters, so `приві` must finish from the Ukrainian list even
    /// after a Russian sentence. Corrections pick Russian here, because their word may be a typo.
    func testWordEndingComesFromADictionaryThatHasTheTypedLetters() {
        let rig = retained(makeCoordinatorRig(
            settingsSnapshot: CotabbyTestFixtures.settingsSnapshot(enabledSpellingDictionaryCodes: ["ru", "uk"])))
        defer { rig.coordinator.stop() }
        rig.coordinator.symSpellCorrector.loadForTesting(contents: "привет 100\n", language: .russian)
        rig.coordinator.symSpellCorrector.loadForTesting(contents: "привіт 100\n", language: .ukrainian)
        let context = CotabbyTestFixtures.focusedInputContext(precedingText: "Мы были дома. приві")
        XCTAssertEqual(rig.coordinator.localWordCompletion(context: context), "т")
    }

    /// "42" tells Natural Language nothing, so in the next tests only the keyboard layout can choose.
    func testTurkishLayoutDoesNotHideAGlossaryWord() {
        let rig = retained(makeCoordinatorRig(settingsSnapshot: CotabbyTestFixtures.settingsSnapshot(
            extendedContext: "itemizer", enabledSpellingDictionaryCodes: ["en", "tr"])))
        defer { rig.coordinator.stop() }
        rig.coordinator.keyboardLanguageProvider = { .turkish }
        let context = CotabbyTestFixtures.focusedInputContext(precedingText: "42 Ite")
        XCTAssertEqual(rig.coordinator.localWordCompletion(context: context), "mizer")
    }

    /// The session on screen is filed in the cache by the edit that follows a layout switch, so the
    /// switch is made first here: that late entry must not come back either.
    func testAWordEndingFromTheOldLayoutIsNotRestoredAfterASwitch() async {
        let rig = retained(makeCoordinatorRig(snapshot: CotabbyTestFixtures.focusedInputSnapshot(precedingText: "42 gard"),
            settingsSnapshot: CotabbyTestFixtures.settingsSnapshot(debounceMilliseconds: 1,
                enabledSpellingDictionaryCodes: ["en", "fr"])))
        defer { rig.coordinator.stop() }
        rig.coordinator.symSpellCorrector.loadForTesting(contents: "garden 100\n", language: .english)
        rig.coordinator.symSpellCorrector.loadForTesting(contents: "gardien 100\n", language: .french)
        rig.engine.resultProvider = { request in
            .init(generation: request.generation, rawText: "", text: "", latency: 0.01)
        }
        rig.coordinator.keyboardLanguageProvider = { .english }
        rig.coordinator.schedulePrediction()
        await waitUntil { rig.interactionState.activeSession?.fullText == "en" }

        rig.coordinator.keyboardLanguageProvider = { .french }
        rig.coordinator.invalidateActiveSuggestion(reason: "Test edit")
        rig.coordinator.schedulePrediction()
        await waitUntil { rig.interactionState.activeSession != nil }
        XCTAssertEqual(rig.interactionState.activeSession?.fullText, "ien")
    }

    /// With one dictionary the layout decides nothing, so switching it keeps the cached suggestions.
    func testSwitchingLayoutsKeepsTheCacheWhenOneDictionaryIsEnabled() {
        let rig = retained(makeCoordinatorRig())
        defer { rig.coordinator.stop() }
        rig.coordinator.suggestionAnchorCache.record(identityKey: 1, precedingText: "Hello", fullText: " world")
        for layout in [SpellingDictionaryLanguage.english, .ukrainian] {
            rig.coordinator.keyboardLanguageProvider = { layout }
            rig.coordinator.dropCachedSuggestionsIfKeyboardLanguageChanged()
            XCTAssertEqual(rig.coordinator.suggestionAnchorCache.remainder(identityKey: 1, precedingText: "Hello"), " world")
        }
    }

    /// A layout guess may be offered but never applied: the user may be typing English on a French layout.
    /// With automatic fixing on, Space applies a fix, but a word ended by punctuation is still only offered.
    func testTheLayoutChoosesADictionaryOnlyForCorrectionsTheUserConfirms() {
        for automatic in [false, true] {
            let rig = retained(makeCoordinatorRig(settingsSnapshot: CotabbyTestFixtures.settingsSnapshot(
                suppressCompletionsOnTypo: true, offerTypoCorrections: true, automaticallyFixTypos: automatic)))
            rig.coordinator.keyboardLanguageProvider = { .french }
            XCTAssertEqual(rig.coordinator.keyboardLanguageForCorrection(precedingText: "42 gardn "),
                           automatic ? nil : SpellingDictionaryLanguage.french)
            for offered in ["42 gardn,", "42 gardn, "] {
                XCTAssertEqual(rig.coordinator.keyboardLanguageForCorrection(precedingText: offered), .french, offered)
            }
            rig.coordinator.stop()
        }
    }

    func testDismissedSuggestionDoesNotReturnFromCacheOrRegeneration() async {
        let rig = retained(makeCoordinatorRig())
        rig.coordinator.schedulePrediction()
        await waitUntil { rig.interactionState.activeSession != nil }
        _ = rig.coordinator.handleInputEvent(CotabbyTestFixtures.inputEvent(kind: .dismissal))
        XCTAssertNil(rig.interactionState.activeSession)
        rig.coordinator.schedulePrediction()
        await waitUntil { rig.engine.requests.count == 2 && rig.coordinator.state == .idle }
        XCTAssertEqual(rig.overlayController.shownTexts, [" world"])
    }

    func testShortPrefixKeepsFollowingWordsAfterAcceptingWordEnding() async {
        let rig = retained(makeCoordinatorRig(snapshot: CotabbyTestFixtures.focusedInputSnapshot(precedingText: "I want to b")))
        rig.engine.resultProvider = { request in
            .init(generation: request.generation, rawText: "uild a spaceship", text: "uild a spaceship", latency: 0.01)
        }
        rig.coordinator.schedulePrediction()
        await waitUntil { rig.interactionState.activeSession != nil }
        XCTAssertEqual(rig.interactionState.activeSession?.fullText, "uild a spaceship")
        XCTAssertTrue(rig.coordinator.acceptCurrentSuggestion())
        XCTAssertEqual(rig.inserter.insertedChunks, ["uild"])
        XCTAssertEqual(rig.interactionState.activeSession?.remainingText, " a spaceship")
        XCTAssertEqual(rig.engine.requests.count, 1, "The following words were already generated.")
    }

    func testBoundaryPreferenceWaitsThenGeneratesAfterSpace() async {
        let rig = retained(makeCoordinatorRig(snapshot: CotabbyTestFixtures.focusedInputSnapshot(precedingText: "Hello"),
            settingsSnapshot: CotabbyTestFixtures.settingsSnapshot(debounceMilliseconds: 1, suggestWithinWords: false)))
        rig.coordinator.schedulePrediction()
        await waitUntil { rig.coordinator.state == .idle }
        XCTAssertTrue(rig.engine.requests.isEmpty)
        XCTAssertTrue(rig.overlayController.shownTexts.isEmpty)

        publishText("Hello ", in: rig)
        rig.coordinator.schedulePrediction()
        await waitUntil { rig.interactionState.activeSession != nil }
        XCTAssertEqual(rig.engine.requests.map(\.prefixText), ["Hello "])
    }

    func testBoundaryPreferencePreservesVisibleTailThroughTypingAndRefresh() async {
        let rig = retained(makeCoordinatorRig(snapshot: CotabbyTestFixtures.focusedInputSnapshot(precedingText: "Hello "),
            settingsSnapshot: CotabbyTestFixtures.settingsSnapshot(debounceMilliseconds: 1, suggestWithinWords: false)))
        let context = rig.interactionState.materializeContext(from: rig.focusProvider.snapshot.context!)
        _ = rig.interactionState.startSession(fullText: "world again", liveContext: context, latency: 0.01)
        rig.overlayController.showSuggestion("world again", geometry: CotabbyTestFixtures.overlayGeometry())

        _ = rig.coordinator.handleInputEvent(CotabbyTestFixtures.inputEvent(kind: .textMutation, characters: "w"))
        publishText("Hello w", in: rig)
        rig.coordinator.schedulePrediction()
        await waitUntil {
            rig.coordinator.state == .ready && rig.interactionState.activeSession?.remainingText == "orld again"
        }
        XCTAssertTrue(rig.engine.requests.isEmpty)
    }

    /// The second Tab lands while the corrected word is still publishing: no session exists, the
    /// overlay is hidden, and the next words are only a prefetch. It is owned (focus stays in the
    /// field) but does not accept them; they are first presented when the publish lands, and the
    /// next press, made with them on screen, accepts the first word.
    func testAcceptedCorrectionWaitsForPublishedTextAndSwallowsTheRapidTab() async {
        let rig = retained(makeCoordinatorRig(snapshot: CotabbyTestFixtures.focusedInputSnapshot(precedingText: "Please recieve "),
            settingsSnapshot: CotabbyTestFixtures.settingsSnapshot(debounceMilliseconds: 1,
                suggestWithinWords: false, suppressCompletionsOnTypo: true, offerTypoCorrections: true)))
        let context = rig.interactionState.materializeContext(from: rig.focusProvider.snapshot.context!)
        _ = rig.interactionState.startSession(fullText: "receive", liveContext: context, latency: 0,
            kind: .correction(typoWord: "recieve"))
        rig.overlayController.showSuggestion("receive", geometry: CotabbyTestFixtures.overlayGeometry())
        rig.engine.resultProvider = { request in
            .init(generation: request.generation, rawText: "the package", text: "the package", latency: 0.01)
        }

        XCTAssertTrue(rig.coordinator.acceptCurrentSuggestion())
        XCTAssertEqual(rig.inserter.replacements.map(\.text), ["receive "])
        XCTAssertTrue(rig.coordinator.acceptCurrentSuggestion(), "Rapid Tab should wait for the continuation.")
        await waitUntil { rig.focusProvider.refreshCount > 0 }
        XCTAssertTrue(rig.engine.requests.allSatisfy { $0.prefixText == "Please receive " },
            "Lookahead must use the corrected word, never stale pre-replacement AX.")
        XCTAssertNil(rig.interactionState.activeSession)

        publishText("Please receive ", in: rig)
        await waitUntil { rig.interactionState.activeSession != nil }
        XCTAssertEqual(rig.engine.requests.map(\.prefixText), ["Please receive "])
        XCTAssertTrue(rig.inserter.insertedChunks.isEmpty, "The held Tab predates the continuation it would accept")
        XCTAssertEqual(rig.overlayController.shownTexts.last, "the package")
        XCTAssertFalse(rig.coordinator.postExhaustionAcceptanceState.isArmed)

        XCTAssertTrue(rig.coordinator.acceptCurrentSuggestion())
        XCTAssertEqual(rig.inserter.insertedChunks, ["the"])
        XCTAssertEqual(rig.interactionState.activeSession?.remainingText, " package")
    }

    func testAXWrapperChurnCannotReapplyAnUnpublishedAutomaticCorrection() async {
        // The endpoint engine prepares no continuation, so only the publication poll guards this edit.
        let rig = retained(makeCoordinatorRig(snapshot: CotabbyTestFixtures.focusedInputSnapshot(precedingText: "Please recieve "),
            settingsSnapshot: CotabbyTestFixtures.settingsSnapshot(selectedEngine: .openAICompatible,
                debounceMilliseconds: 1, suppressCompletionsOnTypo: true, automaticallyFixTypos: true)))
        rig.coordinator.symSpellCorrector.loadForTesting(contents: "receive 100\n")
        rig.coordinator.schedulePrediction()
        await waitUntil { !rig.inserter.replacements.isEmpty }
        XCTAssertNil(rig.coordinator.preparedContinuation)

        // Chromium can recycle the AX wrapper before the replacement publishes. The stale typo is
        // the same edit, so it must not authorize a second replacement ("word " -> "wword ").
        let churned = CotabbyTestFixtures.focusedInputSnapshot(elementIdentifier: "recycled-ax-token",
                                                               precedingText: "Please recieve ")
        rig.setFocusedInput(churned)
        // Outlast the endpoint's debounce, but stay inside the 400 ms publication ceiling so the
        // real publish below is still observed.
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(rig.inserter.replacements.count, 1)

        publishText("Please receive ", in: rig)
        await waitUntil { !rig.engine.requests.isEmpty }
        XCTAssertEqual(rig.engine.requests.map(\.prefixText), ["Please receive "])
        XCTAssertEqual(rig.inserter.replacements.count, 1)
    }

    func testAnUndoneAutomaticCorrectionIsNotAppliedAgain() async {
        let rig = retained(makeCoordinatorRig(snapshot: CotabbyTestFixtures.focusedInputSnapshot(precedingText: "Please recieve "),
            settingsSnapshot: CotabbyTestFixtures.settingsSnapshot(selectedEngine: .openAICompatible,
                debounceMilliseconds: 1, suppressCompletionsOnTypo: true, automaticallyFixTypos: true)))
        rig.coordinator.symSpellCorrector.loadForTesting(contents: "receive 100\n")
        rig.coordinator.schedulePrediction()
        await waitUntil { !rig.inserter.replacements.isEmpty }
        publishText("Please receive ", in: rig)
        await waitUntil { !rig.engine.requests.isEmpty }

        // Command-Z puts the typo back. Waiting for the reason proves the word was judged again and
        // kept, not that the test looked before Cotabby did.
        _ = rig.coordinator.handleInputEvent(CotabbyTestFixtures.inputEvent(kind: .shortcutMutation, keyCode: 6, flags: .maskCommand))
        publishText("Please recieve ", in: rig)
        await waitUntil { rig.overlayController.hideReasons.contains { $0.contains("undid this automatic correction") } }
        XCTAssertEqual(rig.inserter.replacements.count, 1)
        XCTAssertNil(rig.interactionState.activeSession)

        // The same misspelling further on is a new typo and is still fixed.
        publishText("Please recieve it and recieve ", in: rig)
        rig.coordinator.schedulePrediction()
        await waitUntil { rig.inserter.replacements.count == 2 }
    }

    func testTypingAfterAHeldTabKeepsItFromAcceptingTheNextSuggestion() async {
        let rig = retained(makeCoordinatorRig(snapshot: CotabbyTestFixtures.focusedInputSnapshot(precedingText: "Please recieve "),
            settingsSnapshot: CotabbyTestFixtures.settingsSnapshot(debounceMilliseconds: 1,
                suppressCompletionsOnTypo: true, offerTypoCorrections: true)))
        let context = rig.interactionState.materializeContext(from: rig.focusProvider.snapshot.context!)
        _ = rig.interactionState.startSession(fullText: "receive", liveContext: context, latency: 0,
            kind: .correction(typoWord: "recieve"))
        rig.overlayController.showSuggestion("receive", geometry: CotabbyTestFixtures.overlayGeometry())
        rig.engine.resultProvider = { request in
            let text = request.prefixText.hasSuffix("I") ? " love the package" : "the package"
            return .init(generation: request.generation, rawText: text, text: text, latency: 0.01)
        }

        XCTAssertTrue(rig.coordinator.acceptCurrentSuggestion())
        XCTAssertTrue(rig.coordinator.acceptCurrentSuggestion(), "Rapid Tab is held while the continuation regenerates.")
        XCTAssertTrue(rig.coordinator.postExhaustionAcceptanceState.hasHeldPress)

        // The user starts the next word before anything new appears. The held Tab answered the
        // earlier text, so the suggestion for this new text must wait for its own acceptance.
        _ = rig.coordinator.handleInputEvent(CotabbyTestFixtures.inputEvent(kind: .textMutation, characters: "I"))
        XCTAssertFalse(rig.coordinator.postExhaustionAcceptanceState.isArmed)
        publishText("Please receive I", in: rig)
        await waitUntil { rig.interactionState.activeSession != nil }
        XCTAssertEqual(rig.interactionState.activeSession?.remainingText, " love the package")
        XCTAssertTrue(rig.inserter.insertedChunks.isEmpty, "A suggestion the user never saw must not be accepted")
    }

    func testFinalAcceptPredictsFromActualInsertedTrailingSpace() async {
        let rig = retained(makeCoordinatorRig(settingsSnapshot: CotabbyTestFixtures.settingsSnapshot(
            suggestWithinWords: false, addSpaceAfterAccept: true)))
        let context = rig.interactionState.materializeContext(from: rig.focusProvider.snapshot.context!)
        _ = rig.interactionState.startSession(fullText: " world", liveContext: context, latency: 0.01)
        rig.overlayController.showSuggestion(" world", geometry: CotabbyTestFixtures.overlayGeometry())

        XCTAssertTrue(rig.coordinator.acceptCurrentSuggestion())
        XCTAssertEqual(rig.inserter.insertedChunks, [" world "])
        let expected = CotabbyTestFixtures.focusedInputSnapshot(precedingText: "Hello world ")
        XCTAssertEqual(rig.coordinator.speculativeBet.expected?.contentSignature, expected.contentSignature)
        await waitUntil { !rig.engine.requests.isEmpty }
        XCTAssertEqual(rig.engine.requests.first?.prefixText, "Hello world ")
    }

    func testBoundaryPreferenceDoesNotCaptureNextTabWhenFinalAcceptAddsNoSpace() {
        let rig = retained(makeCoordinatorRig(settingsSnapshot: CotabbyTestFixtures.settingsSnapshot(suggestWithinWords: false)))
        let context = rig.interactionState.materializeContext(from: rig.focusProvider.snapshot.context!)
        _ = rig.interactionState.startSession(fullText: " world", liveContext: context, latency: 0.01)
        rig.overlayController.showSuggestion(" world", geometry: CotabbyTestFixtures.overlayGeometry())
        XCTAssertTrue(rig.coordinator.acceptCurrentSuggestion())
        XCTAssertEqual(rig.inserter.insertedChunks, [" world"])
        XCTAssertNil(rig.coordinator.speculativeBet.expected)
        XCTAssertFalse(rig.coordinator.postExhaustionAcceptanceState.isArmed)
        XCTAssertFalse(rig.coordinator.acceptCurrentSuggestion())
    }

    func testCorrectionTimeoutNeverReoffersOrRepeatsAnUnpublishedReplacement() async {
        for automatic in [false, true] {
            let rig = retained(makeCoordinatorRig(snapshot: CotabbyTestFixtures.focusedInputSnapshot(precedingText: "Please recieve "),
                settingsSnapshot: CotabbyTestFixtures.settingsSnapshot(debounceMilliseconds: 1,
                    suppressCompletionsOnTypo: true, offerTypoCorrections: true, automaticallyFixTypos: automatic)))
            rig.coordinator.schedulePrediction()
            if automatic {
                await waitUntil { !rig.inserter.replacements.isEmpty }
            } else {
                await waitUntil { rig.interactionState.activeSession?.kind.isCorrection == true }
                XCTAssertTrue(rig.coordinator.acceptCurrentSuggestion())
                XCTAssertTrue(rig.coordinator.acceptCurrentSuggestion())
            }
            // Keep AX frozen beyond its 400 ms publication ceiling. Neither manual nor automatic
            // correction may interpret this old word as permission to replace it a second time.
            try? await Task.sleep(nanoseconds: 500_000_000)
            XCTAssertEqual(rig.inserter.replacements.count, 1)
            XCTAssertNil(rig.interactionState.activeSession)
            XCTAssertEqual(rig.engine.requests.map(\.prefixText), ["Please receive "])
            // Tab goes back to the host by itself. Waited for, not read at a fixed moment: the window's
            // own backstop is longer than the sleep above, and a busy runner can need all of it.
            await waitUntil { !rig.coordinator.postExhaustionAcceptanceState.isArmed }
            rig.coordinator.stop()
        }
    }

    func testCancellationDuringTypingPausePreventsLatePresentation() async {
        let rig = retained(makeCoordinatorRig(snapshot: CotabbyTestFixtures.focusedInputSnapshot(precedingText: "Please schedu")))
        let context = rig.interactionState.materializeContext(from: rig.focusProvider.snapshot.context!)
        rig.coordinator.typingCadence.record(identityKey: context.focusedInputIdentityKey, characters: "u",
                                            at: ProcessInfo.processInfo.systemUptime)
        let workID = rig.coordinator.currentWorkID
        let task = Task { await rig.coordinator.apply(result: .init(generation: context.generation,
            rawText: "le", text: "le", latency: 0.01), workID: workID) }
        await Task.yield()
        rig.coordinator.cancelPredictionWork()
        await task.value
        XCTAssertTrue(rig.overlayController.shownTexts.isEmpty)
        XCTAssertNil(rig.interactionState.activeSession)
    }

    private func publishText(_ text: String, in rig: CoordinatorRig) {
        rig.setFocusedInput(CotabbyTestFixtures.focusedInputSnapshot(precedingText: text))
    }
}
