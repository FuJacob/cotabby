import Foundation

/// Immutable exact-prefix vocabulary, built alongside each SymSpell dictionary off the main actor.
/// Correction edit distance has no role here: every returned word starts with the typed letters.
/// A sorted array permits bounded binary-search lookups without scanning 80,000 words per pause.
nonisolated struct WordPrefixIndex: Sendable {
    struct Candidate: Equatable, Sendable {
        let word: String
        let frequency: Int64
    }

    private let words: [Candidate]
    /// The dictionary's case rules, so a typed "İst" matches the lowercase entry "ist..." in Turkish.
    private let locale: Locale?
    /// Whether entries with an inner apostrophe, such as Ukrainian "м'ясо", are indexed. Their
    /// apostrophes are stored, and typed prefixes are matched, in the single folded ASCII form.
    private let allowsApostrophes: Bool

    init(contents: String, locale: Locale? = nil, allowsApostrophes: Bool = false) {
        self.locale = locale
        self.allowsApostrophes = allowsApostrophes
        words = contents.split(separator: "\n").compactMap { line in
            let fields = line.split(whereSeparator: { $0.isWhitespace })
            guard fields.count >= 2, let count = Int64(fields[1]), count > 0 else { return nil }
            // Fold before the letters-only test: Swift counts ʼ (U+02BC) as a letter, so an unfolded
            // "пʼять" would slip through as written and never match a folded prefix.
            let word = allowsApostrophes ? SpellingApostrophe.folded(String(fields[0])) : String(fields[0])
            if word.allSatisfy({ $0.isLetter }) {
                return Candidate(word: word, frequency: count)
            }
            guard allowsApostrophes, SpellingApostrophe.isLettersWithInnerApostrophes(word) else { return nil }
            return Candidate(word: word, frequency: count)
        }.sorted { $0.word < $1.word }
    }

    func candidates(for prefix: String) -> [Candidate] {
        let typed = allowsApostrophes ? SpellingApostrophe.folded(prefix) : prefix
        let prefix = typed.lowercased(with: locale)
        guard prefix.count >= 3 else { return [] }
        var low = 0
        var high = words.count
        while low < high {
            let middle = (low + high) / 2
            if words[middle].word < prefix { low = middle + 1 } else { high = middle }
        }
        var matches: [Candidate] = []
        while low < words.count, words[low].word.hasPrefix(prefix) {
            // A very broad prefix is ambiguous. Abstain rather than rank an arbitrary truncated
            // subset whose unseen candidates could have won.
            guard matches.count < 512 else { return [] }
            if words[low].word != prefix { matches.append(words[low]) }
            low += 1
        }
        return Array(matches.sorted {
            $0.frequency == $1.frequency ? $0.word < $1.word : $0.frequency > $1.frequency
        }.prefix(2))
    }
}

/// Pure local fallback and reference vocabulary for one request. The coordinator supplies only
/// bounded current-document text and the user's existing glossary; nothing is persisted or sent
/// to a backend. Reference words also prevent spelling checks from rejecting established jargon.
nonisolated enum WordCompletionFallback {
    static func referenceWords(precedingText: String, trailingText: String, glossary: String) -> Set<String> {
        var preceding = String(precedingText.suffix(4000))
        if let partial = CaretWordContext.unfinishedWord(in: preceding) {
            preceding.removeLast(partial.count)
        }
        let source = preceding + " " + trailingText.prefix(2000) + " " + glossary.prefix(1300)
        return Set(source.split(whereSeparator: { !$0.isLetter && !CaretWordContext.isConnector($0) })
            .filter { $0.first?.isLetter == true && $0.last?.isLetter == true }
            .map(String.init))
    }

    /// Unique document/glossary matches take precedence. Corpus candidates need a clear frequency
    /// margin; frequency is a fallback ranking signal, never permission to change typed letters.
    ///
    /// A prefix may contain an apostrophe after its first letter ("м'я", "пам'"). Every
    /// apostrophe variant compares equal, and the suffix uses the variant the user already typed.
    ///
    /// `locale` holds the case rules of the text's language. `dictionaryLocale` replaces it for the
    /// corpus candidates when their dictionary was chosen without the text deciding its language.
    static func suffix(
        for prefix: String, references: Set<String>, dictionaryCandidates: [WordPrefixIndex.Candidate],
        locale: Locale? = nil, dictionaryLocale: Locale? = nil
    ) -> String? {
        guard prefix.count >= 3, prefix.first?.isLetter == true,
              prefix.allSatisfy({ $0.isLetter || SpellingApostrophe.variants.contains($0) }) else { return nil }
        let loweredPrefix = comparable(prefix, locale: locale)
        let matches = references.filter {
            $0.count > prefix.count && comparable($0, locale: locale).hasPrefix(loweredPrefix)
        }
        let uniqueSpellings = Set(matches.map { comparable($0, locale: locale) })
        let word: String
        var wordLocale = locale
        if uniqueSpellings.count == 1, let match = matches.sorted().first {
            word = match
        } else if !matches.isEmpty {
            return nil
        } else {
            guard let first = dictionaryCandidates.first,
                  dictionaryCandidates.count == 1
                    || Double(first.frequency) >= Double(dictionaryCandidates[1].frequency) * 4 else { return nil }
            word = first.word
            wordLocale = dictionaryLocale ?? locale
        }
        guard word.count > prefix.count,
              comparable(String(word.prefix(prefix.count)), locale: wordLocale)
                == comparable(prefix, locale: wordLocale) else { return nil }
        let suffix = SpellingApostrophe.restoring(styleOf: prefix, in: String(word.dropFirst(prefix.count)))
        // ʼ counts as a letter in Swift but has no case, so it must not stop "ПАМʼ" reading as all caps.
        let letters = prefix.filter { $0.isLetter && !SpellingApostrophe.variants.contains($0) }
        return letters.allSatisfy({ $0.isUppercase }) ? suffix.uppercased(with: wordLocale) : suffix
    }

    /// Case- and apostrophe-insensitive form; folding is one character for one, so counts still align.
    private static func comparable(_ word: String, locale: Locale?) -> String {
        SpellingApostrophe.folded(word).lowercased(with: locale)
    }
}
