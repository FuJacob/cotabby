import Foundation

/// File overview:
/// Pure policy that pauses autocomplete while the user is typing a whitespace-delimited token
/// beginning with a configured trigger prefix (such as `@` mentions in Slack, `#` channels, `/`
/// commands, or `:` emoji). Pausing at the request gate releases the accept key (`Tab`) back to
/// the host app's own popover while leaving the rest of the message eligible as soon as the user
/// moves past the token with whitespace.
///
/// Architectural role:
/// Lives under `Support/Suggestion/Request/` with no access to `UserDefaults`, overlays, or the
/// runtime. `SuggestionSettingsStore` and `SuggestionSettingsModel` normalize stored lists through
/// `normalize(_:)`, `SuggestionRequestFactory` consults `isSuppressed(precedingText:prefixes:)` at
/// every generation boundary, `SuggestionCoordinator` uses it to invalidate live sessions on
/// keystroke, and `CotabbyAppEnvironment` checks `suppressesInlineTrigger(_:prefixes:)` so
/// configured `:` or `/` prefixes do not collide with Cotabby's own inline pickers.
///
/// Marked `nonisolated` so pure callers and unit tests can evaluate the policy from any isolation
/// domain under the project's default `MainActor` isolation setting.
nonisolated enum TriggerPrefixSuppressionPolicy {
    /// Default triggers shipped on a fresh install: `@` covers mention popovers across chat, issue
    /// trackers, and email without interfering with normal prose.
    static let defaultPrefixes: [String] = ["@"]

    /// Tappable quick-add suggestions surfaced in Settings.
    static let suggestedPrefixes: [String] = ["@", "#", "/", ":"]

    /// Upper bounds keep stored preferences tidy and prevent accidental pastes of long text.
    static let maxPrefixes = 12
    static let maxPrefixLength = 16

    /// Leading prose openers that may wrap a trigger token without starting a separate word
    /// (for example `(@alice`, `[@alice`, `"@alice`, or `'@alice`). Checked progressively so an
    /// opener-shaped trigger such as `[[` still matches before any `[` is peeled away.
    private static let leadingProseOpeners = "([\"'“‘«‹"

    /// Canonicalizes a configured list of trigger prefixes by trimming surrounding whitespace,
    /// dropping entries that are empty or contain whitespace, bounding individual length, removing
    /// exact duplicates while preserving first-seen order, and capping the list size.
    ///
    /// Matching looks at one whitespace-delimited token, so a prefix such as `@team name` could never
    /// match. It is dropped whole rather than cut to `@team`, which would pause words the user did not
    /// ask for. Dropping it before the length bound also keeps this idempotent: the cut can never
    /// expose a trailing space that a later pass would trim into a different prefix.
    static func normalize(_ prefixes: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []

        for prefix in prefixes {
            let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { continue }

            let bounded = String(trimmed.prefix(maxPrefixLength))
            guard seen.insert(bounded).inserted else { continue }

            result.append(bounded)
            if result.count >= maxPrefixes { break }
        }

        return result
    }

    /// Returns `true` when the active whitespace-delimited token immediately before the caret
    /// starts with any configured trigger prefix.
    ///
    /// - Trailing whitespace ends the previous token, so `"@alice "` returns `false` and
    ///   completions resume for the rest of the sentence.
    /// - Mid-word occurrences such as `"alice@example.com"` or `"foo(@bar"` return `false`
    ///   because the token itself does not start with the trigger (even after stripping leading
    ///   prose openers).
    static func isSuppressed(precedingText: String, prefixes: [String]) -> Bool {
        guard !prefixes.isEmpty else { return false }

        let activeToken = activeTokenBeforeCaret(in: precedingText)
        guard !activeToken.isEmpty else { return false }

        // Test before peeling each leading prose opener so both `(@alice` (prefix `@`) and
        // `([[Note` (prefix `[[`) match, while non-opener characters stop the scan immediately.
        var candidate = activeToken
        while !candidate.isEmpty {
            if prefixes.contains(where: { !$0.isEmpty && candidate.hasPrefix($0) }) {
                return true
            }
            guard let first = candidate.first, leadingProseOpeners.contains(first) else {
                break
            }
            candidate = candidate.dropFirst()
        }
        return false
    }

    /// Returns `true` when an inline-command sigil (`:` for emoji or `/` for macros) is covered by
    /// the user's suppressed trigger prefixes. Gating Cotabby's inline pickers with this ensures
    /// adding `:` or `/` hands those sigils back to host apps (such as Slack's `:emoji:` or
    /// `/slash` menus) instead of letting Cotabby capture them.
    static func suppressesInlineTrigger(_ trigger: String, prefixes: [String]) -> Bool {
        guard !trigger.isEmpty else { return false }
        return prefixes.contains { !$0.isEmpty && trigger.hasPrefix($0) }
    }

    /// Slices the contiguous non-whitespace run ending at the caret without allocating an array of
    /// words across the whole document.
    private static func activeTokenBeforeCaret(in precedingText: String) -> Substring {
        var index = precedingText.endIndex
        while index > precedingText.startIndex {
            let previous = precedingText.index(before: index)
            if precedingText[previous].isWhitespace {
                break
            }
            index = previous
        }
        return precedingText[index...]
    }
}
