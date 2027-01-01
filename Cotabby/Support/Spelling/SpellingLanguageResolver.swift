import Foundation
import NaturalLanguage

/// Selects one enabled spelling dictionary from the text surrounding the current typo.
///
/// The resolver is deliberately conservative. A wrong dictionary can produce a fluent but
/// destructive correction, while returning `nil` simply falls back to `NSSpellChecker`. When only
/// one dictionary is enabled, the user's explicit choice wins without detection. With several
/// enabled dictionaries, Natural Language must identify one with sufficient confidence.
///
/// The active keyboard layout is only a tie-breaker: it picks a dictionary when the text cannot
/// (no context yet, or no confident hypothesis), and only one the text has not already made
/// unlikely (see `layoutTieBreaker`). People often type a word or two in another language without
/// switching layouts, so the text stays the stronger signal. A caller that changes text without
/// asking leaves the layout out and gets what the text alone decides.
nonisolated struct SpellingLanguageResolver: Sendable {
    /// Enough recent prose for reliable language identification without repeatedly scanning a large
    /// editor buffer on the typing path.
    private static let maximumContextCharacters = 800
    /// Short Latin-script words are often ambiguous across languages. Requiring a majority
    /// hypothesis keeps cases such as "hello" from selecting an arbitrary enabled dictionary.
    private static let minimumConfidence: Double = 0.55

    /// Returns the one enabled dictionary appropriate for `precedingText`, or `nil` when the
    /// language is ambiguous and native spell-check should rank the correction instead.
    ///
    /// `currentWordMayBeMisspelled` says how far the word itself can be trusted. A correction's word
    /// is a suspected typo, so any of its letters may be the mistake and the text before it decides.
    /// A completion only appends to what was typed, so a dictionary without one of those letters has
    /// nothing to offer and is ruled out before older text is considered.
    func resolve(
        precedingText: String,
        currentWord: String,
        enabledLanguages: [SpellingDictionaryLanguage],
        currentWordMayBeMisspelled: Bool = true,
        keyboardLanguage: SpellingDictionaryLanguage? = nil
    ) -> SpellingDictionaryLanguage? {
        guard !enabledLanguages.isEmpty else {
            return nil
        }
        if enabledLanguages.count == 1 {
            return enabledLanguages[0]
        }

        // A dictionary in another script cannot hold the word being typed. Without this, a Latin
        // typo after a Ukrainian sentence reaches Natural Language with only the Ukrainian sentence
        // as evidence (the typo is left out of the sample) and is sent to the Ukrainian list.
        var candidates = Self.languages(enabledLanguages, matchingScriptOf: currentWord)
        if !currentWordMayBeMisspelled {
            candidates = Self.languages(candidates, withLettersOf: currentWord)
        }
        if candidates.count <= 1 {
            return candidates.first
        }

        let sample = Self.contextSample(precedingText: precedingText, currentWord: currentWord)
        guard !sample.isEmpty else {
            let noEvidence = Dictionary(uniqueKeysWithValues: candidates.map { ($0, 0.0) })
            return Self.layoutTieBreaker(keyboardLanguage, currentWord: currentWord, samples: [], scores: noEvidence)
        }
        // A correction arrives with the delimiter that finished the word ("teh "), so its sample still
        // ends with the typo. One mistyped letter must not outvote the sentence before it, so that
        // sentence is read alone first, and the typo's letters only when it has none that decide.
        var samplesToRead = [sample]
        if let committed = CaretWordContext.committedWord(in: precedingText), committed.word == currentWord {
            let textThroughWord = String(precedingText.dropLast(committed.delimiter.count))
            samplesToRead.insert(Self.contextSample(precedingText: textThroughWord, currentWord: currentWord), at: 0)
        }
        for letters in samplesToRead {
            if let byLetters = Self.cyrillicLanguageByLetters(
                in: letters, currentWord: currentWord, enabledLanguages: candidates
            ) {
                return byLetters
            }
        }

        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = candidates.map(\.naturalLanguage)
        recognizer.processString(sample)

        let hypotheses = recognizer.languageHypotheses(withMaximum: candidates.count)
        let supportedScores = Dictionary(uniqueKeysWithValues: candidates.map {
            ($0, hypotheses[$0.naturalLanguage] ?? 0)
        })
        return Self.confidentLanguage(from: supportedScores) ?? Self.layoutTieBreaker(
            keyboardLanguage, currentWord: currentWord, samples: samplesToRead, scores: supportedScores
        )
    }

    /// Pure selection rule split from Apple's recognizer so confidence behavior can be tested
    /// deterministically even if Natural Language's model probabilities change between macOS releases.
    static func confidentLanguage(
        from scores: [SpellingDictionaryLanguage: Double]
    ) -> SpellingDictionaryLanguage? {
        guard let best = scores.max(by: { $0.value < $1.value }),
              best.value >= minimumConfidence else {
            return nil
        }
        return best.key
    }

    /// The keyboard layout's dictionary, when the text left the choice open and nothing in it speaks
    /// against that dictionary. `scores` holds every dictionary still possible for the word, with
    /// Natural Language's probability for it. The layout is ignored when:
    /// - its dictionary is not enabled or cannot spell the word, which includes a word with letters
    ///   from another script: no layout typed all of it;
    /// - another dictionary is more than twice as probable. With three or more enabled, "no majority"
    ///   can still mean French 0.5, Italian 0.45, English 0.05, and that is not a tie with English;
    /// - Cyrillic letters before the caret rule it out (щ and я are not Macedonian).
    static func layoutTieBreaker(
        _ keyboardLanguage: SpellingDictionaryLanguage?,
        currentWord: String,
        samples: [String],
        scores: [SpellingDictionaryLanguage: Double]
    ) -> SpellingDictionaryLanguage? {
        guard let keyboardLanguage, let score = scores[keyboardLanguage],
              scripts(of: currentWord).isSubset(of: [keyboardLanguage.dictionaryScript]),
              score * 2 >= scores.values.max() ?? 0 else {
            return nil
        }
        let isRuledOut = samples.contains { sample in
            let possible = cyrillicLanguagesLeftByLetters(
                in: sample, currentWord: currentWord, enabledLanguages: Array(scores.keys)
            )
            return possible.map { !$0.contains(keyboardLanguage) } ?? false
        }
        return isRuledOut ? nil : keyboardLanguage
    }

    /// Russian, Ukrainian, and Macedonian share the Cyrillic script, and Natural Language confuses
    /// them on short samples (it has no Macedonian model at all and labels Macedonian text
    /// Bulgarian). Letters that only some of these alphabets have settle it without guessing:
    /// і ї є ґ are Ukrainian, ы э ё ъ are Russian, ѓ ќ ѕ ј љ њ џ are Macedonian, and й щ ь ю я
    /// rule out Macedonian. A letter decides when exactly one enabled Cyrillic dictionary has it.
    /// Letters every bundled Cyrillic alphabet shares (а, и, о, ...) never decide, so with
    /// Ukrainian or Macedonian enabled beside a Latin-script language only their distinctive letters
    /// short-circuit detection. Only used when Macedonian or Ukrainian is enabled; in every other
    /// combination Natural Language chooses among the dictionaries that share the word's script.
    ///
    /// The letter closest to the caret decides. The sample spans up to 800 characters, so a
    /// Ukrainian sentence followed by Russian prose holds both sets; the word being typed belongs to
    /// the text around it, not to whichever language merely appeared somewhere earlier.
    ///
    /// While a dictionary in another script is still possible, the shortcut only covers the Cyrillic
    /// run nearest the caret. A non-Cyrillic letter before any decisive one (English typed after a
    /// Ukrainian sentence), or one in the word being typed, ends the scan so Natural Language judges
    /// the switch instead. With only Cyrillic dictionaries left there is no switch to judge, and a
    /// name such as `iPhone` inside a Macedonian sentence is skipped.
    static func cyrillicLanguageByLetters(
        in sample: String,
        currentWord: String = "",
        enabledLanguages: [SpellingDictionaryLanguage]
    ) -> SpellingDictionaryLanguage? {
        let possible = cyrillicLanguagesLeftByLetters(
            in: sample, currentWord: currentWord, enabledLanguages: enabledLanguages
        )
        return possible?.count == 1 ? possible?.first : nil
    }

    /// The scan behind `cyrillicLanguageByLetters`: every enabled Cyrillic dictionary the letters
    /// leave possible, or nil when no letter tells them apart. Kept separate because two dictionaries
    /// left out of three do not decide the language but still exclude the third from a layout guess.
    private static func cyrillicLanguagesLeftByLetters(
        in sample: String,
        currentWord: String,
        enabledLanguages: [SpellingDictionaryLanguage]
    ) -> Set<SpellingDictionaryLanguage>? {
        guard enabledLanguages.contains(.macedonian) || enabledLanguages.contains(.ukrainian) else { return nil }
        let otherScriptIsPossible = enabledLanguages.contains { $0.dictionaryScript != .cyrillic }
        if otherScriptIsPossible,
           currentWord.precomposedStringWithCanonicalMapping.contains(where: isNonCyrillicLetter) {
            return nil
        }
        let enabledAlphabets = cyrillicAlphabets.filter { enabledLanguages.contains($0.key) }
        // Nearer letters narrow the field and later (earlier-typed) letters only choose within it:
        // in `Ќе дојдам. Щастя`, щ and я rule out Macedonian, so the earlier ј cannot pick it back.
        var possible = Set(enabledAlphabets.keys)
        var foundEvidence = false
        // Composed form, so a decomposed ї (і + U+0308) matches the alphabet's ї.
        let letters = sample.precomposedStringWithCanonicalMapping.lowercased()
        for character in letters.reversed() where !sharedCyrillicLetters.contains(character) {
            if otherScriptIsPossible, isNonCyrillicLetter(character) {
                return nil
            }
            let owners = possible.filter { enabledAlphabets[$0]?.contains(character) == true }
            // A letter no remaining dictionary has says nothing about which of them is meant.
            guard !owners.isEmpty else { continue }
            possible = owners
            foundEvidence = true
            if possible.count == 1 {
                return possible
            }
        }
        return foundEvidence ? possible : nil
    }

    /// Keeps the dictionaries whose script can spell `word`: Cyrillic ones for a Cyrillic word,
    /// Hebrew for a Hebrew word, Latin-script ones for a Latin word, and none when no enabled
    /// dictionary uses the word's script. That includes scripts with no bundled dictionary: a short
    /// Greek word is within two edits of any two-letter entry, so English would turn `να` into `of`.
    /// A word with no letters, or letters from several scripts, gives no evidence and leaves the
    /// list unchanged.
    static func languages(
        _ enabledLanguages: [SpellingDictionaryLanguage], matchingScriptOf word: String
    ) -> [SpellingDictionaryLanguage] {
        let scripts = Self.scripts(of: word)
        guard scripts.count == 1, let script = scripts.first else { return enabledLanguages }
        return enabledLanguages.filter { $0.dictionaryScript == script }
    }

    private static func scripts(of word: String) -> Set<DictionaryScript> {
        Set(word.precomposedStringWithCanonicalMapping
            .filter { $0.isLetter && !SpellingApostrophe.variants.contains($0) }
            .map(DictionaryScript.init))
    }

    /// Drops the Cyrillic dictionaries whose alphabet lacks a letter of `word`: after a Russian
    /// sentence, `приві` can still only be the start of a Ukrainian word. When no enabled Cyrillic
    /// alphabet has every letter (`їы`, or a Latin word), the word says nothing about which of them
    /// is meant and the list stays unchanged.
    static func languages(
        _ enabledLanguages: [SpellingDictionaryLanguage], withLettersOf word: String
    ) -> [SpellingDictionaryLanguage] {
        let letters = Set(word.precomposedStringWithCanonicalMapping.lowercased()
            .filter { $0.isLetter && !SpellingApostrophe.variants.contains($0) })
        let able = enabledLanguages.filter { cyrillicAlphabets[$0]?.isSuperset(of: letters) ?? true }
        return able.contains { cyrillicAlphabets[$0] != nil } ? able : enabledLanguages
    }

    private static let cyrillicAlphabets: [SpellingDictionaryLanguage: Set<Character>] = [
        .russian: Set("абвгдеёжзийклмнопрстуфхцчшщъыьэюя"),
        .ukrainian: Set("абвгґдеєжзиіїйклмнопрстуфхцчшщьюя"),
        .macedonian: Set("абвгдѓежзѕијклљмнњопрстќуфхцчџш")
    ]

    /// Apostrophe variants are skipped: Swift counts ʼ as a letter, and Ukrainian writes it mid-word.
    /// The script comes from the base letter, so a decomposed ї (і + U+0308) is still Cyrillic.
    private static func isNonCyrillicLetter(_ character: Character) -> Bool {
        guard character.isLetter, !SpellingApostrophe.variants.contains(character) else { return false }
        return DictionaryScript(character) != .cyrillic
    }

    /// Letters in every bundled Cyrillic alphabet carry no signal about which one is being typed.
    private static let sharedCyrillicLetters: Set<Character> = cyrillicAlphabets.values
        .reduce(cyrillicAlphabets[.russian] ?? []) { $0.intersection($1) }

    /// Removes the current word when the text ends with it, so a malformed word cannot outweigh the
    /// valid sentence before it. When no earlier context exists, the word itself remains useful for
    /// script-distinct languages such as Hebrew and Russian.
    private static func contextSample(precedingText: String, currentWord: String) -> String {
        let contextWithoutWord: Substring
        if precedingText.hasSuffix(currentWord) {
            contextWithoutWord = precedingText.dropLast(currentWord.count)
        } else {
            contextWithoutWord = precedingText[...]
        }

        let trimmedContext = contextWithoutWord.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = trimmedContext.isEmpty ? currentWord : trimmedContext
        return String(source.suffix(maximumContextCharacters))
    }
}

/// The writing system a bundled dictionary's words use. Only scripts with a bundled dictionary are
/// named; a letter from any other script is `.other`, which no dictionary can spell.
nonisolated enum DictionaryScript: Equatable, Hashable {
    case latin, cyrillic, hebrew, other

    /// Judged by the character's first scalar, its base letter: combining marks such as the U+0308
    /// in a decomposed ї belong to no script of their own.
    init(_ character: Character) {
        switch character.unicodeScalars.first?.value ?? 0 {
        case 0x0041...0x024F, 0x1E00...0x1EFF: self = .latin
        case 0x0400...0x052F: self = .cyrillic
        case 0x0590...0x05FF, 0xFB1D...0xFB4F: self = .hebrew
        default: self = .other
        }
    }
}

nonisolated extension SpellingDictionaryLanguage {
    var dictionaryScript: DictionaryScript {
        switch self {
        case .english, .german, .spanish, .french, .italian, .turkish: return .latin
        case .russian, .ukrainian, .macedonian: return .cyrillic
        case .hebrew: return .hebrew
        }
    }
}

nonisolated private extension SpellingDictionaryLanguage {
    var naturalLanguage: NLLanguage {
        switch self {
        case .english: return .english
        case .german: return .german
        case .spanish: return .spanish
        case .french: return .french
        case .hebrew: return .hebrew
        case .italian: return .italian
        case .russian: return .russian
        case .turkish: return .turkish
        case .ukrainian: return .ukrainian
        // Natural Language has no Macedonian model and reports Macedonian text as Bulgarian, so
        // Bulgarian stands in for it when Macedonian competes with other enabled dictionaries.
        case .macedonian: return .bulgarian
        }
    }
}
