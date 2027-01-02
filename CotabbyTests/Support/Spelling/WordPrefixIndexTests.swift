import XCTest
@testable import Cotabby

/// Tests for the exact-prefix vocabulary and the conservative word-completion fallback built on it.
/// The fallback must only ever append letters to what was typed, and must abstain when ambiguous.
final class WordPrefixIndexTests: XCTestCase {
    private typealias Candidate = WordPrefixIndex.Candidate

    func testCandidatesRankByFrequencyThenAlphabeticallyAndKeepTwo() {
        let index = WordPrefixIndex(contents: "schematic 8\nschema 100\nscheduled 10\nschedule 100\n")
        XCTAssertEqual(
            index.candidates(for: "sche"),
            [Candidate(word: "schedule", frequency: 100), Candidate(word: "schema", frequency: 100)]
        )
    }

    func testCandidatesExcludeTheExactWordAndIgnorePrefixCase() {
        let index = WordPrefixIndex(contents: "schedule 100\nscheduled 10\n")
        XCTAssertEqual(index.candidates(for: "SCHEDULE"), [Candidate(word: "scheduled", frequency: 10)])
    }

    func testIndexSkipsNonLetterAndNonPositiveEntries() {
        let index = WordPrefixIndex(contents: "don't 500\nabc1 400\nabcd 0\nabcde x\nabcdef 3\n")
        XCTAssertEqual(index.candidates(for: "abc"), [Candidate(word: "abcdef", frequency: 3)])
        XCTAssertTrue(index.candidates(for: "don").isEmpty)
    }

    func testDictionaryMarginIsInclusiveAtFourTimes() {
        let atMargin = [Candidate(word: "because", frequency: 400), Candidate(word: "becalm", frequency: 100)]
        XCTAssertEqual(WordCompletionFallback.suffix(for: "bec", references: [], dictionaryCandidates: atMargin), "ause")

        let belowMargin = [Candidate(word: "because", frequency: 399), Candidate(word: "becalm", frequency: 100)]
        XCTAssertNil(WordCompletionFallback.suffix(for: "bec", references: [], dictionaryCandidates: belowMargin))
    }

    func testAllCapsPrefixGetsAnUppercasedSuffix() {
        let candidates = [Candidate(word: "because", frequency: 100)]
        XCTAssertEqual(WordCompletionFallback.suffix(for: "BECAU", references: [], dictionaryCandidates: candidates), "SE")
    }

    func testReferencesDifferingOnlyInCaseCountAsOneSpelling() {
        XCTAssertEqual(
            WordCompletionFallback.suffix(for: "cota", references: ["Cotabby", "cotabby"], dictionaryCandidates: []),
            "bby"
        )
    }

    func testPrefixMustBeAtLeastThreeLetters() {
        let candidates = [Candidate(word: "because", frequency: 100)]
        XCTAssertNil(WordCompletionFallback.suffix(for: "be", references: [], dictionaryCandidates: candidates))
        XCTAssertNil(WordCompletionFallback.suffix(for: "be-c", references: [], dictionaryCandidates: candidates))
    }

    func testFallbackAppendsExactLettersAndRequiresAMargin() {
        let index = WordPrefixIndex(contents: "schedule 100\nscheduled 10\nschematic 8\nbeach 900\nbecause 100\n")
        XCTAssertEqual(WordCompletionFallback.suffix(for: "Schedu", references: [],
                                                   dictionaryCandidates: index.candidates(for: "Schedu")), "le")
        XCTAssertEqual(WordCompletionFallback.suffix(for: "becau", references: [],
                                                   dictionaryCandidates: index.candidates(for: "becau")), "se")
        let ambiguous = WordPrefixIndex(contents: "recommend 100\nrecombine 90\n")
        XCTAssertNil(WordCompletionFallback.suffix(for: "reco", references: [],
                                                 dictionaryCandidates: ambiguous.candidates(for: "reco")))
        XCTAssertTrue(index.candidates(for: "be").isEmpty)
    }

    func testReferenceVocabularySupportsNamesButNotAmbiguousGuesses() {
        let words = WordCompletionFallback.referenceWords(precedingText: "Cotabby helps. Use Cota", trailingText: "", glossary: "")
        XCTAssertFalse(words.contains("Cota"))
        XCTAssertEqual(WordCompletionFallback.suffix(for: "Cota", references: words, dictionaryCandidates: []), "bby")
        XCTAssertNil(WordCompletionFallback.suffix(for: "Cota", references: ["Cotabby", "Cotangent"], dictionaryCandidates: []))
        XCTAssertNil(WordCompletionFallback.suffix(for: "schedu", references: [], dictionaryCandidates: []))
    }

    /// Turkish lowercases "Ite" to "ıte". When only the keyboard layout suggested Turkish, that rule
    /// applies to the Turkish dictionary's words but must not hide the glossary's "itemizer".
    func testDictionaryCaseRulesDoNotApplyToReferenceWords() {
        let turkish = Locale(identifier: "tr")
        let candidates = [Candidate(word: "ıtemli", frequency: 100)]
        XCTAssertEqual(WordCompletionFallback.suffix(for: "Ite", references: ["itemizer"], dictionaryCandidates: candidates,
                                                     dictionaryLocale: turkish), "mizer")
        XCTAssertEqual(WordCompletionFallback.suffix(for: "Ite", references: [], dictionaryCandidates: candidates,
                                                     dictionaryLocale: turkish), "mli")
        XCTAssertEqual(WordCompletionFallback.suffix(for: "Ite", references: ["itemizer"], dictionaryCandidates: candidates,
                                                     locale: turkish), "mli", "text known to be Turkish keeps its own rules")
    }

    // MARK: - Apostrophe words

    func testApostropheWordsAreIndexedOnlyWhenTheLanguageAllowsThem() {
        let contents = "м'ясо 500\nм'ясний 50\nз'їзд' 900\nз'їзд 40\n"
        XCTAssertTrue(WordPrefixIndex(contents: contents).candidates(for: "м'я").isEmpty)

        let index = WordPrefixIndex(contents: contents, allowsApostrophes: true)
        XCTAssertEqual(index.candidates(for: "м'я").map(\.word), ["м'ясо", "м'ясний"])
        XCTAssertEqual(index.candidates(for: "з'ї").map(\.word), ["з'їзд"], "an entry ending in an apostrophe is skipped")
    }

    func testEveryTypedApostropheMatchesTheFoldedEntry() {
        let index = WordPrefixIndex(contents: "п\u{02BC}ять 500\n", allowsApostrophes: true)
        XCTAssertEqual(index.candidates(for: "п\u{2019}я").map(\.word), ["п'ять"])
        XCTAssertEqual(index.candidates(for: "п\u{02BC}я").map(\.word), ["п'ять"])
    }

    func testSuffixCompletesThroughAnApostropheInTheUsersStyle() {
        let candidates = [Candidate(word: "пам'ять", frequency: 500)]
        XCTAssertEqual(WordCompletionFallback.suffix(for: "пам", references: [], dictionaryCandidates: candidates), "'ять")
        XCTAssertEqual(WordCompletionFallback.suffix(for: "пам\u{02BC}", references: [], dictionaryCandidates: candidates), "ять")
        XCTAssertEqual(WordCompletionFallback.suffix(for: "м\u{2019}я", references: [],
                                                   dictionaryCandidates: [Candidate(word: "м'ясо", frequency: 9)]), "со")
        XCTAssertNil(WordCompletionFallback.suffix(for: "'па", references: [],
                                                 dictionaryCandidates: [Candidate(word: "'пам", frequency: 9)]),
                     "a prefix must start with a letter")
    }

    func testAllCapsPrefixWithAModifierApostropheGetsAnUppercasedSuffix() {
        let candidates = [Candidate(word: "пам'ять", frequency: 500)]
        XCTAssertEqual(WordCompletionFallback.suffix(for: "ПАМ\u{02BC}", references: [], dictionaryCandidates: candidates), "ЯТЬ")
    }

    func testDocumentWordsMatchAcrossApostropheVariants() {
        XCTAssertEqual(WordCompletionFallback.suffix(for: "сім'", references: ["сім\u{2019}я"], dictionaryCandidates: []), "я")
        XCTAssertEqual(WordCompletionFallback.suffix(for: "сі\u{02BC}", references: ["сі'мя"], dictionaryCandidates: []), "мя")
        XCTAssertEqual(WordCompletionFallback.suffix(for: "пам\u{02BC}", references: ["пам\u{2019}ятник\u{2019}ів"],
                                                   dictionaryCandidates: []), "ятник\u{02BC}ів",
                       "every apostrophe in the ending follows the one the user typed")
        XCTAssertEqual(WordCompletionFallback.suffix(for: "rock'", references: ["rock\u{2019}n\u{2019}roll"],
                                                   dictionaryCandidates: []), "n'roll")
        XCTAssertEqual(WordCompletionFallback.suffix(for: "сім", references: ["сім\u{2019}я"], dictionaryCandidates: []),
                       "\u{2019}я", "with no typed apostrophe the document word keeps its own")
    }

    /// Document words reach `suffix` through `referenceWords`, which must keep every apostrophe
    /// form inside a word rather than splitting сім’я into сім and я.
    func testReferenceWordsKeepApostrophesInsideWords() {
        for written in ["сім'я", "сім\u{2019}я", "сім\u{02BC}я"] {
            let words = WordCompletionFallback.referenceWords(precedingText: "", trailingText: written, glossary: "")
            XCTAssertEqual(words, [written], written)
            XCTAssertEqual(WordCompletionFallback.suffix(for: "сім\u{2019}", references: words, dictionaryCandidates: []),
                           "я", written)
        }
    }
}
