import Foundation

// File overview:
// What the top of the Suggestions page says: an example as long as a real suggestion would be, and a
// sentence about it. Pure text, so the rules can be tested without drawing anything.

enum SuggestionsExample {
    static let typed = "I'll"
    static let secondLine = "Let me know if anything changes."

    private static let words = """
        have the draft ready for you by Friday afternoon, with notes on what changed since our last call \
        and why it matters to them
        """.split(separator: " ").map(String.init)

    /// Word counts at which the example can stop without sounding cut off.
    private static let naturalEnds = [1, 4, 6, 9, 11, 14, 18, 22, 24]
    /// Above this the first line fills the box, and there is no room to show a second one.
    private static let longestWithSecondLine = 9

    static func suggestion(for settings: SuggestionSettingsModel) -> String {
        let range = settings.isUsingCustomWordCountRange
            ? SuggestionWordRange.clamped(low: settings.customWordCountLowWords, high: settings.customWordCountHighWords)
            : settings.selectedWordCountPreset.range
        return suggestion(
            range: range, showsFollowingWords: settings.showFollowingWords, allowsMoreLines: settings.isMultiLineEnabled
        )
    }

    static func suggestion(range: SuggestionWordRange, showsFollowingWords: Bool, allowsMoreLines: Bool) -> String {
        guard showsFollowingWords else { return words[0] }
        let count = wordCount(in: range)
        let line = words.prefix(count).joined(separator: " ")
        return allowsMoreLines && count <= longestWithSecondLine ? "\(line).\n\(secondLine)" : line
    }

    /// The longest good stopping point inside the range, or its upper end when it has none.
    static func wordCount(in range: SuggestionWordRange) -> Int {
        naturalEnds.last { $0 >= range.lowWords && $0 <= range.highWords } ?? min(range.highWords, words.count)
    }
}

enum SuggestionsSentence {
    static func parts(for settings: SuggestionSettingsModel) -> [SettingsSentencePart] {
        [.strong(settings.showFollowingWords ? settings.lengthPhrase : "One word"), .plain(" at a time. ")]
            + misspellingParts(settings.misspellingChoice)
    }

    static func misspellingParts(_ choice: MisspellingChoice) -> [SettingsSentencePart] {
        let example: [SettingsSentencePart] = [.misspelled("recieve"), .plain(" → "), .corrected("receive")]
        switch choice {
        case .ignore: return [.plain("Misspelled words are ignored.")]
        case .stayQuiet: return [.plain("Quiet after a misspelled word.")]
        case .offerFix: return [.plain("Offers fixes: ")] + example
        case .fix: return [.plain("Fixes typos for you: ")] + example
        }
    }
}
