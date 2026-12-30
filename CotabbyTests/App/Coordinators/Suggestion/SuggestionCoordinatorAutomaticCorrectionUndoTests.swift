import XCTest
@testable import Cotabby

/// Backspace after an automatic fix, played through the real coordinator against a simulated app.
/// The rules themselves are pinned in `AutomaticCorrectionUndoTests`; these tests cover the wiring:
/// which events reach them, what is sent to the app, and what is remembered afterwards.
@MainActor
final class SuggestionCoordinatorAutomaticCorrectionUndoTests: SuggestionCoordinatorRigTestCase {
    /// A one-field app. It handles a key only after Cotabby's event tap has reported it, applies
    /// replacements to its own text, and publishes that text when Cotabby reads the field.
    @MainActor
    private final class SimulatedApp {
        let rig: CoordinatorRig
        var text: String
        var appliesReplacements = true
        /// While false the app handles keys and edits but shows none of it yet.
        var publishesText = true
        var keyboard = AutomaticCorrectionUndo.Keyboard(isBackspaceHeld: false, keyDownCount: 0)
        private var publishedText: String?

        init(rig: CoordinatorRig, text: String) {
            self.rig = rig
            self.text = text
            rig.focusProvider.onRefresh = { [unowned self] in publish() }
            rig.inserter.onReplace = { [unowned self] count, replacement in
                guard appliesReplacements else { return }
                self.text = String(self.text.dropLast(count)) + replacement
            }
            rig.coordinator.keyboardStateProvider = { [unowned self] in keyboard }
        }

        func press(_ characters: String) {
            report(CotabbyTestFixtures.inputEvent(kind: .textMutation, characters: characters))
            text += characters
        }

        func pressBackspace(flags: CGEventFlags = [], deleting count: Int = 1) {
            report(CotabbyTestFixtures.inputEvent(kind: .textMutation, keyCode: 51, flags: flags))
            text = String(text.dropLast(count))
        }

        /// `InputMonitor` goes by key code, so it calls Command-Z on a German keyboard a dismissal.
        func pressCommandZ(restoring earlierText: String, onGermanKeyboard: Bool = false) {
            report(CotabbyTestFixtures.inputEvent(
                kind: onGermanKeyboard ? .dismissal : .shortcutMutation, keyCode: onGermanKeyboard ? 16 : 6,
                characters: "z", flags: .maskCommand
            ))
            text = earlierText
        }

        func publish() {
            guard publishesText, text != publishedText else { return }
            publishedText = text
            rig.publishFocusedInput(CotabbyTestFixtures.focusedInputSnapshot(precedingText: text))
        }

        private func report(_ event: CapturedInputEvent) {
            keyboard = .init(isBackspaceHeld: keyboard.isBackspaceHeld, keyDownCount: keyboard.keyDownCount + 1)
            _ = rig.coordinator.handleInputEvent(event)
        }
    }

    func testBackspaceAfterAFixBringsTheWordBackAndSpaceKeepsIt() async {
        await assertBackspaceBringsTheWordBackAndSpaceKeepsIt(engine: .openAICompatible)
    }

    /// An on-device engine also prepares the words after the fix, which must not outlive the fix.
    func testTakingAFixBackAlsoDropsTheContinuationPreparedForIt() async {
        await assertBackspaceBringsTheWordBackAndSpaceKeepsIt(engine: .llamaOpenSource)
    }

    private func assertBackspaceBringsTheWordBackAndSpaceKeepsIt(engine: SuggestionEngineKind) async {
        let app = await appWithFixedTypo(engine: engine)
        XCTAssertEqual(app.text, "Please receive ")

        app.pressBackspace()
        await waitUntil { app.text == "Please recieve" }
        XCTAssertNil(app.rig.coordinator.preparedContinuation)
        XCTAssertEqual(app.rig.inserter.replacements.last?.deleteCount, 7)
        XCTAssertEqual(app.rig.inserter.targets.last?.keyDownCount, app.keyboard.keyDownCount)
        XCTAssertEqual(app.rig.settingsProvider.keptSpellings, [], "nothing is kept until the user goes on")
        await waitUntil { app.rig.focusProvider.snapshot.context?.precedingText == "Please recieve" }

        app.press(" ")
        XCTAssertEqual(app.rig.settingsProvider.keptSpellings, [], "the app may use the space for something else")
        app.publish()
        XCTAssertEqual(app.rig.settingsProvider.keptSpellings, ["recieve"])
        await waitUntil { app.rig.engine.requests.last?.prefixText == "Please recieve " }

        // Left alone everywhere from now on, not only in this place.
        app.press("it and Recieve ")
        await waitUntil { app.rig.engine.requests.last?.prefixText == "Please recieve it and Recieve " }
        XCTAssertEqual(app.rig.inserter.replacements.count, 2)
        XCTAssertEqual(app.text, "Please recieve it and Recieve ")
    }

    func testACommaAfterBackspaceDoesNotKeepTheWord() async {
        let app = await appWithFixedTypo()
        app.pressBackspace()
        await waitUntil { app.rig.focusProvider.snapshot.context?.precedingText == "Please recieve" }
        app.press(",")
        app.press(" ")
        await waitUntil { app.rig.focusProvider.snapshot.context?.precedingText == "Please recieve, " }
        XCTAssertEqual(app.rig.settingsProvider.keptSpellings, [])
        XCTAssertEqual(app.rig.inserter.replacements.count, 2)
    }

    /// Each key cancels the prediction that the previous one scheduled, so the typo gate never runs here.
    func testTypingOnWithoutAPauseStillKeepsTheWord() async {
        for onGermanKeyboard in [false, true] {
            let app = await appWithFixedTypo()
            app.pressCommandZ(restoring: "Please recieve ", onGermanKeyboard: onGermanKeyboard)
            app.press("i")
            app.publish()
            assertOnlyTheFixWasSent(to: app, leaving: "Please recieve i", keeping: ["recieve"])
        }
    }

    func testBackspaceBeforeASlowAppShowsTheFixStillBringsTheWordBack() async {
        let app = await appWithFixedTypo(publishesText: false)
        app.pressBackspace()
        app.rig.publishFocusedInput(CotabbyTestFixtures.focusedInputSnapshot(precedingText: "Please receive "))
        app.publishesText = true
        await waitUntil { app.text == "Please recieve" }
        XCTAssertEqual(app.rig.inserter.replacements.last?.deleteCount, 7)
    }

    func testHoldingBackspaceDeletesLikeBefore() async {
        let app = await appWithFixedTypo()
        app.keyboard = .init(isBackspaceHeld: true, keyDownCount: app.keyboard.keyDownCount)
        app.pressBackspace()
        await waitUntil { app.rig.focusProvider.snapshot.context?.precedingText == "Please receive" }
        try? await Task.sleep(nanoseconds: 60_000_000)
        app.pressBackspace()
        app.pressBackspace()
        app.keyboard = .init(isBackspaceHeld: false, keyDownCount: app.keyboard.keyDownCount)
        await waitUntil { app.rig.engine.requests.last?.prefixText == "Please recei" }
        assertOnlyTheFixWasSent(to: app, leaving: "Please recei")
    }

    func testTypingOnAfterBackspaceKeepsTheFix() async {
        let app = await appWithFixedTypo()
        app.pressBackspace()
        app.press("d")
        await waitUntil { app.rig.engine.requests.last?.prefixText == "Please received" }
        assertOnlyTheFixWasSent(to: app, leaving: "Please received")
    }

    func testOptionBackspaceIsLeftToTheApp() async {
        let app = await appWithFixedTypo()
        app.pressBackspace(flags: .maskAlternate, deleting: 8)
        await waitUntil { app.rig.engine.requests.last?.prefixText == "Please " }
        assertOnlyTheFixWasSent(to: app, leaving: "Please ")
    }

    func testAClickAfterTheFixLeavesBackspaceToTheApp() async {
        let app = await appWithFixedTypo()
        app.rig.coordinator.handlePointerDown()
        app.pressBackspace()
        await waitUntil { app.rig.engine.requests.last?.prefixText == "Please receive" }
        assertOnlyTheFixWasSent(to: app, leaving: "Please receive")
    }

    func testAnAppThatIgnoresTheFixKeepsItsText() async {
        let app = await appWithFixedTypo(appliesReplacements: false)
        app.pressBackspace()
        await waitUntil { app.rig.engine.requests.last?.prefixText == "Please recieve" }
        assertOnlyTheFixWasSent(to: app, leaving: "Please recieve")

        app.press(" ")
        await waitUntil { app.rig.overlayController.hideReasons.contains { $0.contains("undid this automatic correction") } }
        assertOnlyTheFixWasSent(to: app, leaving: "Please recieve ")
    }

    func testARefusedEditLeavesTheDeletedSpaceAndPredictsAsBefore() async {
        let app = await appWithFixedTypo()
        app.rig.inserter.shouldInsert = false
        app.pressBackspace()
        await waitUntil { app.rig.engine.requests.last?.prefixText == "Please receive" }
        XCTAssertEqual(app.rig.inserter.replacements.count, 2, "one fix and one refused attempt, not repeated")
        XCTAssertEqual(app.text, "Please receive")

        app.press(" ")
        app.publish()
        XCTAssertEqual(app.rig.settingsProvider.keptSpellings, [])
    }

    func testCommandZAfterAFixKeepsTheWordEverywhere() async {
        let app = await appWithFixedTypo()
        app.pressCommandZ(restoring: "Please recieve ")
        await waitUntil { app.rig.settingsProvider.keptSpellings == ["recieve"] }
        await waitUntil { app.rig.engine.requests.last?.prefixText == "Please recieve " }

        app.press("it and recieve ")
        await waitUntil { app.rig.engine.requests.last?.prefixText == "Please recieve it and recieve " }
        assertOnlyTheFixWasSent(to: app, leaving: "Please recieve it and recieve ", keeping: ["recieve"])
    }

    func testAKeptWordIsNeitherOfferedNorHidesSuggestionsWithAutomaticFixesOff() async {
        let rig = makeRig(text: "Please recieve ", automaticallyFixTypos: false)
        rig.settingsProvider.keepSpelling("recieve")
        rig.coordinator.schedulePrediction()
        await waitUntil { rig.interactionState.activeSession != nil }
        XCTAssertEqual(rig.engine.requests.last?.prefixText, "Please recieve ")
        XCTAssertEqual(rig.interactionState.activeSession?.kind.isCorrection, false)
        XCTAssertTrue(rig.inserter.replacements.isEmpty)
    }

    // MARK: - Helpers

    private func makeRig(
        text: String, automaticallyFixTypos: Bool, engine: SuggestionEngineKind = .openAICompatible
    ) -> CoordinatorRig {
        let rig = retained(makeCoordinatorRig(
            snapshot: CotabbyTestFixtures.focusedInputSnapshot(precedingText: text),
            settingsSnapshot: CotabbyTestFixtures.settingsSnapshot(
                selectedEngine: engine, debounceMilliseconds: 1, suppressCompletionsOnTypo: true,
                offerTypoCorrections: !automaticallyFixTypos, automaticallyFixTypos: automaticallyFixTypos
            )
        ))
        rig.coordinator.symSpellCorrector.loadForTesting(contents: "receive 100\n")
        return rig
    }

    /// Runs one automatic fix of `recieve` and waits until Cotabby has read its result.
    private func appWithFixedTypo(
        appliesReplacements: Bool = true, publishesText: Bool = true, engine: SuggestionEngineKind = .openAICompatible
    ) async -> SimulatedApp {
        let rig = makeRig(text: "Please recieve ", automaticallyFixTypos: true, engine: engine)
        let app = TestLifetime.retain(SimulatedApp(rig: rig, text: "Please recieve "))
        app.appliesReplacements = appliesReplacements
        app.publishesText = publishesText
        rig.coordinator.schedulePrediction()
        await waitUntil { !rig.inserter.replacements.isEmpty }
        if appliesReplacements, publishesText {
            await waitUntil { rig.focusProvider.snapshot.context?.precedingText == "Please receive " }
        } else {
            let refreshes = rig.focusProvider.refreshCount
            await waitUntil { rig.focusProvider.refreshCount > refreshes + 1 }
        }
        return app
    }

    private func assertOnlyTheFixWasSent(
        to app: SimulatedApp, leaving text: String, keeping words: [String] = [], line: UInt = #line
    ) {
        XCTAssertEqual(app.rig.inserter.replacements.map(\.text), ["receive "], line: line)
        XCTAssertEqual(app.text, text, line: line)
        XCTAssertEqual(app.rig.settingsProvider.keptSpellings, words, line: line)
    }
}
