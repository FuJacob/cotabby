import Foundation

/// The rules for the list of words Cotabby must not treat as misspelled.
///
/// A word joins the list when the user takes back an automatic fix, and leaves it when they remove it
/// in Settings. `SuggestionSettingsStore` saves the list and `CurrentWordSpellChecker` consults it.
/// Both use these functions, so what counts as the same word is decided in one place: letter case and
/// the kind of apostrophe do not matter (`Cottaby` at the start of a sentence, `’` typed for `'`).
///
/// This is not `BoundedTagList`, which keeps the first entries of a full list. Here the newest word is
/// the one the user just asked for, so a full list drops its oldest.
///
/// The words are text the user typed. They stay in the app's preferences on this Mac; never log them.
nonisolated enum KeptSpellings {
    /// Enough for years of names and jargon, while the list stays quick to check and to read.
    static let maximumCount = 200
    /// Longer than real words. It keeps a damaged preferences file from filling Settings.
    static let maximumLength = 64

    /// Cleans a stored list, oldest first: no blanks, no duplicates, no more than the cap.
    static func normalize(_ words: [String]) -> [String] {
        var seen = Set<String>()
        // Walk from the newest so that, of two spellings of one word, the newest stays.
        let newestFirst = words.reversed().compactMap { word -> String? in
            let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= maximumLength, seen.insert(key(trimmed)).inserted else { return nil }
            return trimmed
        }
        return newestFirst.prefix(maximumCount).reversed()
    }

    static func adding(_ word: String, to words: [String]) -> [String] {
        normalize(words + [word])
    }

    static func removing(_ word: String, from words: [String]) -> [String] {
        words.filter { key($0) != key(word) }
    }

    static func contains(_ word: String, in words: [String]) -> Bool {
        guard !words.isEmpty else { return false }
        let wanted = key(word)
        return words.contains { key($0) == wanted }
    }

    /// Two spellings with the same key are the same word.
    static func key(_ word: String) -> String {
        SpellingApostrophe.folded(word).lowercased()
    }
}
