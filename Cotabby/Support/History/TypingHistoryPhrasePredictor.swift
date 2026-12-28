import Foundation

/// Predicts the rest of a phrase the user has typed many times before, without a model.
///
/// The idea: after "Best regards," the user writes "Robin" nearly every time; after "let me know"
/// they usually write "if you have any questions." A word-level n-gram table built from history
/// answers those instantly and in the user's exact wording, which a general model can only guess.
///
/// It is intentionally strict. A continuation is offered only when the same three words were
/// followed by the same next word at least `minimumCount` times and in at least `minimumShare` of
/// cases, and the chain stops at the first word history is unsure about. Anything less confident
/// falls through to the model, so a shortcut is either clearly right or absent.
///
/// Built off the main actor; `continuation(after:)` runs on the main actor per request and is a
/// handful of dictionary lookups.
///
/// Like `TypingHistoryIndex`, it has a base built from every record and a small patch for records
/// that changed since (`patched(adding:removing:)`): the patch holds signed counts (the new
/// versions added, the base versions taken off) that are summed with the base at lookup time.
///
/// A patched table never offers a phrase that a full build of the same records would not; at worst
/// it stays silent, or stops a word early, until the next full build. The base keeps no counts for
/// contexts it saw too rarely to matter, so when a patch touches such a context the missing counts
/// are assumed to be as many as they could be and all against the phrase (see `Evidence`). The
/// one other difference is capitalization: a word shared by several records can keep the spelling
/// of the record that changed until the next full build.
nonisolated struct TypingHistoryPhrasePredictor: Sendable {
    struct Limits: Equatable, Sendable {
        var maxWords: Int
        var allowsNewlines: Bool
    }

    private static let contextLength = 3
    private static let minimumCount: Int32 = 3
    private static let minimumShare = 0.6
    /// When the last three words were never seen together, the last two are tried instead. Two
    /// words predict less, so that fallback needs more evidence and a clearer winner.
    private static let backoffMinimumCount: Int32 = 5
    private static let backoffMinimumShare = 0.7
    /// Marks a context word history has never seen, so the three-word lookup misses cleanly.
    private static let unknownToken: Int32 = -1
    /// A one-word shortcut ("Robin" after "Best regards,") needs more evidence than a longer chain,
    /// because a single common word is more likely to be a coincidence.
    private static let minimumSingleWordCount: Int32 = 5
    private static let newlineToken = "\n"

    private struct Context: Hashable, Sendable {
        let first: Int32
        let second: Int32
        let third: Int32
    }

    private struct ShortContext: Hashable, Sendable {
        let first: Int32
        let second: Int32
    }

    /// Lowercased token -> id. Ids index `displayForms`.
    private let vocabulary: [String: Int32]
    /// The spelling to insert for each token, as the user last wrote it ("Robin", "POC").
    private let displayForms: [String]
    /// Next-token counts for contexts seen at least `minimumCount` times.
    private let continuations: [Context: [Int32: Int32]]
    /// Two-word fallback, kept only for pairs seen at least `backoffMinimumCount` times.
    private let shortContinuations: [ShortContext: [Int32: Int32]]
    /// What a patch layers over the base above; empty for a full build.
    private let patch: Patch

    /// Records that changed since the base was built, as signed counts over the base's tables.
    private struct Patch: Sendable {
        /// Words the base never saw, numbered on from the base's last id.
        var vocabulary: [String: Int32] = [:]
        /// Spellings from the newer records, for new and base ids alike.
        var displayForms: [Int32: String] = [:]
        /// Count changes for every context the patched records touch, frequent or not: new versions
        /// count up, base versions down.
        var continuations: [Context: [Int32: Int32]] = [:]
        var shortContinuations: [ShortContext: [Int32: Int32]] = [:]
    }

    init(records: [TypingHistoryRecord]) {
        var vocabulary: [String: Int32] = [:]
        var displayForms: [String] = []
        var sequences: [[Int32]] = []
        sequences.reserveCapacity(records.count)
        for record in records {
            var ids: [Int32] = []
            // Learn only from what the user typed, so names and phrasing in quoted replies below the
            // caret never become the user's shortcuts.
            for token in Self.tokens(in: record.typedText) {
                let key = token.lowercased()
                if let id = vocabulary[key] {
                    displayForms[Int(id)] = token
                    ids.append(id)
                } else {
                    let id = Int32(displayForms.count)
                    vocabulary[key] = id
                    displayForms.append(token)
                    ids.append(id)
                }
            }
            sequences.append(ids)
        }

        self.vocabulary = vocabulary
        self.displayForms = displayForms
        continuations = Self.continuationCounts(
            in: sequences, contextLength: Self.contextLength, minimumCount: Self.minimumCount, context: Self.context(in:before:)
        )
        shortContinuations = Self.continuationCounts(
            in: sequences, contextLength: 2, minimumCount: Self.backoffMinimumCount, context: Self.shortContext(in:before:)
        )
        patch = Patch()
    }

    private init(base: TypingHistoryPhrasePredictor, patch: Patch) {
        vocabulary = base.vocabulary
        displayForms = base.displayForms
        continuations = base.continuations
        shortContinuations = base.shortContinuations
        self.patch = patch
    }

    private static func context(in ids: [Int32], before index: Int) -> Context {
        Context(first: ids[index - 3], second: ids[index - 2], third: ids[index - 1])
    }

    private static func shortContext(in ids: [Int32], before index: Int) -> ShortContext {
        ShortContext(first: ids[index - 2], second: ids[index - 1])
    }

    /// This predictor's base with `adding` counted in and `removing` counted out.
    ///
    /// `removing` holds the versions of records that the base was built from (a record that was
    /// edited is removed in its old version and added in its new one); `adding` holds the current
    /// versions. An earlier patch is replaced, not stacked, so both cover everything that changed
    /// since the base was built. The base's tables are shared, not copied.
    func patched(adding: [TypingHistoryRecord], removing: [TypingHistoryRecord]) -> TypingHistoryPhrasePredictor {
        var patch = Patch()
        for record in removing {
            // Base versions: every token is in the base vocabulary. One that is not (the caller
            // passed a record the base never saw) cannot have been counted, so it is skipped.
            let ids = Self.tokens(in: record.typedText).map { vocabulary[$0.lowercased()] ?? Self.unknownToken }
            Self.count(ids, by: -1, into: &patch)
        }
        for record in adding {
            var ids: [Int32] = []
            for token in Self.tokens(in: record.typedText) {
                let key = token.lowercased()
                let id: Int32
                if let known = vocabulary[key] ?? patch.vocabulary[key] {
                    id = known
                } else {
                    id = Int32(displayForms.count + patch.vocabulary.count)
                    patch.vocabulary[key] = id
                }
                patch.displayForms[id] = token
                ids.append(id)
            }
            Self.count(ids, by: 1, into: &patch)
        }
        return TypingHistoryPhrasePredictor(base: self, patch: patch)
    }

    /// Adds `delta` for every context in `ids` that holds no unknown token.
    private static func count(_ ids: [Int32], by delta: Int32, into patch: inout Patch) {
        guard ids.count > 2 else { return }
        for index in 2..<ids.count {
            guard ids[index] != unknownToken, ids[index - 1] != unknownToken, ids[index - 2] != unknownToken else {
                continue
            }
            patch.shortContinuations[shortContext(in: ids, before: index), default: [:]][ids[index], default: 0] += delta
            guard index >= contextLength, ids[index - 3] != unknownToken else { continue }
            patch.continuations[context(in: ids, before: index), default: [:]][ids[index], default: 0] += delta
        }
    }

    private func displayForm(_ id: Int32) -> String {
        patch.displayForms[id] ?? displayForms[Int(id)]
    }

    /// The next words seen after one context, and how many more the base may have seen.
    private struct Evidence {
        let counts: [Int32: Int32]
        /// Occurrences that could be missing from `counts`: a context the base saw fewer than
        /// `minimumCount` times was dropped from its tables without a trace, so when a patch adds
        /// to it, up to `minimumCount - 1` earlier occurrences are unknown. They may all have been
        /// followed by another word, and are weighed as if they were.
        let possiblyMissing: Int32
    }

    /// Base counts plus the patch's, for a context whose total may reach `minimumCount`, else nil:
    /// a full build leaves rarer contexts out of its table entirely. `isNewToBase` says the base
    /// cannot have seen this context (it holds a word the base never saw), so nothing is missing.
    private static func merged<Key: Hashable>(
        _ key: Key, base: [Key: [Int32: Int32]], patch: [Key: [Int32: Int32]], minimumCount: Int32, isNewToBase: Bool
    ) -> Evidence? {
        guard let delta = patch[key] else { return base[key].map { Evidence(counts: $0, possiblyMissing: 0) } }
        var counts = base[key] ?? [:]
        for (id, change) in delta {
            counts[id, default: 0] += change
        }
        counts = counts.filter { $0.value > 0 }
        let possiblyMissing = base[key] == nil && !isNewToBase ? minimumCount - 1 : 0
        guard counts.values.reduce(0, +) + possiblyMissing >= minimumCount else { return nil }
        return Evidence(counts: counts, possiblyMissing: possiblyMissing)
    }

    /// Next-token counts for every context of `contextLength` words seen at least `minimumCount`
    /// times; `context` builds the key for the words just before `index`.
    ///
    /// Two passes keep memory bounded: count every context first, then collect next-token counts
    /// only for contexts frequent enough to ever produce a shortcut.
    private static func continuationCounts<Key: Hashable>(
        in sequences: [[Int32]],
        contextLength: Int,
        minimumCount: Int32,
        context: ([Int32], Int) -> Key
    ) -> [Key: [Int32: Int32]] {
        var contextCounts: [Key: Int32] = [:]
        for ids in sequences where ids.count > contextLength {
            for index in contextLength..<ids.count {
                contextCounts[context(ids, index), default: 0] += 1
            }
        }
        var continuations: [Key: [Int32: Int32]] = [:]
        for ids in sequences where ids.count > contextLength {
            for index in contextLength..<ids.count {
                let key = context(ids, index)
                guard let count = contextCounts[key], count >= minimumCount else { continue }
                continuations[key, default: [:]][ids[index], default: 0] += 1
            }
        }
        return continuations
    }

    /// The exact text to insert after `precedingText`, or nil when history is not confident.
    ///
    /// When the caret is inside a word ("Best reg"), the typed letters filter the first word and
    /// only its untyped remainder is returned ("ards, Robin"). Otherwise the result starts with
    /// the separating space.
    func continuation(after precedingText: String, limits: Limits) -> String? {
        let endsAtBoundary = precedingText.last.map { $0.isWhitespace } ?? true
        var tokens = Self.tokens(in: String(precedingText.suffix(400)))
        let partial = endsAtBoundary ? nil : tokens.popLast()
        guard tokens.count >= 2, var ids = contextIDs(for: tokens) else { return nil }

        var output = ""
        var words = 0
        var weakestCount = Int32.max
        var isFirstStep = true
        while words < limits.maxWords {
            let prefixFilter = isFirstStep ? partial?.lowercased() : nil
            guard let (nextID, count) = confidentNextToken(after: ids, prefix: prefixFilter) else { break }
            let token = displayForm(nextID)

            if token == Self.newlineToken {
                guard limits.allowsNewlines, !isFirstStep || partial == nil else { break }
                output += "\n"
            } else if isFirstStep, let partial {
                output += String(token.dropFirst(partial.count))
                words += 1
            } else {
                // A space separates words, except right after a line break or at the very start
                // when the field already ends in whitespace the user typed.
                let separator = output.hasSuffix("\n") || (output.isEmpty && endsAtBoundary) ? "" : " "
                output += separator + token
                words += 1
            }
            weakestCount = min(weakestCount, count)
            ids.append(nextID)
            isFirstStep = false
            if token.last.map({ ".!?".contains($0) }) == true { break }
        }

        let visible = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !visible.isEmpty else { return nil }
        if words < 2, weakestCount < Self.minimumSingleWordCount { return nil }
        return output.hasSuffix("\n") ? String(output.dropLast()) : output
    }

    /// The ids of the three words before the caret, or nil when history cannot answer.
    ///
    /// The two words nearest the caret must be known; the third may be new (it only selects the
    /// three-word table), in which case the two-word fallback answers.
    private func contextIDs(for tokens: [String]) -> [Int32]? {
        var ids: [Int32] = tokens.count >= Self.contextLength ? [] : [Self.unknownToken]
        for (offset, token) in tokens.suffix(Self.contextLength).enumerated() {
            let isNearCaret = offset >= min(tokens.count, Self.contextLength) - 2
            let key = token.lowercased()
            if let id = vocabulary[key] ?? patch.vocabulary[key] {
                ids.append(id)
            } else if isNearCaret {
                return nil
            } else {
                ids.append(Self.unknownToken)
            }
        }
        return ids
    }

    /// The next token history is confident about (its id and count): from the three-word table
    /// when it knows the context, otherwise from the stricter two-word fallback.
    private func confidentNextToken(after ids: [Int32], prefix: String?) -> (Int32, Int32)? {
        // A patch numbers the words the base never saw on from the base's last id.
        let firstNewID = Int32(displayForms.count)
        let context = Self.context(in: ids, before: ids.count)
        if let evidence = Self.merged(
            context, base: continuations, patch: patch.continuations, minimumCount: Self.minimumCount,
            isNewToBase: ids.suffix(Self.contextLength).contains { $0 >= firstNewID }
        ) {
            return confidentCandidate(
                in: evidence, prefix: prefix, minimumCount: Self.minimumCount, minimumShare: Self.minimumShare
            )
        }
        let shortContext = Self.shortContext(in: ids, before: ids.count)
        guard let evidence = Self.merged(
            shortContext, base: shortContinuations, patch: patch.shortContinuations, minimumCount: Self.backoffMinimumCount,
            isNewToBase: ids.suffix(2).contains { $0 >= firstNewID }
        ) else { return nil }
        return confidentCandidate(
            in: evidence, prefix: prefix, minimumCount: Self.backoffMinimumCount, minimumShare: Self.backoffMinimumShare
        )
    }

    private func confidentCandidate(
        in evidence: Evidence,
        prefix: String?,
        minimumCount: Int32,
        minimumShare: Double
    ) -> (Int32, Int32)? {
        let eligible = prefix.map { prefix in
            evidence.counts.filter { id, _ in
                let form = displayForm(id).lowercased()
                return form != Self.newlineToken && form.hasPrefix(prefix)
            }
        } ?? evidence.counts
        let total = eligible.values.reduce(0, +) + evidence.possiblyMissing
        guard let best = eligible.max(by: { $0.value < $1.value }), total > 0,
              best.value >= minimumCount, Double(best.value) / Double(total) >= minimumShare
        else { return nil }
        return (best.key, best.value)
    }

    /// Splits on spaces and tabs, keeping punctuation attached ("regards,") and turning each line
    /// break into its own token so sign-offs that span lines can be learned.
    ///
    /// Runs for every stored text on each rebuild, so it takes the scalar fast path when the text
    /// allows it (see `TypingHistoryTokenizer`) and the `Character` walk otherwise; both give the
    /// same tokens.
    static func tokens(in text: String) -> [String] {
        TypingHistoryTokenizer.whitespaceTokens(in: text, newlineToken: newlineToken) ?? characterTokens(in: text)
    }

    /// The original walk, for text whose graphemes span several scalars (combining marks, joined
    /// emoji, flags).
    private static func characterTokens(in text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        for character in text {
            if character.isNewline {
                if !current.isEmpty { tokens.append(current); current = "" }
                if tokens.last != newlineToken { tokens.append(newlineToken) }
            } else if character.isWhitespace {
                if !current.isEmpty { tokens.append(current); current = "" }
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }
}
