import Foundation

/// File overview:
/// Pure character-budget allocator for the base-model prompt.
///
/// Why this exists:
/// Once the base prompt carries optional context (a glossary, clipboard, screen OCR, the text after
/// the caret), an unbounded concatenation can crowd out the one thing that actually matters, the
/// caret text the model must continue, or blow the model's context window. This allocator lets each
/// section declare a priority and a min/max character budget; `allocate` fills sections
/// highest-priority-first within a total budget and truncates each to fit, so the caret text (given
/// the top priority and a guaranteed minimum) is never starved by a noisy screen capture.
///
/// Character-based, not tokenizer-based, on purpose: it keeps this layer pure and deterministic for
/// tests and free of a runtime dependency. It is a safe approximation (roughly 4 chars per token)
/// and can be swapped for a real token count later without changing the section contract.
struct PromptSection: Equatable, Sendable {
    /// Which end of the content to keep when it must be shortened. `beforeCursor` keeps its END
    /// (the text nearest the caret); `afterCursor` keeps its START (the text nearest the caret).
    enum Truncation: Equatable, Sendable {
        case preserveStart
        case preserveEnd
    }

    let name: String
    var content: String
    /// Higher priority is filled (and kept) first when the budget is tight.
    let priority: Int
    /// If the remaining budget can't fit at least this many characters, the section is dropped
    /// rather than included as a uselessly-tiny fragment. Use 0 to mean "include whatever fits".
    let minChars: Int
    let maxChars: Int
    let truncation: Truncation
    /// Live editor text must retain its exact caret boundary. Reference notes normally trim their
    /// edges, but opting in keeps spaces and newlines meaningful and counts them against the budget.
    var preservesWhitespace = false
    /// When set, a section that has to be shortened is shortened in whole steps of this many
    /// characters instead of to the exact character cap (see `stabilizedCap`). Nil keeps the
    /// exact cap.
    ///
    /// Why: the llama runtime reuses its KV cache only up to the first changed byte of the prompt,
    /// and on hybrid models (Qwen3.5, LFM2) any change before the near-caret checkpoint re-decodes
    /// the whole prompt. An exact cap moves with every keystroke once the budget binds: a growing
    /// caret prefix leaves a little less room for the screen excerpt each time, so its last
    /// characters (and everything after them) changed on almost every key. A stepped cap holds
    /// still until the budget moves a whole step, turning a cache miss per keystroke into one per
    /// step.
    var truncationStride: Int?
}

enum PromptSectionBudget {
    /// Fills sections by priority (descending, ties broken by original order for determinism) within
    /// `totalChars`. Each section is capped at `min(maxChars, contentLength, remainingBudget)`, gets
    /// dropped if that is below its `minChars`, and gets dropped if it becomes empty. Edge whitespace
    /// is trimmed unless the section explicitly preserves it. Surviving sections are returned in
    /// their ORIGINAL order so the caller keeps control of render order
    /// independently of fill priority.
    ///
    /// This is the token-aware fill with every character costing exactly one token: the
    /// characters-per-token density is then 1, so each cap and deduction is in characters.
    static func allocate(_ sections: [PromptSection], totalChars: Int) -> [PromptSection] {
        allocate(sections, totalTokens: totalChars, estimate: { $0.count })
    }

    /// Token-aware variant of `allocate`: the budget and remaining are counted in *estimated tokens*
    /// (via `estimate`) instead of characters, so a base model's real context window is respected more
    /// faithfully than a flat chars-per-token ratio — which matters most for code or non-Latin text,
    /// where that ratio is far from four. Each section's intrinsic `minChars`/`maxChars` still bound
    /// the content itself; the per-section token cap is converted to a character cap using that
    /// content's own character-per-token density, so the character-based `truncate` is reused as is.
    static func allocate(
        _ sections: [PromptSection],
        totalTokens: Int,
        estimate: (String) -> Int
    ) -> [PromptSection] {
        var remainingTokens = max(0, totalTokens)

        let fillOrder = sections.enumerated().sorted { lhs, rhs in
            lhs.element.priority == rhs.element.priority
                ? lhs.offset < rhs.offset
                : lhs.element.priority > rhs.element.priority
        }

        var kept: [Int: PromptSection] = [:]
        for (index, section) in fillOrder {
            guard remainingTokens > 0 else { break }
            let contentTokens = max(1, estimate(section.content))
            let charsPerToken = Double(section.content.count) / Double(contentTokens)
            let remainingChars = Int((Double(remainingTokens) * charsPerToken).rounded(.down))
            // Only a cap set by the shared budget moves while the user types; a section's own
            // `maxChars` is constant, so it is applied exactly and never stepped.
            let sectionCap = min(section.maxChars, section.content.count)
            let cap = remainingChars < sectionCap ? stabilizedCap(remainingChars, for: section) : sectionCap
            if cap < section.minChars {
                continue
            }
            let truncated = allocatedContent(for: section, characterCap: cap)
            guard !truncated.isEmpty else {
                continue
            }
            var copy = section
            copy.content = truncated
            kept[index] = copy
            // Clamp: a truncated slice can be token-denser than the section average, so deducting its
            // estimate could drive `remainingTokens` negative and wrongly drop the next section even
            // when it would fit. Floor at zero so over-deduction never reads as a hard stop.
            remainingTokens = max(0, remainingTokens - estimate(truncated))
        }

        return sections.indices.compactMap { kept[$0] }
    }

    /// Rounds a binding cap to the section's `truncationStride` so it changes only in whole steps.
    /// A start-kept section rounds its cap down. An end-kept section (the caret text) rounds the
    /// number of characters it drops from its start up, measured from the content's first
    /// character, so the kept text begins at the same character while it grows at the caret.
    /// A cap that would fall under `minChars` keeps the exact value: stability must never drop a
    /// required section (the caret text) the exact cap would have kept. An optional section
    /// stepped down to nothing is dropped, which is also stable.
    static func stabilizedCap(_ cap: Int, for section: PromptSection) -> Int {
        let length = section.content.count
        guard let stride = section.truncationStride, stride > 1, cap < length else { return cap }
        let stepped: Int
        switch section.truncation {
        case .preserveStart:
            stepped = (cap / stride) * stride
        case .preserveEnd:
            let dropped = length - max(0, cap)
            stepped = length - ((dropped + stride - 1) / stride) * stride
        }
        return stepped >= section.minChars ? max(0, stepped) : cap
    }

    private static func allocatedContent(for section: PromptSection, characterCap: Int) -> String {
        let text = truncate(section.content, toChars: characterCap, mode: section.truncation)
        return section.preservesWhitespace ? text : text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Truncates `text` to at most `chars`, keeping the start or the end per `mode`. Returns the
    /// input unchanged when it already fits, and the empty string when `chars <= 0`.
    static func truncate(_ text: String, toChars chars: Int, mode: PromptSection.Truncation) -> String {
        guard chars > 0 else { return "" }
        guard text.count > chars else { return text }
        switch mode {
        case .preserveStart:
            return String(text.prefix(chars))
        case .preserveEnd:
            return String(text.suffix(chars))
        }
    }
}
