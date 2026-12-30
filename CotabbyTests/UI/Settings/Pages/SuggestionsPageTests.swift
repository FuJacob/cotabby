import SwiftUI
import XCTest
@testable import Cotabby

@MainActor
final class SuggestionsPageTests: XCTestCase {
    // MARK: - Example and sentence

    func test_theExampleStaysInsideTheChosenRange() {
        for low in [1, 2, 4, 7, 12, 15] {
            for high in low...24 {
                let count = SuggestionsExample.wordCount(in: SuggestionWordRange(lowWords: low, highWords: high))
                XCTAssertTrue((low...high).contains(count), "\(low)–\(high) showed \(count)")
            }
        }
        // The example has 24 words, so a longer range shows all of them.
        XCTAssertEqual(SuggestionsExample.wordCount(in: SuggestionWordRange(lowWords: 30, highWords: 50)), 24)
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
            "have the draft ready for you.\n\(SuggestionsExample.secondLine)"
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

    func test_dictionariesAreNamedWhileTheyFit() {
        XCTAssertEqual(SpellingPhrases.dictionaries([]), "None")
        XCTAssertEqual(SpellingPhrases.dictionaries(["de", "en"]), "English, German")
        XCTAssertEqual(SpellingPhrases.dictionaries(["en", "de", "es", "fr"]), "4 languages")
        XCTAssertEqual(SpellingPhrases.wordCount(1), "1 word")
        XCTAssertEqual(SpellingPhrases.wordCount(3), "3 words")
    }

    // MARK: - Try it

    func test_theTryItNoteMatchesWhereTheTextGoes() {
        for engine in [SuggestionEngineKind.appleIntelligence, .llamaOpenSource] {
            XCTAssertEqual(TryItPrivacyNote.text(engine: engine, isRecorded: false), "Nothing here is saved or sent.")
            let recorded = TryItPrivacyNote.text(engine: engine, isRecorded: true)
            XCTAssertTrue(recorded.contains("saved there, on this Mac"), recorded)
        }
        for isRecorded in [true, false] {
            let note = TryItPrivacyNote.text(engine: .openAICompatible, isRecorded: isRecorded)
            XCTAssertTrue(note.hasPrefix("Sent to your endpoint, which may keep it."), note)
            XCTAssertEqual(note.contains("Cotabby doesn't save it"), !isRecorded, note)
        }
    }

    func test_theTryItNoteKnowsWhetherTypingHistoryRecordsTheField() throws {
        let history = try makeServices().typingHistoryStore
        history.setRecording(false)
        XCTAssertFalse(history.recordsTryItField)
        history.setRecording(true)
        XCTAssertTrue(history.recordsTryItField)
    }

    // MARK: - Typed commands

    func test_everyTypedCommandShownReallyWorks() {
        let groups = TypedCommandGroup.all(engine: .standard(locale: Locale(identifier: "en_US")))
        // One that stops working would silently disappear from the sheet, so the counts are fixed here.
        XCTAssertEqual(groups.map(\.examples.count), [5, 5, 4, 9, 7])
        XCTAssertEqual(groups.first?.examples.first, .init(input: "5+5=", result: "10"))
    }

    func test_typedCommandsNameTheUsersOwnKey() {
        XCTAssertTrue(TypedCommandGroup.howTo(acceptKey: "→").hasSuffix("then press →."))
        XCTAssertTrue(TypedCommandGroup.howTo(acceptKey: nil).contains("Apps & Keys"))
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
    }

    func test_theSheetsDraw() throws {
        let settings = try makeServices().settings
        try assertDraws(KeptSpellingsSheet(settings: settings), "settings-kept-spellings-empty")
        for word in ["teh", "Cotabbyish", "gonna"] { settings.keepSpelling(word) }
        try assertDraws(KeptSpellingsSheet(settings: settings), "settings-kept-spellings")
        settings.setSpellingDictionary(.german, enabled: true)
        try assertDraws(SpellingDictionariesSheet(settings: settings), "settings-dictionaries")
        try assertDraws(TypedCommandsSheet(acceptKey: "Tab"), "settings-typed-commands")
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
        if isOn { settings.keepSpelling("teh") } else { settings.removeKeptSpelling("teh") }
    }

    private func assertDraws(_ view: some View, _ name: String) throws {
        for dark in [true, false] {
            let image = try ViewSnapshot.capture(view, dark: dark, name: name)
            XCTAssertGreaterThan(ViewSnapshot.distinctColorCount(image), 5, name)
        }
    }
}
