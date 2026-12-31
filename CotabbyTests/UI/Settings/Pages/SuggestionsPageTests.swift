import SwiftUI
import XCTest
@testable import Cotabby

@MainActor
final class SuggestionsPageTests: XCTestCase {
    // MARK: - Example and sentence

    func test_theExampleHasAsManyWordsAsChosen() {
        let limits = SuggestionWordRange.minimumWord...SuggestionWordRange.maximumWord
        for low in limits {
            for high in low...limits.upperBound {
                for allowsMoreLines in [true, false] {
                    let example = SuggestionsExample.suggestion(
                        range: SuggestionWordRange(lowWords: low, highWords: high),
                        showsFollowingWords: true, allowsMoreLines: allowsMoreLines
                    )
                    let count = example.split(whereSeparator: \.isWhitespace).count
                    XCTAssertTrue((low...high).contains(count), "\(low)–\(high) showed \(count): \(example)")
                    XCTAssertFalse(example.contains(",."), example)
                }
            }
        }
    }

    func test_theExampleFollowsTheSwitches() {
        let range = SuggestionWordCountPreset.fourToSeven.range
        XCTAssertEqual(
            SuggestionsExample.suggestion(range: range, showsFollowingWords: false, allowsMoreLines: true), "have"
        )
        XCTAssertEqual(
            SuggestionsExample.suggestion(range: range, showsFollowingWords: true, allowsMoreLines: false),
            "have the draft ready for you"
        )
        XCTAssertEqual(
            SuggestionsExample.suggestion(range: range, showsFollowingWords: true, allowsMoreLines: true),
            "have the draft ready.\nTalk soon."
        )
    }

    func test_theSentenceDescribesLengthAndSpelling() throws {
        let settings = try makeServices().settings
        settings.selectLengthChoice(.preset(.fourToSeven))
        settings.setShowFollowingWords(true)
        settings.setMisspellingChoice(.offerFix)
        XCTAssertEqual(sentence(settings), "4–7 words at a time. Offers fixes: recieve → receive")
        settings.setShowFollowingWords(false)
        settings.setMisspellingChoice(.ignore)
        XCTAssertEqual(sentence(settings), "One word at a time. Misspelled words are ignored.")
    }

    // MARK: - Spelling

    func test_aFixedLengthIsOneNumber() throws {
        let settings = try SettingsServicesFixture.make(directory: makeTemporaryDirectory()).settings
        settings.selectLengthChoice(.custom)
        settings.setCustomWordCountRange(low: 5, high: 5)
        XCTAssertEqual(settings.lengthPhrase, "5 words")
        settings.setCustomWordCountRange(low: 5, high: 8)
        XCTAssertEqual(settings.lengthPhrase, "5–8 words")
    }

    func test_everyStoredCombinationShowsWhatItDoes() {
        func choice(_ notices: Bool, _ offers: Bool, _ fixes: Bool) -> MisspellingChoice {
            MisspellingChoice(noticesTypos: notices, offersFixes: offers, fixesAutomatically: fixes)
        }
        for offers in [true, false] {
            for fixes in [true, false] { XCTAssertEqual(choice(false, offers, fixes), .ignore) }
            XCTAssertEqual(choice(true, offers, true), .fix)
        }
        XCTAssertEqual(choice(true, true, false), .offerFix)
        XCTAssertEqual(choice(true, false, false), .stayQuiet)
    }

    func test_choosingAnOutcomeStoresIt() throws {
        let settings = try makeServices().settings
        for first in MisspellingChoice.allCases {
            for second in MisspellingChoice.allCases {
                settings.setMisspellingChoice(first)
                settings.setMisspellingChoice(second)
                XCTAssertEqual(settings.misspellingChoice, second, "after \(first)")
            }
        }
    }

    func test_choosingTheCurrentOutcomeKeepsAnOlderCombination() throws {
        let settings = try makeServices().settings
        settings.setSuppressCompletionsOnTypo(true)
        settings.setAutomaticallyFixTypos(true)
        settings.setOfferTypoCorrections(false)
        settings.setMisspellingChoice(.fix)
        XCTAssertFalse(settings.offerTypoCorrections)
    }

    func test_fixingWithoutOffersSurvivesAWhileOfIgnoringTypos() throws {
        let settings = try makeServices().settings
        settings.setMisspellingChoice(.fix)
        XCTAssertTrue(settings.offerTypoCorrections)
        settings.setOfferTypoCorrections(false)
        XCTAssertEqual(settings.misspellingChoice, .fix)
        settings.setMisspellingChoice(.ignore)
        settings.setMisspellingChoice(.fix)
        XCTAssertFalse(settings.offerTypoCorrections)
    }

    func test_dictionariesAreNamedWhileTheyFit() {
        XCTAssertEqual(SpellingPhrases.dictionaries([]), "None")
        XCTAssertEqual(SpellingPhrases.dictionaries(["de", "en"]), "English, German")
        XCTAssertEqual(SpellingPhrases.dictionaries(["en", "de", "es", "fr"]), "4 languages")
        XCTAssertEqual(SpellingPhrases.wordCount(1), "1 word")
        XCTAssertEqual(SpellingPhrases.wordCount(3), "3 words")
    }

    // MARK: - Try it

    func test_theTryItNoteMatchesWhereTheTextGoes() {
        func note(
            _ engine: SuggestionEngineKind, state: TryItPrivacyNote.State = .following, isRecorded: Bool = false, isLogged: Bool = false
        ) -> String {
            TryItPrivacyNote.text(engine: engine, state: state, isRecorded: isRecorded, isLogged: isLogged)
        }
        for engine in SuggestionEngineKind.allCases {
            let isLocal = engine != .openAICompatible
            XCTAssertEqual(note(engine).hasPrefix("Sent to your endpoint, which may keep it."), !isLocal)
            XCTAssertTrue(note(engine).contains(isLocal ? "This text isn't saved or sent." : "Cotabby doesn't save it."))
            XCTAssertTrue(note(engine, isRecorded: true).contains("Typing history is on, so it's"))
            // Debug logs hold every request, so nothing may claim the text is not saved.
            XCTAssertTrue(note(engine, isLogged: true).contains("Debug logging is on, so it's"))
            XCTAssertTrue(note(engine, isRecorded: true, isLogged: true).contains("history and debug logging are on"))
            let paused = note(engine, state: .paused, isRecorded: true)
            XCTAssertEqual(paused, "While Cotabby is off or paused, this text isn't saved or sent.")
            // Turning Cotabby on would not help here, so it has to say what will.
            XCTAssertTrue(note(engine, state: .lacksAccess).contains("needs a permission to work here, see Home"))
            for state in [TryItPrivacyNote.State.paused, .lacksAccess] {
                XCTAssertFalse(note(engine, state: state, isLogged: true).contains("saved"))
            }
        }
    }

    func test_theTryItNoteKnowsWhetherCotabbyFollowsTyping() throws {
        let services = try makeServices()
        // Whether this Mac is in Low Power Mode must not decide the test.
        services.settings.setLowPowerModeAutoDisableEnabled(false)
        XCTAssertEqual(services.status.tryItState, .following)
        services.settings.pauseSuggestions(for: .untilTomorrow)
        XCTAssertEqual(services.status.tryItState, .paused)
        services.settings.enableCotabby()
        XCTAssertEqual(services.status.tryItState, .following)
        services.settings.setGloballyEnabled(false)
        XCTAssertEqual(services.status.tryItState, .paused)
        let withoutPermission = try SettingsServicesFixture.make(directory: makeTemporaryDirectory(), accessibility: .notGranted)
        XCTAssertEqual(withoutPermission.status.tryItState, .lacksAccess)
    }

    func test_theTryItFieldNamesTheKeyThatAccepts() throws {
        let settings = try makeServices().settings
        XCTAssertEqual(settings.tryItAcceptKey, settings.acceptanceKeyLabel)
        settings.setAcceptanceKey(keyCode: 50, modifiers: [], label: "`")
        XCTAssertEqual(settings.tryItAcceptKey, "`")
        XCTAssertEqual(TryItField.prompt(acceptKey: "`"), "Type here. ` accepts, Esc dismisses")
        XCTAssertEqual(TryItField.prompt(acceptKey: nil), "Type here. Esc dismisses")
    }

    func test_theTryItNoteKnowsWhetherTypingHistoryRecordsTheField() throws {
        let history = try makeServices().typingHistoryStore
        history.setRecording(false)
        XCTAssertFalse(history.recordsTryItField)
        history.setRecording(true)
        XCTAssertTrue(history.recordsTryItField)
    }

    /// Search scrolls to a setting and lights it up, so a setting can stand in only one place.
    func test_aRowForPartOfASettingIsNotAPlaceSearchLeadsTo() {
        func shown(title: String?, isNested: Bool) -> Set<SettingsItem> {
            var items: Set<SettingsItem> = []
            let row = SettingsSwitchRow(item: .inlineMacros, title: title, isNested: isNested, isOn: .constant(true))
                .onPreferenceChange(SettingsShownItemsKey.self) { items = $0 }
            let host = NSHostingView(rootView: row)
            host.layoutSubtreeIfNeeded()
            return items
        }
        XCTAssertEqual(shown(title: "What you can type", isNested: true), [])
        XCTAssertEqual(shown(title: nil, isNested: true), [.inlineMacros])
        XCTAssertEqual(shown(title: "Bold", isNested: false), [.inlineMacros])
    }

    // MARK: - Typed commands

    /// Typed a key at a time after a slash, as in a real field: the command has to stay open to its last
    /// character and leave a result for the accept key. Asking `MacroEngine` alone is not enough, because it
    /// also understands forms that can never be typed, such as "10km to mi".
    func test_everyTypedCommandShownWorksWhenTyped() {
        let engine = MacroEngine.standard(locale: Locale(identifier: "en_US"))
        XCTAssertEqual(TypedCommandExample.all(engine: engine).map(\.input), TypedCommandExample.inputs)
        let row = SettingsItem.inlineMacros.row
        let mentioned = [row.title, row.help ?? ""].joined(separator: " ").split(separator: " ")
            .filter { $0.hasPrefix("/") }
            .map { $0.dropFirst().trimmingCharacters(in: CharacterSet(charactersIn: ".,")) }
        XCTAssertGreaterThan(mentioned.count, 2)
        for input in TypedCommandExample.inputs + mentioned {
            XCTAssertTrue(canBeTyped(input, engine: engine), "/\(input)")
        }
        XCTAssertFalse(canBeTyped("10km to mi", engine: engine))
        XCTAssertFalse(canBeTyped("$100 to eur", engine: engine))
    }

    private func canBeTyped(_ input: String, engine: MacroEngine) -> Bool {
        var machine = MacroTriggerStateMachine()
        for character in "/" + input { machine.reduce(.character(character), hasInsertableResult: false) }
        guard machine.state == .capturing(query: input) else { return false }
        return machine.reduce(.commitKey, hasInsertableResult: engine.evaluate(input) != nil).actions == [.commit]
    }

    func test_typedCommandsNameTheUsersOwnKey() {
        XCTAssertTrue(TypedCommandExample.howTo(acceptKey: "→").contains("then press →."))
        XCTAssertTrue(TypedCommandExample.howTo(acceptKey: nil).contains("Apps & Keys"))
    }

    // MARK: - Rows that open

    func test_aListStaysClosedUntilSearchLeadsToIt() throws {
        let services = try makeServices()
        let settings = services.settings
        for word in ["teh", "gonna"] { settings.keepSpelling(word) }
        settings.setMacroExpansionEnabled(true)
        for item in [SettingsItem.spellingDictionaries, .keptSpellings, .inlineMacros] {
            let closed = height(of: groups(services), highlighting: .length)
            XCTAssertGreaterThan(height(of: groups(services), highlighting: item), closed + 60, "\(item)")
        }
    }

    private func groups(_ services: SettingsServices) -> some View {
        VStack(spacing: 0) {
            SpellingGroup(settings: services.settings)
            TypeToInsertGroup(settings: services.settings, clearEmojiHistory: {})
        }
        .frame(width: 600)
    }

    private func height(of view: some View, highlighting item: SettingsItem) -> CGFloat {
        let host = NSHostingView(rootView: view.environment(\.settingsHighlightedItem, item))
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        return host.fittingSize.height
    }

    // MARK: - Drawing

    /// `SettingsPagesCoverageTests` checks every other row; this one only exists once a word was kept.
    func test_wordsLeftAloneShowOnlyWhenThereAreSome() throws {
        let services = try makeServices()
        XCTAssertFalse(try shownItems(services).contains(.keptSpellings))
        services.settings.keepSpelling("teh")
        XCTAssertTrue(try shownItems(services).contains(.keptSpellings))
    }

    func test_thePageDraws() throws {
        for isEverythingOn in [true, false] {
            let services = try makeServices()
            showEverything(isEverythingOn, services.settings)
            let page = SuggestionsPage(services: services).frame(width: 674, height: 1_250).background(DesignColor.background)
            try assertDraws(page, "settings-suggestions-\(isEverythingOn ? "everything" : "least")")
        }
        // The longest example, in the smallest window.
        let services = try makeServices()
        services.settings.selectLengthChoice(.custom)
        services.settings.setCustomWordCountRange(low: 50, high: 50)
        services.settings.setMultiLineEnabled(true)
        let page = SuggestionsPage(services: services).frame(width: 594, height: 480).background(DesignColor.background)
        try assertDraws(page, "settings-suggestions-longest")
    }

    func test_theOpenListsDraw() throws {
        let services = try makeServices()
        let settings = services.settings
        for word in ["teh", "Cotabbyish", "gonna"] { settings.keepSpelling(word) }
        settings.setSpellingDictionary(.german, enabled: true)
        settings.setMisspellingChoice(.fix)
        settings.setMacroExpansionEnabled(true)
        for item in [SettingsItem.spellingDictionaries, .keptSpellings, .inlineMacros] {
            // The picture's size is settled before the row opens by itself, so it is given room for that.
            let view = groups(services).padding(DesignSpacing.page).frame(height: 820, alignment: .top)
                .background(DesignColor.background)
                .environment(\.settingsHighlightedItem, item)
            try assertDraws(view, "settings-suggestions-open-\(item.rawValue)")
        }
    }

    // MARK: - Helpers

    private func makeServices() throws -> SettingsServices {
        try SettingsServicesFixture.make(directory: makeTemporaryDirectory())
    }

    private func shownItems(_ services: SettingsServices) throws -> Set<SettingsItem> {
        var shown: Set<SettingsItem> = []
        let page = SuggestionsPage(services: services).frame(width: 674, height: 640)
            .onPreferenceChange(SettingsShownItemsKey.self) { shown = $0 }
        _ = try ViewSnapshot.capture(page, dark: true, name: "settings-suggestions-rows")
        return shown
    }

    private func sentence(_ settings: SuggestionSettingsModel) -> String {
        SuggestionsSentence.parts(for: settings).map(\.text).joined()
    }

    private func showEverything(_ isOn: Bool, _ settings: SuggestionSettingsModel) {
        settings.selectLengthChoice(isOn ? .custom : .preset(.twoToFour))
        settings.setMisspellingChoice(isOn ? .fix : .ignore)
        settings.setEmojiPickerEnabled(isOn)
        settings.setMacroExpansionEnabled(isOn)
        settings.setMultiLineEnabled(!isOn)
        settings.setSuppressedTriggerPrefixes(isOn ? ["@", "#", "/", ":", "[[", "a,b"] : [])
        if isOn { settings.keepSpelling("teh") } else { settings.removeKeptSpelling("teh") }
    }

    private func assertDraws(_ view: some View, _ name: String) throws {
        for dark in [true, false] {
            let image = try ViewSnapshot.capture(view, dark: dark, name: name)
            XCTAssertGreaterThan(ViewSnapshot.distinctColorCount(image), 5, name)
        }
    }
}
