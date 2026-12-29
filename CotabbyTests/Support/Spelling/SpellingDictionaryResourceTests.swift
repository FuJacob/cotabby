import XCTest
@testable import Cotabby

final class SpellingDictionaryResourceTests: XCTestCase {
    func test_everyCatalogDictionaryIsBundledAndParseable() throws {
        for language in SpellingDictionaryLanguage.allCases {
            let url = try XCTUnwrap(
                Bundle.main.url(
                    forResource: language.resourceName,
                    withExtension: "txt"
                ),
                "Missing bundled \(language.displayName) dictionary"
            )
            let firstLine = try String(contentsOf: url, encoding: .utf8)
                .split(separator: "\n", maxSplits: 1)
                .first
            let columns = firstLine?.split(whereSeparator: \.isWhitespace)

            XCTAssertEqual(columns?.count, 2, "Malformed \(language.displayName) dictionary")
            XCTAssertNotNil(columns.flatMap { Int64($0[1]) })
        }
    }
}

/// Turkish and Macedonian: the bundled lists, language selection, and Turkish casing rules.
final class TurkishMacedonianDictionaryTests: XCTestCase {
    private let resolver = SpellingLanguageResolver()

    func test_bundledListsStartWithEachLanguagesMostCommonWords() throws {
        func firstWords(_ language: SpellingDictionaryLanguage) throws -> [String] {
            let url = try XCTUnwrap(Bundle.main.url(forResource: language.resourceName, withExtension: "txt"))
            return try String(contentsOf: url, encoding: .utf8).split(separator: "\n").prefix(5)
                .map { String($0.split(separator: " ")[0]) }
        }
        XCTAssertEqual(try firstWords(.turkish).prefix(2), ["bir", "bu"])
        XCTAssertEqual(try firstWords(.macedonian).prefix(2), ["да", "не"])
    }

    func test_macedonianOnlyLettersSelectMacedonianOverRussian() {
        XCTAssertEqual(
            resolver.resolve(precedingText: "Ќе дојдам утре и ќе ви ја донесам ", currentWord: "кнјига",
                             enabledLanguages: [.russian, .macedonian]),
            .macedonian
        )
    }

    func test_russianOnlyLettersSelectRussianOverMacedonian() {
        XCTAssertEqual(
            resolver.resolve(precedingText: "Мы были в этом городе ещё вчера и ", currentWord: "видели",
                             enabledLanguages: [.russian, .macedonian]),
            .russian
        )
    }

    /// The 800-character sample can hold both alphabets; the letters nearest the caret decide, so
    /// Russian typed after a Macedonian sentence is checked against the Russian dictionary.
    func test_theMostRecentCyrillicMarkerDecidesBetweenMacedonianAndRussian() {
        let languages: [SpellingDictionaryLanguage] = [.russian, .macedonian]
        XCTAssertEqual(
            resolver.resolve(precedingText: "Ќе дојдам утре. Мы были в этом городе и ", currentWord: "видели",
                             enabledLanguages: languages),
            .russian
        )
        XCTAssertEqual(
            resolver.resolve(precedingText: "Мы были в этом городе. Ќе дојдам утре и ", currentWord: "кнјига",
                             enabledLanguages: languages),
            .macedonian
        )
    }

    func test_turkishTextSelectsTurkishOverEnglish() {
        XCTAssertEqual(
            resolver.resolve(precedingText: "Bu cümleyi şimdi Türkçe yazıyorum ve yarın sana ", currentWord: "gönderecğim",
                             enabledLanguages: [.english, .turkish]),
            .turkish
        )
    }

    func test_turkishCapitalIRecasesWithTurkishRules() {
        XCTAssertEqual(TypoCaseTransfer.applying(caseOf: "Isk", to: "ışık", locale: Locale(identifier: "tr")), "Işık")
        XCTAssertEqual(TypoCaseTransfer.applying(caseOf: "ISTNBUL", to: "istanbul", locale: Locale(identifier: "tr")), "İSTANBUL")
    }

    func test_turkishCorrectionMatchesACapitalizedTypo() {
        let corrector = SymSpellCorrector(preloadLanguage: nil)
        corrector.loadForTesting(contents: "ışık 500\nişık 1\n", language: .turkish)

        XCTAssertEqual(corrector.bestCorrection(for: "Işk", language: .turkish), "Işık")
    }

    /// The Turkish list keeps source capitalization (`İstanbul`); entries are lowercased in Turkish
    /// at load, merging counts, so a lowercased query reaches them.
    func test_capitalizedDictionaryEntriesAreLowercasedInTheirLanguageAtLoad() {
        let normalized = SpellingDictionaryCaseNormalizer.lowercased(
            "İstanbul 900\nIşık 50\nışık 450\nev 300", locale: Locale(identifier: "tr")
        )
        XCTAssertEqual(normalized, "istanbul 900\nışık 500\nev 300")
        XCTAssertEqual(SpellingDictionaryCaseNormalizer.lowercased("ev 3\nev 2", locale: Locale(identifier: "tr")), "ev 3\nev 2",
                       "an all-lowercase list passes through untouched")

        let corrector = SymSpellCorrector(preloadLanguage: nil)
        corrector.loadForTesting(contents: "İstanbul 900\nistasyon 100\n", language: .turkish)
        XCTAssertEqual(corrector.completionCandidates(for: "ista", language: .turkish).map(\.word), ["istanbul", "istasyon"])
    }

    func test_turkishPrefixLookupLowercasesDottedCapitalI() {
        let index = WordPrefixIndex(contents: "istanbul 900\nistasyon 100\n", locale: Locale(identifier: "tr"))

        XCTAssertEqual(index.candidates(for: "İsta").map(\.word), ["istanbul", "istasyon"])
    }
}

/// Ukrainian: the bundled list, Ukrainian/Russian/Macedonian selection, and apostrophe folding.
final class UkrainianDictionaryTests: XCTestCase {
    private let resolver = SpellingLanguageResolver()

    func test_bundledListStartsWithCommonWordsAndKeepsApostropheWords() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: SpellingDictionaryLanguage.ukrainian.resourceName,
                                                withExtension: "txt"))
        let words = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
            .map { String($0.split(separator: " ")[0]) }
        XCTAssertEqual(words.prefix(3), ["я", "не", "в"])
        let known = Set(words)
        XCTAssertEqual(known.count, words.count, "no word is listed twice")
        for word in ["п'ять", "пам'ять", "сім'я", "м'ясо", "об'єкт", "комп'ютер", "україна", "об", "дома"] {
            XCTAssertTrue(known.contains(word), word)
        }
        // The frequency source splits words at the apostrophe; its halves are not words.
        for half in ["ясо", "ять", "ятаю", "єкт", "ютер"] {
            XCTAssertFalse(known.contains(half), half)
        }
        // Common Russian words in the source's subtitles that also happen to be Ukrainian forms.
        for russian in ["его", "после", "конечно", "получить"] {
            XCTAssertFalse(known.contains(russian), russian)
        }
        let allowed = Set("абвгґдеєжзиіїйклмнопрстуфхцчшщьюя'")
        XCTAssertEqual(words.filter { !allowed.isSuperset(of: $0) }, [],
                       "only Ukrainian letters, and apostrophes in their ASCII form")
    }

    /// With both enabled, a prefix only one alphabet can spell completes from that dictionary, even
    /// right after a sentence in the other language. A finished word may be a typo, so for
    /// corrections the text before it still decides.
    func test_completionPrefixRulesOutADictionaryThatLacksItsLetters() {
        let languages: [SpellingDictionaryLanguage] = [.russian, .ukrainian]
        for (text, prefix, expected) in [
            ("Мы были дома. ", "приві", SpellingDictionaryLanguage.ukrainian),
            ("Мы были там. ", "Їхат", .ukrainian),
            ("Мы были там. ", "\u{0456}\u{0308}хат", .ukrainian),
            ("Мы были там. ", "ґан", .ukrainian),
            ("Я їду додому. ", "объя", .russian),
            ("Мы были дома. ", "при", .russian),
            ("Я їду додому. ", "при", .ukrainian)
        ] {
            XCTAssertEqual(resolver.resolve(precedingText: text + prefix, currentWord: prefix, enabledLanguages: languages,
                                            currentWordMayBeMisspelled: false), expected, text + prefix)
        }
        XCTAssertEqual(resolver.resolve(precedingText: "Мы были дома. приві", currentWord: "приві",
                                        enabledLanguages: languages), .russian)
    }

    /// The coordinator judges a typo once a delimiter finishes it and passes the text with that
    /// delimiter still on the end. The sentence decides; the typo's letters only when it cannot.
    func test_aCommittedTypoDoesNotOutvoteTheSentenceBeforeIt() {
        for (text, typo, languages, expected) in [
            ("Јас ја сакам мојата куяа ", "куяа", [.russian, .macedonian], SpellingDictionaryLanguage.macedonian),
            ("Јас ја сакам мојата куяа, ", "куяа", [.russian, .macedonian], .macedonian),
            ("Мы были дома вчера вечером и смотрели фиљм ", "фиљм", [.russian, .macedonian], .russian),
            ("Мы были дома. приві ", "приві", [.russian, .ukrainian], .russian),
            ("Децата играат фудбал во паркољ ", "паркољ", [.russian, .macedonian], .macedonian)
        ] as [(String, String, [SpellingDictionaryLanguage], SpellingDictionaryLanguage)] {
            XCTAssertEqual(resolver.resolve(precedingText: text, currentWord: typo, enabledLanguages: languages),
                           expected, text)
        }
    }

    func test_wordLettersKeepEveryDictionaryWhenNoAlphabetHasThemAll() {
        let all: [SpellingDictionaryLanguage] = [.english, .russian, .ukrainian, .macedonian]
        XCTAssertEqual(SpellingLanguageResolver.languages(all, withLettersOf: "їы"), all)
        XCTAssertEqual(SpellingLanguageResolver.languages(all, withLettersOf: "hello"), all)
        XCTAssertEqual(SpellingLanguageResolver.languages(all, withLettersOf: "мʼя"), [.english, .russian, .ukrainian])
        XCTAssertEqual(SpellingLanguageResolver.languages([.english, .french], withLettersOf: "déjà"), [.english, .french])
    }

    func test_ukrainianOnlyLettersSelectUkrainianOverRussian() {
        XCTAssertEqual(
            resolver.resolve(precedingText: "Я їду додому, бо там є гарний ", currentWord: "кафк",
                             enabledLanguages: [.russian, .ukrainian]),
            .ukrainian
        )
    }

    func test_russianOnlyLettersSelectRussianOverUkrainian() {
        XCTAssertEqual(
            resolver.resolve(precedingText: "Мы были в этом городе и ", currentWord: "видели",
                             enabledLanguages: [.russian, .ukrainian]),
            .russian
        )
    }

    /// й, щ, ь, ю, я exist in both Russian and Ukrainian, so between those two they must not decide;
    /// the nearest letter only one of them has does.
    func test_lettersSharedByRussianAndUkrainianDoNotDecide() {
        XCTAssertEqual(
            resolver.resolve(precedingText: "Ще одна історія про мою сім'ю ", currentWord: "якаа",
                             enabledLanguages: [.russian, .ukrainian]),
            .ukrainian
        )
        XCTAssertNil(
            SpellingLanguageResolver.cyrillicLanguageByLetters(in: "щастя моя", enabledLanguages: [.russian, .ukrainian])
        )
    }

    func test_theMostRecentCyrillicMarkerDecidesAcrossAllThreeCyrillicDictionaries() {
        let languages: [SpellingDictionaryLanguage] = [.russian, .ukrainian, .macedonian]
        XCTAssertEqual(
            SpellingLanguageResolver.cyrillicLanguageByLetters(in: "Мы были там. Я їду ", enabledLanguages: languages),
            .ukrainian
        )
        XCTAssertEqual(
            SpellingLanguageResolver.cyrillicLanguageByLetters(in: "Я їду. Ќе дојдам ", enabledLanguages: languages),
            .macedonian
        )
        XCTAssertEqual(
            SpellingLanguageResolver.cyrillicLanguageByLetters(in: "Я їду. Мы были ", enabledLanguages: languages),
            .russian
        )
    }

    /// The word being typed decides the script: a Latin typo after a Ukrainian sentence goes to a
    /// Latin dictionary, and a Cyrillic word after English text to a Cyrillic one, even though the
    /// sample Natural Language would read holds only the other language.
    func test_theWordsScriptRulesOutDictionariesThatCannotSpellIt() {
        let resolver = SpellingLanguageResolver()
        XCTAssertEqual(resolver.resolve(precedingText: "Я їду додому tomorow", currentWord: "tomorow",
                                        enabledLanguages: [.english, .ukrainian]), .english)
        XCTAssertEqual(resolver.resolve(precedingText: "See you there. Пʼять", currentWord: "Пʼять",
                                        enabledLanguages: [.english, .ukrainian]), .ukrainian)
        XCTAssertNil(resolver.resolve(precedingText: "Я їду додому tomorow", currentWord: "tomorow",
                                      enabledLanguages: [.russian, .ukrainian]),
                     "no enabled dictionary can spell a Latin word, so native spell-check takes it")
        XCTAssertEqual(SpellingLanguageResolver.languages([.english, .russian, .ukrainian], matchingScriptOf: "123"),
                       [.english, .russian, .ukrainian], "a word without letters gives no evidence")
    }

    /// Hebrew is its own script, not "not Cyrillic": a Latin word never goes to the Hebrew list
    /// and a Hebrew word never to a Latin one.
    func test_latinHebrewAndCyrillicDictionariesAreSeparateScripts() {
        let all: [SpellingDictionaryLanguage] = [.english, .hebrew, .russian]
        XCTAssertEqual(SpellingLanguageResolver.languages(all, matchingScriptOf: "tomorow"), [.english])
        XCTAssertEqual(SpellingLanguageResolver.languages(all, matchingScriptOf: "שלום"), [.hebrew])
        XCTAssertEqual(SpellingLanguageResolver.languages(all, matchingScriptOf: "привет"), [.russian])
        XCTAssertNil(SpellingLanguageResolver().resolve(precedingText: "שלום tomorow", currentWord: "tomorow",
                                                        enabledLanguages: [.hebrew, .russian]))
        XCTAssertNil(SpellingLanguageResolver().resolve(precedingText: "Hello שלום", currentWord: "שלום",
                                                        enabledLanguages: [.english, .russian]))
    }

    /// A decomposed ї (і + U+0308) is the same Ukrainian letter as the composed one.
    func test_decomposedCyrillicLettersCountAsCyrillic() {
        let decomposed = "\u{0456}\u{0308}\u{0456}\u{0308}"
        for word in ["її", decomposed] {
            XCTAssertEqual(SpellingLanguageResolver().resolve(precedingText: "Hello. " + word, currentWord: word,
                                                              enabledLanguages: [.english, .ukrainian]), .ukrainian)
        }
        XCTAssertEqual(SpellingLanguageResolver.cyrillicLanguageByLetters(
            in: "Я \u{0456}\u{0308}ду ", currentWord: decomposed, enabledLanguages: [.russian, .ukrainian]), .ukrainian)
    }

    /// Nearer letters rule dictionaries out for good: щ and я are not Macedonian, so an earlier
    /// Macedonian ј cannot select Macedonian for the word after them.
    func test_nearerLettersExcludeADictionaryAnEarlierLetterWouldPick() {
        let languages: [SpellingDictionaryLanguage] = [.russian, .ukrainian, .macedonian]
        XCTAssertNil(SpellingLanguageResolver.cyrillicLanguageByLetters(in: "Ќе дојдам. Щастя ", enabledLanguages: languages))
        XCTAssertEqual(
            SpellingLanguageResolver.cyrillicLanguageByLetters(in: "Ќе дојдам. Їду, щастя ", enabledLanguages: languages),
            .ukrainian
        )
    }

    func test_ukrainianLettersAreIgnoredWhenUkrainianIsNotEnabled() {
        XCTAssertNil(
            SpellingLanguageResolver.cyrillicLanguageByLetters(in: "Я їду додому", enabledLanguages: [.russian, .english])
        )
    }

    /// An earlier Ukrainian sentence must not claim English typed after it.
    func test_laterLatinTextEndsTheCyrillicLetterShortcut() {
        let languages: [SpellingDictionaryLanguage] = [.english, .ukrainian]
        XCTAssertNil(
            SpellingLanguageResolver.cyrillicLanguageByLetters(in: "Я їду додому. See you tomorrow ", enabledLanguages: languages)
        )
        XCTAssertNil(
            SpellingLanguageResolver.cyrillicLanguageByLetters(in: "Я їду додому ", currentWord: "tomorow",
                                                               enabledLanguages: languages)
        )
        XCTAssertEqual(
            SpellingLanguageResolver.cyrillicLanguageByLetters(in: "See you. Я їду додому ", currentWord: "сьгодні",
                                                               enabledLanguages: languages),
            .ukrainian
        )
        XCTAssertEqual(
            SpellingLanguageResolver.cyrillicLanguageByLetters(in: "Я їдуʼ ", enabledLanguages: languages),
            .ukrainian,
            "ʼ counts as a letter in Swift but must not end the Cyrillic run"
        )
    }

    /// With only Cyrillic dictionaries left, a Latin name in the sentence is not a language switch.
    func test_aLatinNameDoesNotHideTheCyrillicLettersBeforeIt() {
        for (text, word, expected) in [
            ("Јас користам iPhone и ", "телефон", SpellingDictionaryLanguage.macedonian),
            ("Моја Toyota и ", "куќа", .macedonian),
            ("Мы купили iPhone и ", "телефон", .russian)
        ] {
            XCTAssertEqual(resolver.resolve(precedingText: text + word, currentWord: word,
                                            enabledLanguages: [.russian, .macedonian]), expected, text + word)
        }
        XCTAssertNil(SpellingLanguageResolver.cyrillicLanguageByLetters(
            in: "Јас користам iPhone и ", enabledLanguages: [.english, .russian, .macedonian]),
            "a Latin dictionary is still possible, so Natural Language judges")
    }

    func test_anyTypedApostropheMatchesTheStoredWordWithoutACorrection() {
        let corrector = SymSpellCorrector(preloadLanguage: nil)
        corrector.loadForTesting(contents: "м'ясо 500\nмісто 400\n", language: .ukrainian)

        XCTAssertNil(corrector.bestCorrection(for: "м'ясо", language: .ukrainian))
        XCTAssertNil(corrector.bestCorrection(for: "м\u{2019}ясо", language: .ukrainian))
        XCTAssertNil(corrector.bestCorrection(for: "м\u{02BC}ясо", language: .ukrainian))
    }

    func test_correctionKeepsTheApostropheTheUserTyped() {
        let corrector = SymSpellCorrector(preloadLanguage: nil)
        corrector.loadForTesting(contents: "м'ясо 500\nп'ять 300\n", language: .ukrainian)

        XCTAssertEqual(corrector.bestCorrection(for: "м\u{02BC}ясл", language: .ukrainian), "м\u{02BC}ясо")
        XCTAssertEqual(corrector.bestCorrection(for: "М\u{2019}ясл", language: .ukrainian), "М\u{2019}ясо")
        XCTAssertEqual(corrector.bestCorrection(for: "мясо", language: .ukrainian), "м'ясо",
                       "a typo with no apostrophe gets the dictionary's ASCII form")
    }

    func test_ukrainianWordCompletionOffersApostropheWords() {
        let corrector = SymSpellCorrector(preloadLanguage: nil)
        corrector.loadForTesting(contents: "пам'ять 900\nпам'ятник 100\nпанорама 10\n", language: .ukrainian)

        XCTAssertEqual(corrector.completionCandidates(for: "пам\u{02BC}", language: .ukrainian).map(\.word),
                       ["пам'ять", "пам'ятник"])
    }

    func test_otherLanguagesDoNotCompleteApostropheWords() {
        for language in SpellingDictionaryLanguage.allCases where language != .ukrainian {
            let corrector = SymSpellCorrector(preloadLanguage: nil)
            corrector.loadForTesting(contents: "aujourd'hui 500\naujourdhier 10\n", language: language)
            XCTAssertEqual(corrector.completionCandidates(for: "aujourd", language: language).map(\.word),
                           ["aujourdhier"], language.rawValue)
        }
    }

    func test_apostropheHelperFoldsAndRestoresEveryVariant() {
        XCTAssertEqual(SpellingApostrophe.folded("сім\u{02BC}я сім\u{2019}я"), "сім'я сім'я")
        XCTAssertEqual(SpellingApostrophe.restoring(styleOf: "п\u{02BC}ть", in: "п'ять"), "п\u{02BC}ять")
        XCTAssertEqual(SpellingApostrophe.restoring(styleOf: "пять", in: "п'ять"), "п'ять")
        XCTAssertEqual(SpellingApostrophe.restoring(styleOf: "пам\u{02BC}", in: "п\u{2019}ять"), "п\u{02BC}ять",
                       "a typed apostrophe replaces every variant, not only the ASCII one")
        XCTAssertEqual(SpellingApostrophe.restoring(styleOf: "пам'", in: "п\u{2019}ять"), "п'ять")
        XCTAssertEqual(SpellingApostrophe.restoring(styleOf: "пам", in: "п\u{2019}ять"), "п\u{2019}ять",
                       "with no typed apostrophe the word keeps its own")
    }
}
