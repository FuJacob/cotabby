import Foundation

/// File overview:
/// Centralizes the last-mile cleanup that turns raw model output into inline ghost text.
/// Both llama.cpp and Apple's Foundation Models backend feed through this helper so prompt
/// formatting quirks stay in one place instead of drifting across runtime implementations.
///
/// This type is intentionally pure. Given the same request and raw output, it always returns the
/// same normalized suggestion. That makes it safe to share across backends and easy to test later.

/// Why a raw completion was reduced to empty ghost text. Logging this lets on-device evaluation
/// separate "the model produced nothing usable" from "a safety or echo filter dropped a real
/// completion" — the two read identically once the text is empty, but they point at opposite fixes
/// (prompt/model tuning vs. an over-aggressive filter).
enum CompletionSuppressionReason: String, Sendable, Equatable {
    /// The model emitted only whitespace (or nothing) to begin with.
    case emptyGeneration
    /// Raw output existed but was entirely control markers, reasoning blocks, scaffolding labels,
    /// or newlines, so nothing survived normalization.
    case normalizedToEmpty
    /// The completion began by repeating text that already follows the caret.
    case duplicatesTrailingText
    /// The completion echoed the tail of the preceding text in full, leaving nothing new to add.
    case echoesPrecedingText
    /// Printable characters survived but carried control, replacement, invisible, or bidi-reordering
    /// scalars the safety gate rejects (see `InsertionSafetyGate`).
    case unsafeToInsert
    /// The runtime withheld the completion because its mean per-token log-probability fell below
    /// the confidence floor: the model itself was unsure, and showing nothing beats a guess.
    /// Attributed by the engine (the runtime reports it on `LlamaGenerationOutput`), not by the
    /// normalizer, which never sees the withheld text.
    case lowConfidence
    /// Nothing but punctuation or symbols survived: not a continuation the user can use.
    case noWordContent
    /// Closing punctuation offered right after the user typed a space.
    case punctuationAfterSpace
    /// Forum/chat UI residue, stray markup, or the model talking back about the prompt.
    case scaffolding
    /// A short word sequence looping back to back: the model was stuck.
    case repetitiveContent
    /// Most of the completion was lifted verbatim from the text just before the caret.
    case copiesPrecedingText
}

/// Outcome of normalizing one raw completion: the ghost text, plus the attributable reason when that
/// text is empty. `suppression` is always nil when `text` is non-empty.
struct SuggestionNormalizationResult: Equatable, Sendable {
    let text: String
    let suppression: CompletionSuppressionReason?
}

enum SuggestionTextNormalizer {
    /// Normalizes one raw completion and, when the result is empty, attributes the suppression to a
    /// specific cause. This is the distinction the logs need to tell "the model produced nothing
    /// usable" apart from "a safety/echo filter dropped a real completion" — without it, every empty
    /// outcome reads identically as a generic empty result.
    static func normalizeDetailed(
        _ rawSuggestion: String,
        for request: SuggestionRequest,
        promptEchoCandidates: [String] = []
    ) -> SuggestionNormalizationResult {
        let rawHadContent = !rawSuggestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let cleaned = cleanedBeforeCut(
            rawSuggestion, prompts: [request.prompt] + promptEchoCandidates,
            prefixText: request.prefixText, isMultiLine: request.isMultiLineEnabled
        )
        var normalized = cleaned.text
        let removedLeadingNewline = cleaned.removedLeadingNewline
        // A base model can also write out a whole preface sentence of the prompt after a real start
        // ("4 5.6 Sol\nThe user usually writes in"); keep only what came before it.
        normalized = PromptPrefaceEchoFilter.truncated(normalized)

        if request.isMultiLineEnabled {
            // Multi-line mode: keep content up to the first blank-line boundary (double newline)
            // to prevent runaway paragraph generation while still allowing multi-line completions.
            if let blankLine = normalized.range(of: "\n\n") {
                normalized = String(normalized[..<blankLine.lowerBound])
            }
            // A leading space can be the only boundary between the existing word and the next
            // one ("hearing" + " from you"). Trim only the trailing formatting here; the shared
            // seam handling below removes leading space when the field already supplies it.
            while let last = normalized.unicodeScalars.last,
                  CharacterSet.whitespacesAndNewlines.contains(last) {
                normalized.unicodeScalars.removeLast()
            }
        } else {
            // Skip whitespace-only leading lines, but retain ordinary leading spaces when no
            // newline was removed. Multiline output above keeps its existing formatting.
            let content = normalized.drop(while: { removedLeadingNewline && $0.isWhitespace })
            if let firstLine = content.split(separator: "\n", maxSplits: 1).first {
                normalized = String(firstLine)
            }
        }

        // If the model starts by repeating text that already exists after the caret, we treat the
        // suggestion as unusable. Showing only the remainder often produces confusing mid-word
        // ghosts, so the coordinator should regenerate instead.
        if TrailingDuplicationFilter.duplicatesTrailingText(
            normalized,
            trailingText: request.context.trailingText
        ) {
            return SuggestionNormalizationResult(text: "", suppression: .duplicatesTrailingText)
        }

        // Echo suppression: strip any leading words that repeat the tail of the preceding text.
        // Small models sometimes regurgitate the prompt suffix instead of continuing from it.
        // Word-by-word suffix–prefix overlap catches "hello world " → "world is great" and
        // strips "world" so the ghost text shows only " is great". A full collapse to empty here
        // means the model only re-emitted the preceding text, which we report distinctly below.
        let beforeEchoStrip = normalized
        normalized = stripEchoPrefix(normalized, precedingText: request.context.precedingText)
        let collapsedByEcho = !beforeEchoStrip.isEmpty && normalized.isEmpty

        // Flattening a leading line break must not glue two words together. Decide at the
        // surviving seam so echo cleanup, punctuation, existing whitespace and spaceless scripts
        // cannot turn the removed delimiter into an unwanted space. Multiline behavior stays intact.
        // The single-line branch discards the model's own whitespace after the newline, so this is
        // also the only place a space before "(for example)" or "$5" can be restored.
        if removedLeadingNewline, !request.isMultiLineEnabled,
           let first = normalized.first, let last = request.context.precedingText.last,
           startsNewToken(first),
           !first.unicodeScalars.contains(where: CaretWordContext.isUnspacedScript),
           !last.unicodeScalars.contains(where: CaretWordContext.isUnspacedScript),
           GhostSpaceBoundary.needsLeadingSpace(
               openingQuoteNormalized(normalized), precedingText: request.context.precedingText, boundary: .newWord
           ) {
            normalized = " " + normalized
        }

        // Deterministic space management runs AFTER echo suppression because stripping echoed
        // words can expose a leading space (e.g. "world is" → " is"). If the preceding text
        // already ends with whitespace we strip the leading space to prevent double-spacing.
        // When preceding text does NOT end with whitespace, the model's leading space (or the
        // inter-word space exposed by echo suppression) passes through — it's the word boundary
        // the user needs.
        if let lastScalar = request.context.precedingText.unicodeScalars.last,
           CharacterSet.whitespaces.contains(lastScalar) {
            normalized = String(normalized.drop(while: { $0.isWhitespace }))
        }

        // Final safety gate: never surface control characters, replacement glyphs, invisible or
        // bidi-reordering scalars, or whitespace-only output as ghost text. Returning empty makes the coordinator treat this
        // as "no suggestion" and regenerate rather than insert junk on Tab.
        guard InsertionSafetyGate.isSafeToInsert(normalized) else {
            return SuggestionNormalizationResult(
                text: "",
                suppression: suppressionForEmptyResult(
                    collapsedByEcho: collapsedByEcho,
                    rawHadContent: rawHadContent,
                    normalized: normalized
                )
            )
        }

        // Content shapes that are wrong whenever they appear (see `CompletionContentPolicy`).
        if let rejection = CompletionContentPolicy.rejection(for: normalized, precedingText: request.context.precedingText) {
            return SuggestionNormalizationResult(text: "", suppression: suppression(for: rejection))
        }

        // Hold the suggestion to the user's word-count preset (see `SuggestionLengthPolicy`).
        if let range = request.wordRange, !request.isMultiLineEnabled {
            normalized = SuggestionLengthPolicy.trimmed(normalized, minimum: range.lowWords, maximum: range.highWords)
        }

        return SuggestionNormalizationResult(text: normalized, suppression: nil)
    }

    /// Everything removed from the front of a raw completion before the cut that decides where the
    /// suggestion ends: control markers, reasoning, an echoed prompt or prefix, fence tags, leading
    /// formatting and scaffolding labels.
    ///
    /// One function, because `blankLineEndsSuggestion` must see exactly what the cut will see. It is
    /// `nonisolated` (callable off the main actor) for the decode thread that asks.
    private nonisolated static func cleanedBeforeCut(
        _ raw: String, prompts: [String], prefixText: String, isMultiLine: Bool
    ) -> (text: String, removedLeadingNewline: Bool) {
        let promptCleanup = strippingPromptEcho(
            withoutModelMarkup(raw), prompts: prompts, prefixText: prefixText, isMultiLine: isMultiLine
        )
        var normalized = promptCleanup.text
        // The Apple prompt fences untrusted context (`PromptDataFence`), and a model that writes a
        // fence tag out is echoing prompt structure. Removed after the whole-prompt echo above,
        // which can only match while the echo still carries the tags the prompt itself has.
        normalized = PromptDataFence.removingTags(from: normalized)

        var removedLeadingNewline = promptCleanup.removedLeadingNewline || leadingWhitespaceContainsNewline(normalized)
        normalized = normalized.trimmingCharacters(in: .controlCharacters.union(.newlines))

        // Small instruction-tuned models often emit one or more leading newlines before the actual
        // continuation text. We trim those formatting-only tokens first so a response like
        // "\ndelicious" does not get misread as "the first line is empty".
        //
        // We intentionally do this before collapsing to a single line. Otherwise the old logic
        // would split on the first newline, keep the empty prefix before it, and drop the real
        // continuation that followed.
        normalized = normalized.trimmingCharacters(in: .newlines)

        // Backstop for prompt-scaffolding hallucination. Small instruct models sometimes parrot the
        // prompt's section headers ("App:", "Text before caret:", "Continuation:") as the first
        // thing they emit: sometimes as their own line, sometimes inline before the real text, and
        // sometimes as labels the model invents that were never in our prompt at all. None of these
        // are valid ghost text. Stripping a leading run of known labels runs before the single-line
        // collapse so a model that stacks "Task:\nText before caret:\nreal continuation" still
        // surfaces the real continuation instead of collapsing to the first label line. This is a
        // best-effort catch, not the fix: the durable fix is feeding instruct models their own chat
        // template so instructions never read as content in the first place.
        let scaffoldingCleanup = stripLeadingScaffoldingLabels(normalized)
        normalized = scaffoldingCleanup.text
        removedLeadingNewline = removedLeadingNewline || scaffoldingCleanup.removedLeadingNewline
            || leadingWhitespaceContainsNewline(normalized)
        normalized = normalized.trimmingCharacters(in: .newlines)
        return (normalized, removedLeadingNewline)
    }

    /// `raw` without line-ending noise, chat-template markers and reasoning blocks.
    private nonisolated static func withoutModelMarkup(_ raw: String) -> String {
        var normalized = raw.replacingOccurrences(of: "\r", with: "")

        // Base models still carry the special tokens of the chat templates they were trained
        // alongside and can emit them as literal text. Strip that scaffolding so the UI layer stays
        // independent of backend formatting: opening/role markers are removed in place, and anything
        // from a stop marker onward (a hallucinated new turn) is truncated. See `ControlTokenMarkers`.
        normalized = ControlTokenMarkers.sanitize(normalized)

        // Thinking-capable models may emit <think>…</think> reasoning blocks. Strip them here so
        // the reasoning text never reaches the continuation logic below.
        return stripThinkBlocks(normalized)
    }

    /// Whether a multi-line suggestion streamed so far already ends at a blank line, so that nothing
    /// the model writes next can change what is shown. `DecodeStopPolicy` stops decoding on it.
    ///
    /// The answer comes from the same clean-up `normalizeDetailed` runs. A break that the clean-up
    /// removes (leading blank lines, one inside a reasoning block, one after an echo or a label) is
    /// therefore never mistaken for the end, and the first break that survives it always counts.
    nonisolated static func blankLineEndsSuggestion(_ raw: String, prompt: String, prefixText: String) -> Bool {
        // Runs once per token, and most completions have no line break at all. UTF-8 bytes, because
        // Swift reads "\r\n" as one `Character` that does not equal "\n".
        guard raw.utf8.contains(0x0A) else { return false }
        guard !mayStillBecomeEcho(withoutModelMarkup(raw), prompt: prompt, prefixText: prefixText) else {
            return false
        }
        // The clean-up trims both ends, which would hide a break that has only just arrived. The
        // probe letter stands for whatever comes next.
        let cleaned = cleanedBeforeCut(raw + "x", prompts: [prompt], prefixText: prefixText, isMultiLine: true).text
        guard let blankLine = cleaned.range(of: "\n\n") else { return false }
        let kept = cleaned[..<blankLine.lowerBound]
        // Only spaces so far: a label after the break would still be stripped together with it.
        guard !kept.allSatisfy(\.isWhitespace) else { return false }
        // The clean-up trims an invisible character off the very end of a completion but not from in front
        // of a second paragraph, where the insertion check then rejects the whole suggestion. Stopping here
        // would show text that is rejected today, so let the model finish and the same rule decide.
        let visibleEnd = kept.unicodeScalars.last { !CharacterSet.whitespacesAndNewlines.contains($0) }
        if let visibleEnd, CharacterSet.controlCharacters.contains(visibleEnd) { return false }
        // `PromptDataFence` tags are the one markup that may span lines, so an open "<" can still
        // turn into a tag that takes the break with it. A plain less-than sign ("< 100") cannot.
        if let open = kept.lastIndex(of: "<"), PromptDataFence.mayBecomeTag(cleaned[open...].dropLast()) {
            return false
        }
        return true
    }

    /// Whether `text` could still grow into an echo that `strippingPromptEcho` removes. Until that is
    /// settled, a blank line in it may be the writer's own ("Hi Sam,\n\nThanks") being repeated.
    /// The last character is left out because the next token can still change it (a combining accent).
    private nonisolated static func mayStillBecomeEcho(_ text: String, prompt: String, prefixText: String) -> Bool {
        let settled = String(text.dropLast())
        if prompt.hasPrefix(settled) || prefixText.hasPrefix(settled) { return true }
        guard !prompt.isEmpty, text.hasPrefix(prompt) else { return false }
        // The prefix is removed after a whole echoed prompt too.
        let afterPrompt = text.dropFirst(prompt.count)
            .trimmingCharacters(in: .controlCharacters.union(.newlines))
        return prefixText.hasPrefix(String(afterPrompt.dropLast()))
    }

    private static func suppression(for rejection: CompletionContentPolicy.Rejection) -> CompletionSuppressionReason {
        switch rejection {
        case .noWordContent: return .noWordContent
        case .punctuationAfterSpace: return .punctuationAfterSpace
        case .scaffolding: return .scaffolding
        case .repetitiveContent: return .repetitiveContent
        case .copiesPrecedingText: return .copiesPrecedingText
        }
    }

    /// Removes an echoed prompt (or, for Apple Intelligence's short task prompt, the echoed visible
    /// prefix) from the front of the output, retaining boundary evidence only for the surviving seam.
    private nonisolated static func strippingPromptEcho(
        _ text: String, prompts: [String], prefixText: String, isMultiLine: Bool
    ) -> (text: String, removedLeadingNewline: Bool) {
        var normalized = text
        var removedLeadingNewline = false
        for prompt in prompts {
            if !prompt.isEmpty, normalized.hasPrefix(prompt) {
                normalized.removeFirst(prompt.count)
                // A later echoed prompt replaces the seam; only its trailing delimiter matters.
                removedLeadingNewline = leadingWhitespaceContainsNewline(normalized)
                if removedLeadingNewline, !isMultiLine {
                    normalized = strippingLeadingFormatting(normalized, preserving: prefixText)
                } else {
                    normalized = normalized.trimmingCharacters(in: .controlCharacters.union(.newlines))
                }
            }
        }
        if !prefixText.isEmpty, normalized.hasPrefix(prefixText) {
            normalized.removeFirst(prefixText.count)
            // The newline preceded the echoed prefix, not its suffix (`sched` + `ule`). Any
            // newline exposed by this removal is detected by the caller at the new seam.
            removedLeadingNewline = false
        }
        return (normalized, removedLeadingNewline)
    }

    /// Tests each possible start before dropping formatting, so whitespace owned by an echoed
    /// prefix survives (`PROMPT\n schedule` with prefix ` sched` must leave only `ule`).
    private nonisolated static func strippingLeadingFormatting(_ text: String, preserving prefix: String) -> String {
        var remaining = text[...]
        let formatting = CharacterSet.controlCharacters.union(.whitespacesAndNewlines)
        while let first = remaining.first,
              first.unicodeScalars.allSatisfy({ formatting.contains($0) }),
              prefix.isEmpty || !remaining.hasPrefix(prefix) {
            remaining.removeFirst()
        }
        return String(remaining)
    }

    /// Whether the first character after a flattened line break begins a token of its own: a word,
    /// an opening bracket or quote, or a symbol such as "$" or an emoji. Closing, connecting and
    /// other punctuation ("," "." "!" "-" "%") attaches to whatever precedes it, so it never earns a
    /// space here. Straight quotes are opening by position: whitespace precedes them.
    private static func startsNewToken(_ character: Character) -> Bool {
        if character.isLetter || character.isNumber || character == "\"" || character == "'" {
            return true
        }
        guard let scalar = character.unicodeScalars.first else { return false }
        switch scalar.properties.generalCategory {
        case .openPunctuation, .initialPunctuation, .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol:
            return true
        default:
            return false
        }
    }

    /// `GhostSpaceBoundary` reads a leading straight quote as closing the word before the caret.
    /// After a removed line break it can only open a quotation, so judge it as the typographic
    /// opening quote; the seam's other rules (an unpaired quote or bracket before the caret) still apply.
    private static func openingQuoteNormalized(_ text: String) -> String {
        switch text.first {
        case "\"": return "\u{201C}" + text.dropFirst()
        case "'": return "\u{2018}" + text.dropFirst()
        default: return text
        }
    }

    /// Finds newline evidence even when spaces or tabs precede it in the leading formatting run.
    private nonisolated static func leadingWhitespaceContainsNewline(_ text: String) -> Bool {
        let trimmedCharacters = CharacterSet.controlCharacters.union(.whitespacesAndNewlines)
        return text.unicodeScalars.prefix(while: { trimmedCharacters.contains($0) })
            .contains(where: { CharacterSet.newlines.contains($0) })
    }

    /// Names the most specific cause of an empty normalization outcome at the safety gate. The gate
    /// rejects empty, whitespace-only, and control/replacement-glyph output alike, so we disambiguate
    /// here: an echo collapse and a genuinely-empty generation are very different signals on device.
    private static func suppressionForEmptyResult(
        collapsedByEcho: Bool,
        rawHadContent: Bool,
        normalized: String
    ) -> CompletionSuppressionReason {
        if collapsedByEcho {
            return .echoesPrecedingText
        }
        let survivingContent = !normalized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if survivingContent {
            // Real characters made it through but carried control/replacement glyphs the gate rejects.
            return .unsafeToInsert
        }
        // Nothing printable survived: either the model emitted only whitespace, or everything it
        // produced was control markers / reasoning / scaffolding that normalization stripped away.
        return rawHadContent ? .normalizedToEmpty : .emptyGeneration
    }

    /// Removes `<think>…</think>` reasoning blocks: complete blocks first, then any dangling open
    /// tag left when generation hit the token limit before the block was closed.
    private nonisolated static func stripThinkBlocks(_ text: String) -> String {
        // Both patterns below require a literal `<think>`, so this cheap scan lets the common case
        // (no reasoning block — the vast majority of completions) skip regex work entirely.
        // `String.range(of:options:.regularExpression)` compiles its pattern on every call, and
        // this runs on the per-prediction critical path.
        guard text.contains("<think>") else {
            return text
        }
        var result = text
        if let complete = result.range(of: "<think>[\\s\\S]*?</think>", options: .regularExpression) {
            result.replaceSubrange(complete, with: "")
        }
        if let dangling = result.range(of: "<think>[\\s\\S]*", options: .regularExpression) {
            result.replaceSubrange(dangling, with: "")
        }
        return result
    }

    /// Finds the longest suffix of `precedingText` (at any word offset) that matches a prefix
    /// of `suggestion`, then strips that overlap. Returns empty if the entire suggestion is echoed.
    ///
    /// The previous version only checked one alignment (last-N vs first-N). This version tries
    /// every starting offset in the preceding tail, so "hi i like" + "i like to eat" correctly
    /// finds the 2-word overlap "i like" starting at offset -2.
    private static func stripEchoPrefix(_ suggestion: String, precedingText: String) -> String {
        let suggestionWords = suggestion.split(whereSeparator: { $0.isWhitespace })
        guard !suggestionWords.isEmpty else { return suggestion }

        let precedingWords = precedingText.split(whereSeparator: { $0.isWhitespace })
        guard !precedingWords.isEmpty else { return suggestion }

        // Cap the search window — if the model echoes 15+ words something is deeply wrong
        // and the whole suggestion should be dropped by the empty-result guard anyway.
        let maxSearchDepth = min(precedingWords.count, 15)

        // Try every starting offset in the preceding tail. For each offset, check if the
        // words from that position to the end of preceding text match the start of the
        // suggestion. Track the longest overlap found.
        var bestOverlap = 0
        for startOffset in 1...maxSearchDepth {
            let tailSlice = precedingWords.suffix(startOffset)
            let headSlice = suggestionWords.prefix(startOffset)

            // Tail is longer than suggestion — can't fully match at this offset
            guard tailSlice.count == headSlice.count else { continue }

            let matches = zip(tailSlice, headSlice).allSatisfy {
                $0.0.caseInsensitiveCompare(String($0.1)) == .orderedSame
            }

            if matches {
                bestOverlap = startOffset
            }
        }

        guard bestOverlap > 0 else { return suggestion }

        if bestOverlap >= suggestionWords.count {
            return ""
        }

        // Slice the original string at the character position where the last echoed word ends,
        // preserving the original whitespace that follows it (typically the space between words).
        let lastEchoedWord = suggestionWords[bestOverlap - 1]
        let afterLastEchoed = lastEchoedWord.endIndex
        return String(suggestion[afterLastEchoed...])
    }

    /// Section-header labels Cotabby's prompts use, plus close variants small models tend to
    /// hallucinate. Matching is anchored to this known set so legitimate user text that merely
    /// contains a colon ("Note: buy milk", "TODO: ship it") is never treated as scaffolding.
    /// Ordered longest-first at match time so "Text before the caret:" wins over "Text before".
    private nonisolated static let scaffoldingLabels: [String] = [
        "Text before the caret:",
        "Text before caret:",
        "Text after the caret:",
        "Text after caret:",
        "User Profile Context:",
        "Your style preferences:",
        "Final instruction:",
        "Screen context:",
        "Screen content:",
        "User's clipboard:",
        "Continuation:",
        "Application:",
        "Task:",
        "App:"
    ]

    /// `scaffoldingLabels` ordered longest-first, computed once. The ordering is what makes
    /// "Text before the caret:" win over a shorter sibling; sorting on every call repeated that
    /// work on the per-prediction critical path for an identical result.
    private nonisolated static let labelsByLengthDescending: [String] = scaffoldingLabels.sorted { $0.count > $1.count }

    /// Removes a leading run of known prompt-scaffolding labels (see `scaffoldingLabels`), whether
    /// each sits on its own line or inline before the continuation. Only labels at the very start
    /// are stripped; a label appearing later in the text is left alone because by then it is far
    /// more likely to be real user content than echoed scaffolding.
    private nonisolated static func stripLeadingScaffoldingLabels(_ text: String) -> (text: String, removedLeadingNewline: Bool) {
        var working = text
        var removedLeadingNewline = false

        while true {
            // Look past leading whitespace/newlines to find the first real token. We only commit to
            // dropping that whitespace if a label actually matches; otherwise `working` is returned
            // untouched so the caller's existing leading-space handling still sees the original.
            let leading = String(working.drop(while: { $0.isWhitespace }))
            guard let label = labelsByLengthDescending.first(where: {
                leading.range(of: $0, options: [.caseInsensitive, .anchored]) != nil
            }) else {
                return (working, removedLeadingNewline)
            }
            removedLeadingNewline = removedLeadingNewline || leadingWhitespaceContainsNewline(working)
            working = String(leading.dropFirst(label.count))
        }
    }
}
