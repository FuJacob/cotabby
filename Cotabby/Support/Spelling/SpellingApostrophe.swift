import Foundation

/// Folds the apostrophe variants a writer may type onto the single ASCII form a bundled dictionary
/// stores, and puts the writer's variant back on a correction.
///
/// This is its own pure type because both halves must agree on what counts as an apostrophe: a
/// lookup that folded `ʼ` but a restore that ignored it would silently switch the user's spelling.
/// `SymSpellCorrector` uses it only for languages whose `foldsApostrophes` is true.
nonisolated enum SpellingApostrophe {
    static let canonical: Character = "'"
    /// ASCII apostrophe, right single quotation mark, and modifier letter apostrophe.
    static let variants: Set<Character> = ["'", "\u{2019}", "\u{02BC}"]

    static func folded(_ word: String) -> String {
        String(word.map { variants.contains($0) ? canonical : $0 })
    }

    /// True for a word of letters with apostrophes only between letters: "м'ясо", "aujourd'hui",
    /// but not "l'" or "'tis", whose apostrophe marks an elision at the word's edge.
    static func isLettersWithInnerApostrophes(_ word: String) -> Bool {
        guard word.first?.isLetter == true, word.last?.isLetter == true else { return false }
        var previousWasApostrophe = false
        for character in word {
            let isApostrophe = variants.contains(character)
            guard character.isLetter || isApostrophe, !(isApostrophe && previousWasApostrophe) else { return false }
            previousWasApostrophe = isApostrophe
        }
        return true
    }

    /// Rewrites the canonical apostrophes in `correction` with the first variant `typed` used. A
    /// typo with no apostrophe keeps the dictionary's ASCII form.
    static func restoring(styleOf typed: String, in correction: String) -> String {
        guard let style = typed.first(where: { variants.contains($0) }), style != canonical else {
            return correction
        }
        return String(correction.map { $0 == canonical ? style : $0 })
    }
}
