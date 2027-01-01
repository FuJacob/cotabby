import XCTest
@testable import Cotabby

/// Tests for choosing one enabled spelling dictionary from surrounding text. Recognizer-backed cases
/// use clearly monolingual samples; the confidence rule itself is tested through the pure
/// `confidentLanguage(from:)` seam so it does not depend on Natural Language model drift.
final class SpellingLanguageResolverTests: XCTestCase {
    private let resolver = SpellingLanguageResolver()

    func test_emptyEnabledSetReturnsNil() {
        XCTAssertNil(
            resolver.resolve(
                precedingText: "This is teh",
                currentWord: "teh",
                enabledLanguages: []
            )
        )
    }

    func test_singleEnabledLanguageUsesExplicitSelection() {
        XCTAssertEqual(
            resolver.resolve(
                precedingText: "ambiguous text bonjoru",
                currentWord: "bonjoru",
                enabledLanguages: [.french]
            ),
            .french
        )
    }

    func test_multilingualContextSelectsGerman() {
        XCTAssertEqual(
            resolver.resolve(
                precedingText: "Das ist ein kurzer deutscher Satz mit einem Feler",
                currentWord: "Feler",
                enabledLanguages: [.english, .german, .spanish]
            ),
            .german
        )
    }

    func test_multilingualContextSelectsSpanish() {
        XCTAssertEqual(
            resolver.resolve(
                precedingText: "Este es un texto breve escrito en españl",
                currentWord: "españl",
                enabledLanguages: [.english, .spanish, .french]
            ),
            .spanish
        )
    }

    func test_scriptDistinctWordCanResolveWithoutEarlierContext() {
        XCTAssertEqual(
            resolver.resolve(
                precedingText: "превет",
                currentWord: "превет",
                enabledLanguages: [.english, .russian]
            ),
            .russian
        )
    }

    func test_lowConfidenceHypothesisFallsBackToNativeSpellChecker() {
        XCTAssertNil(
            SpellingLanguageResolver.confidentLanguage(
                from: [.english: 0.46, .italian: 0.24, .spanish: 0.18]
            )
        )
    }

    func test_confidenceThresholdIsInclusive() {
        XCTAssertEqual(SpellingLanguageResolver.confidentLanguage(from: [.german: 0.55, .english: 0.45]), .german)
        XCTAssertNil(SpellingLanguageResolver.confidentLanguage(from: [.german: 0.549, .english: 0.451]))
    }

    func test_noScoresMeansNoLanguage() {
        XCTAssertNil(SpellingLanguageResolver.confidentLanguage(from: [:]))
    }

    func test_singleEnabledLanguageWinsEvenWithoutAnyText() {
        XCTAssertEqual(resolver.resolve(precedingText: "", currentWord: "", enabledLanguages: [.hebrew]), .hebrew)
    }

    func test_emptyContextWithMultipleEnabledLanguagesReturnsNil() {
        // With several dictionaries enabled and no text to sample, the resolver must not guess.
        XCTAssertNil(
            resolver.resolve(
                precedingText: "",
                currentWord: "",
                enabledLanguages: [.english, .german]
            )
        )
    }

    func test_currentWordNotAtEndOfContextStillResolvesFromFullContext() {
        // The typo is not the suffix of the preceding text (mid-edit correction), so the resolver
        // samples the whole preceding context instead of dropping a trailing word.
        XCTAssertEqual(
            resolver.resolve(
                precedingText: "Das ist ein kurzer deutscher Satz mit einem",
                currentWord: "Feler",
                enabledLanguages: [.english, .german, .spanish]
            ),
            .german
        )
    }
}

/// The active keyboard layout only breaks ties the text cannot settle.
final class SpellingLanguageLayoutTieBreakerTests: XCTestCase {
    private let resolver = SpellingLanguageResolver()

    func test_layoutPicksTheDictionaryWhenThereIsNoTextYet() {
        XCTAssertEqual(
            resolver.resolve(precedingText: "", currentWord: "", enabledLanguages: [.russian, .ukrainian],
                             keyboardLanguage: .ukrainian),
            .ukrainian
        )
        XCTAssertNil(resolver.resolve(precedingText: "", currentWord: "", enabledLanguages: [.russian, .ukrainian]))
    }

    func test_textThatDecidesWinsOverTheLayout() {
        XCTAssertEqual(
            resolver.resolve(precedingText: "Мы были в этом городе и ", currentWord: "видели",
                             enabledLanguages: [.russian, .ukrainian], keyboardLanguage: .ukrainian),
            .russian
        )
    }

    func test_layoutCannotPickADictionaryInAnotherScriptThanTheTypedWord() {
        XCTAssertEqual(
            resolver.resolve(precedingText: "", currentWord: "tomorow", enabledLanguages: [.english, .ukrainian],
                             keyboardLanguage: .ukrainian),
            .english
        )
    }

    func test_layoutForADisabledDictionaryIsIgnored() {
        XCTAssertNil(
            resolver.resolve(precedingText: "", currentWord: "", enabledLanguages: [.russian, .macedonian],
                             keyboardLanguage: .ukrainian)
        )
    }

    /// English and French tie when Natural Language has no majority, and the layout settles it.
    func test_layoutSettlesALowConfidenceTie() {
        let scores: [SpellingDictionaryLanguage: Double] = [.english: 0.52, .french: 0.48]
        XCTAssertNil(SpellingLanguageResolver.confidentLanguage(from: scores))
        XCTAssertEqual(layoutChoice(.french, word: "gard", scores: scores), .french)
        XCTAssertNil(layoutChoice(nil, word: "gard", scores: scores))
    }

    /// Natural Language has no hypothesis at all for digits, so this reaches the layout through
    /// `resolve` whatever the recognizer's model says about words.
    func test_resolveFallsBackToTheLayoutWhenTheTextSaysNothing() {
        for layout in [SpellingDictionaryLanguage.english, .french] {
            XCTAssertEqual(
                resolver.resolve(precedingText: "42 gard", currentWord: "gard", enabledLanguages: [.english, .french],
                                 currentWordMayBeMisspelled: false, keyboardLanguage: layout),
                layout
            )
        }
    }

    /// No majority among three dictionaries is not a tie with the one the text made unlikely:
    /// someone writing French or Italian on a US layout is not writing English.
    func test_layoutCannotPickALanguageTheTextMadeUnlikely() {
        let scores: [SpellingDictionaryLanguage: Double] = [.french: 0.5, .italian: 0.45, .english: 0.05]
        XCTAssertNil(SpellingLanguageResolver.confidentLanguage(from: scores))
        XCTAssertNil(layoutChoice(.english, word: "come", scores: scores))
        XCTAssertEqual(layoutChoice(.italian, word: "come", scores: scores), .italian)
    }

    /// A short Greek word is within two edits of any two-letter entry, so an English dictionary
    /// would turn `να` into `of`. With or without English around it, it must reach no dictionary.
    func test_aWordInAScriptNoDictionaryCoversReachesNoDictionary() {
        for text in ["να ", "See you tomorrow at the station να "] {
            XCTAssertNil(
                resolver.resolve(precedingText: text, currentWord: "να", enabledLanguages: [.english, .french],
                                 keyboardLanguage: .english),
                text
            )
        }
    }

    func test_layoutCannotPickADictionaryForAWordOfMixedScripts() {
        let scores: [SpellingDictionaryLanguage: Double] = [.english: 0, .russian: 0]
        XCTAssertNil(layoutChoice(.english, word: "приvet", scores: scores))
        XCTAssertNil(layoutChoice(.russian, word: "приvet", scores: scores))
        XCTAssertNil(layoutChoice(.english, word: "βeta", scores: scores))
    }

    /// щ and я leave Russian and Ukrainian open but are not Macedonian letters.
    func test_layoutCannotPickACyrillicDictionaryTheLettersRuleOut() {
        let scores: [SpellingDictionaryLanguage: Double] = [.russian: 0.4, .ukrainian: 0.3, .macedonian: 0.3]
        XCTAssertNil(layoutChoice(.macedonian, word: "дома", samples: ["щастя моя"], scores: scores))
        XCTAssertEqual(layoutChoice(.ukrainian, word: "дома", samples: ["щастя моя"], scores: scores), .ukrainian)
        XCTAssertEqual(layoutChoice(.macedonian, word: "дома", samples: ["да не"], scores: scores), .macedonian,
                       "letters every alphabet shares rule nothing out")
    }

    private func layoutChoice(
        _ layout: SpellingDictionaryLanguage?, word: String, samples: [String] = [],
        scores: [SpellingDictionaryLanguage: Double]
    ) -> SpellingDictionaryLanguage? {
        SpellingLanguageResolver.layoutTieBreaker(layout, currentWord: word, samples: samples, scores: scores)
    }

    func test_inputSourceLanguageTagsMapToBundledDictionaries() {
        XCTAssertEqual(SpellingDictionaryCatalog.language(forInputSourceLanguage: "uk"), .ukrainian)
        XCTAssertEqual(SpellingDictionaryCatalog.language(forInputSourceLanguage: "en-US"), .english)
        XCTAssertEqual(SpellingDictionaryCatalog.language(forInputSourceLanguage: "ru_RU"), .russian)
        for tag in ["ja", "zh-Hans", "ko", "sr-Latn", ""] {
            XCTAssertNil(SpellingDictionaryCatalog.language(forInputSourceLanguage: tag), tag)
        }
        XCTAssertNil(SpellingDictionaryCatalog.language(forInputSourceLanguage: nil))
    }
}
