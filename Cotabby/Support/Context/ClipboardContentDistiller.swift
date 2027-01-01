import Foundation

/// Picks which clipboard lines go into the prompt. Content that fits the prompt's clipboard section
/// passes through unchanged; longer content is filtered to the lines that share meaningful tokens
/// with the user's current prefix text.
///
/// Filtering content that already fits only does harm. The line with the answer rarely repeats a
/// word the user typed: after "reach the new office at", a copied address kept "Head office" and
/// lost the street. And because the lines kept follow the typed text, each newly matching word
/// rewrote a section near the front of the prompt and made llama re-decode everything after it.
enum ClipboardContentDistiller {
    private static let compactLineThreshold = 3
    private static let wholeClipboardCharacters = BaseCompletionPromptRenderer.maxClipboardCharacters
    private static let headFallbackCharacters = 300

    /// Returns a distilled version of `clipboard` containing only lines relevant to `prefixText`.
    ///
    /// - Clipboard that fits the prompt section, has ≤3 lines, or meets an empty `prefixText` is
    ///   returned as-is.
    /// - Longer clipboard keeps only lines whose tokens overlap with `prefixText`.
    /// - If no individual line overlaps, the first 300 characters are returned as a head fallback.
    static func distill(clipboard: String, prefixText: String) -> String {
        guard clipboard.count > wholeClipboardCharacters else { return clipboard }

        let lines = clipboard.components(separatedBy: "\n")
        guard lines.count > compactLineThreshold else { return clipboard }

        let prefixTokens = PromptContextSanitizer.significantTokens(from: prefixText)
        guard !prefixTokens.isEmpty else { return clipboard }

        let relevantLines = lines.filter { line in
            let lineTokens = PromptContextSanitizer.significantTokens(from: line)
            return !lineTokens.isDisjoint(with: prefixTokens)
        }

        if relevantLines.isEmpty {
            return String(clipboard.prefix(headFallbackCharacters))
        }

        return relevantLines.joined(separator: "\n")
    }
}
