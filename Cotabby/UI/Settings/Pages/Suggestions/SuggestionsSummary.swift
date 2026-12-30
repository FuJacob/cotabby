import Foundation

// File overview:
// What the top of the Suggestions page says: an example as long as a real suggestion would be, and a
// sentence about it. Pure text, so the rules can be tested without drawing anything.

enum SuggestionsExample {
    static let typed = "I'll"

    /// As many words as a suggestion can have, so every range can be shown.
    private static let words = """
        have the draft ready for you by Friday afternoon, with notes on what changed since our last call \
        and why it matters to them, plus a short summary you can send to the rest of the team \
        and a list of the questions we still need to answer before launch
        """.split(separator: " ").map(String.init)
    /// Word counts at which the example can stop without sounding cut off.
    private static let naturalEnds = [1, 4, 6, 9, 11, 14, 18, 22, 24, 28, 31, 37, 43, 48, 50]

    /// What can follow on a new line, longest first.
    private static let secondLines = ["Let me know if anything changes.", "Talk soon.", "Thanks!"]
    /// Fewer words than this and the first line is not a sentence of its own.
    private static let shortestFirstLine = 4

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
        if allowsMoreLines, let lines = twoLines(in: range) { return lines }
        return line(wordCount(in: range))
    }

    /// Both lines together stay inside the range, because that is what it limits. Nil when it is too short.
    private static func twoLines(in range: SuggestionWordRange) -> String? {
        for secondLine in secondLines {
            let added = secondLine.split(separator: " ").count
            let first = naturalEnds.last { count in
                count >= shortestFirstLine && count + added >= range.lowWords && count + added <= range.highWords
            }
            if let first { return "\(line(first)).\n\(secondLine)" }
        }
        return nil
    }

    private static func line(_ count: Int) -> String {
        words.prefix(count).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: ","))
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
