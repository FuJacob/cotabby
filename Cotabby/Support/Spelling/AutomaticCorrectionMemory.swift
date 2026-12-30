import Foundation

/// Remembers where Cotabby has just fixed a typo on its own, so it does so only once per place.
///
/// Undoing an automatic fix (Command-Z, or backspacing and typing the word again) leaves nothing to
/// observe but the result: the misspelled word is back, with a space after it, behind the same text.
/// Cotabby had replaced that word, so seeing it there again means the user wants it. Judging the
/// result covers every way of undoing without having to recognize any of them.
///
/// This is separate from `SuggestionDismissalMemory`, which forgets after 15 seconds and when the
/// text after the caret changes. Both would bring the fix back: the caret can rest behind the word
/// for longer than that, and a user may return to an earlier word once the sentence is finished.
///
/// A value owned by `SuggestionCoordinator` for the app's lifetime. It holds a little of the user's
/// text, in memory only, and is never logged or saved.
nonisolated struct AutomaticCorrectionMemory {
    /// One finished word in one document. `AutomaticCorrectionUndo` compares places too, so both agree
    /// on when a word stands where it stood before.
    struct Place: Equatable {
        let bundleIdentifier: String
        /// The end of the text before the word, enough to tell one place in a document from another.
        /// A field that starts empty (a chat box after sending) has no such text, so the same typo
        /// opening the next message is left alone too. Missing a fix there costs less than undoing one.
        let textBeforeWord: String
        /// In the form `KeptSpellings` compares: typing the word again with a capital, or with the curly
        /// apostrophe macOS puts in for a straight one, is still insisting on it.
        let word: String

        private static let textBeforeWordLength = 64

        /// Nil unless `precedingText` ends with a word and its space or punctuation mark.
        init?(precedingText: String, bundleIdentifier: String) {
            guard let committed = CaretWordContext.committedWord(in: precedingText) else { return nil }
            let textBeforeWord = precedingText.dropLast(committed.word.count + committed.delimiter.count)
            self.bundleIdentifier = bundleIdentifier
            self.textBeforeWord = String(textBeforeWord.suffix(Self.textBeforeWordLength))
            word = KeptSpellings.key(committed.word)
        }
    }

    private static let maximumPlaces = 8
    private var places: [Place] = []

    /// Notes that the word `precedingText` ends with is being replaced.
    mutating func recordCorrection(precedingText: String, bundleIdentifier: String) {
        guard let place = Place(precedingText: precedingText, bundleIdentifier: bundleIdentifier) else { return }
        places.removeAll { $0 == place }
        places.append(place)
        places = Array(places.suffix(Self.maximumPlaces))
    }

    /// Whether Cotabby already replaced this same word here, which means the user has put it back.
    func alreadyCorrected(precedingText: String, bundleIdentifier: String) -> Bool {
        guard let place = Place(precedingText: precedingText, bundleIdentifier: bundleIdentifier) else { return false }
        return places.contains(place)
    }
}
