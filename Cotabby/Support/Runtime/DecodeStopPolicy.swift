import Foundation

/// Decides, during decoding, whether the completion accumulated so far should stop generation
/// early, and why.
///
/// The shipping decoder otherwise samples up to a fixed token budget and trims afterward, which lets
/// the model ramble past the point a suggestion is useful. Three early stops apply:
///
/// - **Sentence boundary**: the accumulated text ends at a natural sentence end. A short
///   minimum-token guard avoids degenerate instant stops (for example, the model's first token being
///   a lone period). `SentenceBoundaryClassifier` already rejects decimals, abbreviations, and list
///   markers, so this never truncates "e.g.", "3.14", or a numbered "1." mid-thought.
/// - **Scaffolding marker**: the accumulated text contains a chat-template stop marker
///   (`<|im_end|>` and friends). The normalizer already truncates the visible text at the first such
///   marker, so everything generated past it is guaranteed-discarded work; stopping at decode time
///   produces the identical suggestion while skipping the rest of the token budget, exactly in the
///   worst case where the model has drifted into template scaffolding. No minimum-token guard: a
///   marker means the model believes the turn is over, no matter how early it appears.
/// - **Blank-line boundary**: a multi-line suggestion ends at its first blank line, because
///   `SuggestionTextNormalizer` cuts it there, so a second paragraph is always decoded for nothing.
///   The normalizer itself says when a break is that cut (`blankLineEndsSuggestion`): breaks it
///   removes first, such as leading blank lines or one after an echo of the prompt, do not count.
///
/// All checks inspect only the already-accumulated string (at most a few hundred characters), so
/// they add no per-token vocabulary work in the decode loop.
nonisolated enum DecodeStopPolicy {
    /// Why decoding stopped early. Raw values feed the decode log's `stop_reason` field.
    enum StopReason: String {
        case sentenceBoundary = "sentence_boundary"
        case scaffoldingMarker = "scaffolding_marker"
        case blankLine = "blank_line"
    }

    /// `multiLinePrefixText` is the text before the caret in the request, and nil in single-line
    /// mode. Nil turns the blank-line stop off, so a caller that forgets it loses speed, not text.
    static func verdict(
        accumulated: String,
        tokensGenerated: Int,
        minimumTokens: Int = 2,
        minimumWords: Int = 0,
        prompt: String = "",
        multiLinePrefixText: String? = nil
    ) -> StopReason? {
        if containsScaffoldingStopMarker(accumulated) {
            return .scaffoldingMarker
        }

        guard tokensGenerated >= minimumTokens else {
            return nil
        }

        if let multiLinePrefixText, SuggestionTextNormalizer.blankLineEndsSuggestion(
            accumulated, prompt: prompt, prefixText: multiLinePrefixText
        ) {
            return .blankLine
        }

        // A sentence end before the preset's minimum word count ("report.") made one ghost a single
        // word and the next a whole phrase; let the model carry on into the next sentence instead.
        if minimumWords > 0, wordCount(of: accumulated) < minimumWords {
            return nil
        }
        return SentenceBoundaryClassifier.endsSentence(accumulated) ? .sentenceBoundary : nil
    }

    private static func wordCount(of text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace }).count
    }

    private static func containsScaffoldingStopMarker(_ text: String) -> Bool {
        // Cheap pre-filter: every stop marker starts with "<", so most prose never reaches the
        // per-marker scan.
        guard text.contains("<") else { return false }
        return ControlTokenMarkers.stopMarkers.contains { text.contains($0) }
    }
}
