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
/// - **Blank-line boundary**: in multi-line mode, `SuggestionTextNormalizer` truncates at the first
///   `\n\n` after real content so completions never spill into a second paragraph. Stopping as soon
///   as that break arrives skips decoding the discarded second paragraph while preserving identical
///   normalized output. Leading blank lines, `<think>` blocks, control markers, and leading
///   scaffolding labels stay exempt because the normalizer strips them before looking for `\n\n`,
///   and so does a break after text the model only repeats from the prompt.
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

    static func verdict(
        accumulated: String,
        tokensGenerated: Int,
        minimumTokens: Int = 2,
        minimumWords: Int = 0,
        singleLine: Bool = false,
        prompt: String = ""
    ) -> StopReason? {
        if containsScaffoldingStopMarker(accumulated) {
            return .scaffoldingMarker
        }

        guard tokensGenerated >= minimumTokens else {
            return nil
        }

        if !singleLine, hasContentBeforeBlankLine(accumulated, prompt: prompt) {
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

    /// True when `text` contains a blank-line paragraph break (`\n\n`) AFTER non-empty content that
    /// `SuggestionTextNormalizer` will keep, so anything decoded afterward is guaranteed to be
    /// discarded. Skips leading blank lines, `<think>` / control-marker / fence-tag prefixes, and
    /// leading scaffolding labels whose removal could turn the break into a leading newline.
    private static func hasContentBeforeBlankLine(_ text: String, prompt: String) -> Bool {
        // Fast path: most completions have no newline at all. Check UTF-8 bytes rather than
        // `Character` because Swift treats `\r\n` as one grapheme cluster that does not match `\n`.
        guard text.utf8.contains(0x0A) else { return false }
        let normalized = text.utf8.contains(0x0D) ? text.replacingOccurrences(of: "\r", with: "") : text
        guard let firstContent = normalized.firstIndex(where: { !$0.isWhitespace && !$0.isNewline }) else {
            return false
        }
        let body = normalized[firstContent...]
        guard let blankLine = body.range(of: "\n\n") else { return false }
        let prefix = body[..<blankLine.lowerBound]
        // Control markers, `<think>` blocks, and `<context_data>` tags are stripped before the
        // normalizer's blank-line cut, so let them run to completion rather than cutting mid-tag.
        guard !prefix.utf8.contains(UInt8(ascii: "<")), !prefix.utf8.contains(UInt8(ascii: "[")) else {
            return false
        }
        // A leading scaffolding label ("Task:\n\nreal text") is stripped before the blank-line cut.
        guard !SuggestionTextNormalizer.startsWithScaffoldingLabel(prefix) else { return false }
        // A model that starts by repeating the writer's text has that copy removed before the cut.
        // When everything before the break is such a copy, the break is not the suggestion's end.
        return !prompt.contains(prefix.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
