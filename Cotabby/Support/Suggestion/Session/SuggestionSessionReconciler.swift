import Foundation

/// File overview:
/// Owns the pure interaction rules for an active suggestion session. This includes how live editor
/// state is reconciled against a buffered suggestion tail and how acceptance chunks are chosen.
///
/// Architectural role:
/// `SuggestionInteractionState` owns the mutable session state. This file owns the deterministic rules for
/// transforming that state when new editor input arrives.

/// How far the live field moved through the suggestion since the last reconciliation. Whether
/// that exhausted it is read from the reconciled session, and the wording for logs is the
/// coordinator's.
struct SuggestionSessionAdvancement: Equatable, Sendable {
    let advancedBy: Int
}

enum SuggestionSessionReconciliation: Equatable, Sendable {
    /// `nextLag` carries the updated publication lag back to its owner. The reconciler derives
    /// it; `SuggestionInteractionState` stores it.
    case valid(
        session: ActiveSuggestionSession,
        advancement: SuggestionSessionAdvancement?,
        nextLag: HostPublicationLag
    )
    case invalid(String)
}

/// Pure interaction policy for partial acceptance and live editor reconciliation.
enum SuggestionSessionReconciler {
    /// Advances the buffered session only when the user's direct typed characters exactly match
    /// the next expected suggestion tail.
    static func advanceIfTypedCharactersMatch(
        _ typedCharacters: String,
        session: ActiveSuggestionSession
    ) -> ActiveSuggestionSession? {
        // A correction replaces an existing word; matching its first letters is not acceptance
        // of an append-only tail. Only continuations can advance optimistically from key events.
        guard !session.kind.isCorrection, typedCharacters.isDirectTextMutation else {
            return nil
        }

        // User-authored input is allowed to cross the visible offer's boundary. Unlike Tab, typing
        // those characters does not accept anything unseen; it confirms more of the prediction and
        // should keep the following words ready instead of throwing away the session.
        guard session.predictedRemainingText.hasPrefix(typedCharacters) else {
            return nil
        }

        return session.advancing(by: typedCharacters.count)
    }

    /// Reconciles the active suggestion session with live AX editor state, tolerating the text
    /// the host is still known to owe (`lag`) and reporting what it owes afterwards.
    static func reconcile(
        session: ActiveSuggestionSession,
        with liveContext: FocusedInputContext,
        lag: HostPublicationLag
    ) -> SuggestionSessionReconciliation {
        switch reconcileText(session: session, with: liveContext, lag: lag) {
        case let .valid(reconciledSession, advancement, nextLag):
            return .valid(
                session: reconciledSession,
                advancement: advancement,
                nextLag: nextLag.retiringPublishedTypedInput(in: liveContext, session: reconciledSession)
            )
        case let .invalid(reason):
            return .invalid(reason)
        }
    }

    private static func reconcileText(
        session: ActiveSuggestionSession,
        with liveContext: FocusedInputContext,
        lag: HostPublicationLag
    ) -> SuggestionSessionReconciliation {
        // The synthetic-insert window only covers the insert it was armed for: once the session
        // has moved past that consumed count, a stale snapshot is no longer explained by it.
        let isAwaitingInsertedTextSync = lag == .awaitingSyntheticInsert(consumedCount: session.consumedCharacterCount)

        // Text may be identical in two conversations. Validate the writing session before even
        // the post-insertion AX-lag tolerance, which must never authorize a different target.
        // `continues`, not `==`: a surface fact the live poll failed to read is not a new target
        // (see `FocusedInputSessionIdentity.continues`).
        guard liveContext.sessionIdentity.continues(session.baseContext.sessionIdentity) else {
            return .invalid("Overlay hidden because the focused field changed.")
        }

        guard liveContext.selection.length == 0 else {
            return .invalid("Overlay hidden because text is selected.")
        }

        let text = ComparedText(session: session, liveContext: liveContext)

        if let trailingTextReconciliation = reconcileTrailingText(
            text: text,
            session: session,
            lag: lag,
            isAwaitingInsertedTextSync: isAwaitingInsertedTextSync
        ) {
            return trailingTextReconciliation
        }

        if let prefixReconciliation = reconcilePrefixAnchor(
            text: text,
            session: session,
            lag: lag,
            isAwaitingInsertedTextSync: isAwaitingInsertedTextSync
        ) {
            return prefixReconciliation
        }

        var nextLag = lag
        let consumedSuffix = String(
            Self.spaceNormalized(text.livePreceding).dropFirst(text.basePreceding.count)
        )
        if let consumedTextReconciliation = reconcileConsumedSuggestionText(
            session: session,
            consumedSuffix: consumedSuffix,
            lag: lag,
            isAwaitingInsertedTextSync: isAwaitingInsertedTextSync
        ) {
            return consumedTextReconciliation
        }

        // AX caught up with the synthetic insert.
        if case .awaitingSyntheticInsert = lag, consumedSuffix.count >= session.consumedCharacterCount {
            nextLag = .settled
        }

        guard consumedSuffix.count >= session.consumedCharacterCount else {
            // The tap observes a matching character before the host handles it. A stale AX prefix
            // is therefore expected until that character publishes. Unlike synthetic insertion,
            // ordinary typing never excuses a changed prefix, suffix, selection, or focus event:
            // all those guards have already passed before this narrowly scoped tolerance applies.
            if case let .awaitingTypedInput(unpublished) = lag,
               unpublished.upperBound == session.consumedCharacterCount,
               unpublished.contains(consumedSuffix.count),
               liveContext.focusChangeSequence == session.baseContext.focusChangeSequence {
                return tolerateTransientPostInsertionLag(session: session, lag: lag)
            }
            // Same AX lag protection: if we just Tab-inserted, the preceding text hasn't updated yet.
            if isAwaitingInsertedTextSync {
                return tolerateTransientPostInsertionLag(session: session, lag: lag)
            }

            return .invalid("Overlay hidden because the active suggestion was partially undone.")
        }

        let reconciledSession = session.withConsumedCharacters(consumedSuffix.count)
        guard consumedSuffix.count != session.consumedCharacterCount else {
            return .valid(
                session: reconciledSession,
                advancement: nil,
                nextLag: nextLag
            )
        }

        return .valid(
            session: reconciledSession,
            advancement: SuggestionSessionAdvancement(
                advancedBy: consumedSuffix.count - session.consumedCharacterCount
            ),
            nextLag: nextLag
        )
    }

    /// The text the session is compared on: the field's text before and after the caret, at the
    /// suggestion's start and now. A terminal screen (`TerminalAppDetector.isTerminalScreenField`)
    /// is one field holding the whole screen, so it is compared on the caret's own line only: the
    /// rest of the screen redraws by itself (a status line's counters, a spinner, agent output),
    /// and comparing it dropped the suggestion on every redraw, a few hundred milliseconds after
    /// it appeared.
    struct ComparedText: Equatable {
        let basePreceding: String
        let livePreceding: String
        let baseTrailing: String
        let liveTrailing: String

        init(session: ActiveSuggestionSession, liveContext: FocusedInputContext) {
            let base = session.baseContext
            guard TerminalAppDetector.isTerminalScreenField(bundleIdentifier: liveContext.bundleIdentifier) else {
                basePreceding = base.precedingText
                livePreceding = liveContext.precedingText
                baseTrailing = base.trailingText
                liveTrailing = liveContext.trailingText
                return
            }
            basePreceding = Self.lineBeforeCaret(base.precedingText)
            livePreceding = Self.lineBeforeCaret(liveContext.precedingText)
            baseTrailing = Self.lineAfterCaret(base.trailingText)
            liveTrailing = Self.lineAfterCaret(liveContext.trailingText)
        }

        /// The caret line's text before the caret: everything after the last line break.
        static func lineBeforeCaret(_ precedingText: String) -> String {
            guard let lineBreak = precedingText.lastIndex(of: "\n") else { return precedingText }
            return String(precedingText[precedingText.index(after: lineBreak)...])
        }

        /// The caret line's text after the caret, up to the next line break, without the blank
        /// cells that pad it. A terminal row is a fixed width of cells, so the blanks after the
        /// caret shrink by one with every inserted character (measured: 183 -> 176 after a
        /// 7-character Tab accept on a 230-column prompt line) without any text after the caret
        /// changing. The blanks are trailing, or a gap before right-aligned text (a shell's right
        /// prompt), so trailing blanks go and any run of them reads as one space. A single space
        /// between words stays: `foo bar` becoming `foobar` is an edit after the caret.
        static func lineAfterCaret(_ trailingText: String) -> String {
            let line = trailingText.firstIndex(of: "\n").map { trailingText[..<$0] } ?? trailingText[...]
            var compared = ""
            var pendingBlank = false
            for character in line {
                if character.isWhitespace {
                    pendingBlank = true
                    continue
                }
                if pendingBlank { compared.append(" ") }
                pendingBlank = false
                compared.append(character)
            }
            return compared
        }
    }

    /// Keeps the session and the lag exactly as they were: the snapshot is older than the text
    /// the session already counts, so it proves nothing about either.
    private static func tolerateTransientPostInsertionLag(
        session: ActiveSuggestionSession,
        lag: HostPublicationLag
    ) -> SuggestionSessionReconciliation {
        .valid(session: session, advancement: nil, nextLag: lag)
    }

    /// Text with every non-breaking space read as a plain space. Chromium's contenteditable stores
    /// a space typed at the end of a line as U+00A0 and turns it back into U+0020 once the next
    /// character arrives (measured live in Chrome: typing the space the ghost suggested read as
    /// "typed text diverged", and the next letter as "text no longer matches the anchor"). Both
    /// forms are the same keystroke to the user, so every comparison here treats them alike;
    /// the two are one UTF-16 unit each, so offsets are unchanged.
    static func spaceNormalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    private static func reconcileTrailingText(
        text: ComparedText,
        session: ActiveSuggestionSession,
        lag: HostPublicationLag,
        isAwaitingInsertedTextSync: Bool
    ) -> SuggestionSessionReconciliation? {
        guard spaceNormalized(text.liveTrailing) != spaceNormalized(text.baseTrailing) else {
            return nil
        }

        // Chromium editors can briefly publish a selection/caret update before their surrounding
        // text snapshot catches up. Right after Tab insertion that makes the trailing-text slice
        // look changed even though the active suggestion tail is still valid.
        if isAwaitingInsertedTextSync,
           spaceNormalized(text.livePreceding).hasPrefix(spaceNormalized(text.basePreceding)) {
            return tolerateTransientPostInsertionLag(session: session, lag: lag)
        }

        let before = (text.baseTrailing as NSString).length
        let after = (text.liveTrailing as NSString).length
        return .invalid("Overlay hidden because text after the caret changed (\(before) -> \(after) chars).")
    }

    private static func reconcilePrefixAnchor(
        text: ComparedText,
        session: ActiveSuggestionSession,
        lag: HostPublicationLag,
        isAwaitingInsertedTextSync: Bool
    ) -> SuggestionSessionReconciliation? {
        guard !spaceNormalized(text.livePreceding).hasPrefix(spaceNormalized(text.basePreceding)) else {
            return nil
        }

        // The inverse Chromium race can also happen: the trailing text is already stable, but the
        // prefix before the caret still reflects the pre-insertion snapshot. In that case we wait
        // for AX to settle instead of eagerly killing the session.
        if isAwaitingInsertedTextSync {
            return tolerateTransientPostInsertionLag(session: session, lag: lag)
        }

        return .invalid("Overlay hidden because text before the caret no longer matches the suggestion anchor.")
    }

    private static func reconcileConsumedSuggestionText(
        session: ActiveSuggestionSession,
        consumedSuffix: String,
        lag: HostPublicationLag,
        isAwaitingInsertedTextSync: Bool
    ) -> SuggestionSessionReconciliation? {
        guard !spaceNormalized(session.fullText).hasPrefix(consumedSuffix) else {
            return nil
        }

        // If we just inserted via Tab, AX may still show stale text. Trust the sentinel for one
        // reconciliation cycle instead of invalidating the whole session.
        if isAwaitingInsertedTextSync {
            return tolerateTransientPostInsertionLag(session: session, lag: lag)
        }

        return .invalid("Overlay hidden because typed text diverged from the active suggestion.")
    }

    /// Accepts optional leading whitespace plus the next visible token.
    ///
    /// When `autoAcceptTrailingPunctuation` is false, punctuation that trails a word is treated as
    /// its own acceptance part: the chunk stops after the word's last alphanumeric character so a
    /// user can accept "you" without being forced to also take the "?" in "you?". The leftover
    /// punctuation is returned whole on the next call. Punctuation that sits inside a word
    /// (the apostrophe in "don't", the interior dots in "U.S.A") is preserved because it is not
    /// trailing.
    ///
    /// This is intentionally a user-facing chunking rule rather than a model-token rule.
    static func nextAcceptanceChunk(
        from remainingText: String,
        autoAcceptTrailingPunctuation: Bool = true
    ) -> String {
        guard !remainingText.isEmpty else {
            return ""
        }

        var index = remainingText.startIndex
        while index < remainingText.endIndex, remainingText[index].isWhitespace {
            index = remainingText.index(after: index)
        }

        let tokenStart = index
        while index < remainingText.endIndex, !remainingText[index].isWhitespace {
            index = remainingText.index(after: index)
        }

        // Space-less scripts (CJK, Japanese, Korean, Thai, ...) put no whitespace between words, so the
        // whitespace scan above swallows an entire run as a single "word". When the token begins with
        // such a script, segment it with ICU word breaking and accept only the first word, so one Tab
        // advances by a single word the way it does in space-delimited text. Space-delimited scripts
        // never enter this branch, so Latin / Cyrillic / Arabic acceptance stays byte-for-byte unchanged.
        if tokenStart < index,
           remainingText[tokenStart].beginsSpacelessScriptWord,
           let wordEnd = firstSegmentedWordEnd(in: remainingText, from: tokenStart, notPast: index) {
            // Bind an immediately following CJK punctuation run to the word so one Tab accepts
            // "読み、" as a unit. Without this the punctuation would lead the *next* token, and a
            // punctuation-led token skips ICU segmentation entirely, so in flat text it would swallow
            // everything up to the next whitespace in a single accept.
            index = endOfCJKPunctuationRun(in: remainingText, from: wordEnd, notPast: index)
        } else if tokenStart < index,
                  remainingText[tokenStart].bindsToPrecedingSpacelessWord
                  || remainingText[tokenStart].isCJKOpeningBracket {
            // A token can also begin with CJK punctuation: closers/commas when the previous chunk
            // ended exactly at the word (a typed-through advance), and opening brackets always,
            // because an opener belongs to the *next* word so the trailing-binding above never
            // consumes it. Peel the punctuation run as its own chunk instead of falling through to
            // the whitespace scan, which would swallow everything up to the next whitespace.
            index = endOfCJKPunctuationRun(in: remainingText, from: tokenStart, notPast: index, includingOpeners: true)
        }

        // With trailing-punctuation auto-accept off, peel any trailing punctuation (including a CJK
        // run just bound above) back off the chunk, so `資料、` accepts as `資料` and the comma waits
        // for the next Tab. This intentionally overrides the binding for word granularity; the phrase
        // walker re-accumulates the comma regardless, so phrase output is unchanged either way. A
        // punctuation-only token survives whole because `wordEndTrimmingTrailingPunctuation` returns
        // nil when there is no word character to trim back to, so the peeled chunk is never empty.
        if !autoAcceptTrailingPunctuation,
           let wordEnd = wordEndTrimmingTrailingPunctuation(in: remainingText, from: tokenStart, to: index) {
            index = wordEnd
        }

        // A token with no word in it (". I'll", ", and") is punctuation the model attached to the
        // previous word; on its own it is not worth a keypress, so it binds to the word that
        // follows and one Tab accepts ". I'll". With trailing punctuation set to accept separately
        // the user has asked for punctuation as its own step, so the token stays alone.
        if autoAcceptTrailingPunctuation, tokenStart < index,
           let bound = wordBoundToLeadingPunctuation(in: remainingText, punctuation: tokenStart..<index) {
            index = bound
        }

        return String(remainingText[..<index])
    }

    /// The end of the whitespace-delimited word after a punctuation-only token, or nil when the
    /// token holds a word character, belongs to a space-less script, or nothing word-like follows.
    private static func wordBoundToLeadingPunctuation(
        in text: String,
        punctuation: Range<String.Index>
    ) -> String.Index? {
        let first = text[punctuation.lowerBound]
        guard !text[punctuation].contains(where: \.isAcceptanceWordCharacter),
              !first.beginsSpacelessScriptWord, !first.bindsToPrecedingSpacelessWord, !first.isCJKOpeningBracket
        else { return nil }
        var next = punctuation.upperBound
        while next < text.endIndex, text[next].isWhitespace {
            next = text.index(after: next)
        }
        let wordStart = next
        while next < text.endIndex, !text[next].isWhitespace {
            next = text.index(after: next)
        }
        guard wordStart < next, text[wordStart..<next].contains(where: \.isAcceptanceWordCharacter),
              !text[wordStart].beginsSpacelessScriptWord
        else { return nil }
        return next
    }

    /// The index just past the first ICU word in `text[from..<limit]`, or nil when segmentation finds
    /// no word there. Only the space-less-script branch of `nextAcceptanceChunk` calls this; the result
    /// is clamped to `limit` so it can never extend past the non-whitespace token the caller already
    /// bounded. `.substringNotRequired` skips materializing the word string we don't need.
    private static func firstSegmentedWordEnd(
        in text: String,
        from start: String.Index,
        notPast limit: String.Index
    ) -> String.Index? {
        var wordEnd: String.Index?
        text.enumerateSubstrings(in: start..<limit, options: [.byWords, .substringNotRequired]) { _, range, _, stop in
            wordEnd = range.upperBound
            stop = true
        }
        guard let wordEnd, wordEnd > start else {
            return nil
        }
        return min(wordEnd, limit)
    }

    /// The index just past the contiguous run of CJK punctuation starting at `start`, clamped to
    /// `limit`. Returns `start` unchanged when the character there is not such punctuation, so the
    /// word-binding call site degrades to "no extension". `includingOpeners` is true only for the
    /// peel path: a trailing extension must stop before an opening bracket (it belongs to the next
    /// word), while a punctuation-led peel takes the whole mixed run.
    private static func endOfCJKPunctuationRun(
        in text: String,
        from start: String.Index,
        notPast limit: String.Index,
        includingOpeners: Bool = false
    ) -> String.Index {
        var cursor = start
        while cursor < limit {
            let character = text[cursor]
            guard character.bindsToPrecedingSpacelessWord
                || (includingOpeners && character.isCJKOpeningBracket) else {
                break
            }
            cursor = text.index(after: cursor)
        }
        return cursor
    }

    /// Accepts a full phrase up to the next phrase boundary or the end of the buffered suggestion
    /// tail. Boundaries are sentence terminators (`.`, `!`, `?`, their CJK forms `。！？｡`, `\n`)
    /// and the CJK clause commas (`、，`), so Japanese/Chinese phrase accepts advance clause by
    /// clause instead of swallowing a whole space-less sentence in one Tab. Composes over
    /// `nextAcceptanceChunk` so word-boundary, internal-punctuation, and leading-whitespace policy
    /// stay identical across the seams of a multi-word accept.
    ///
    /// Newlines need an extra rule: `nextAcceptanceChunk` returns leading whitespace as part of
    /// the next chunk, so a tail like `Hello\nworld` would surface `\n` as the leading character
    /// of the second chunk rather than the trailing character of the first. The in-chunk newline
    /// scan below catches that — without it, phrase mode would silently cross paragraph breaks.
    ///
    /// Sentence-terminating `.!?` are detected via the accumulated tail's tail-end after walking
    /// past any closing-punctuation run. This catches both the plain case (`done.`) and the
    /// quoted-prose case (`"done." Next` → stop after the closing quote). Without the walk-back,
    /// the chunk's last character would be `"` rather than `.` and phrase mode would over-accept
    /// the next sentence. Token-interior punctuation like the dots in `U.S.A` does NOT trigger
    /// an early break because the chunk's tail (after walking) is `A`, not `.`. Periods are further
    /// disambiguated by `SentenceBoundaryClassifier`, so decimals ("1.2"), list numbers ("1."),
    /// single-letter initials, and common abbreviations ("e.g.", "U.S.") do not end a phrase. Truly
    /// ambiguous cases (a real sentence ending in an abbreviation) lean toward continuing, which is
    /// the safe default for phrase acceptance.
    ///
    /// The `autoAcceptTrailingPunctuation` flag is passed through to each underlying chunk call
    /// but does not change the final phrase output: a tail like `you?` with the flag off yields
    /// chunks `"you"` then `"?"`, accumulated to `"you?"`, terminator-suffixed → stop. Net match
    /// to the flag-on case where the first chunk is already `"you?"`.
    static func nextAcceptancePhrase(
        from remainingText: String,
        autoAcceptTrailingPunctuation: Bool = true
    ) -> String {
        guard !remainingText.isEmpty else {
            return ""
        }

        var accumulated = ""
        var working = remainingText

        while !working.isEmpty {
            let chunk = nextAcceptanceChunk(
                from: working,
                autoAcceptTrailingPunctuation: autoAcceptTrailingPunctuation
            )
            guard !chunk.isEmpty else {
                break
            }

            if let newlineIndex = chunk.firstIndex(of: "\n") {
                accumulated += chunk[...newlineIndex]
                return accumulated
            }

            accumulated += chunk
            working = String(working.dropFirst(chunk.count))

            if endsAtPhraseBoundary(accumulated) {
                return accumulated
            }
        }

        return accumulated
    }

    /// Tail-end check for phrase boundaries that survives closing quotes and brackets, so
    /// `"done."`, `(yes!)`, and `終わり。」` are recognized as phrase ends even though their final
    /// character is a closer rather than the terminator itself. Walks back past any run of closing
    /// punctuation, then checks whether the character immediately before that run ends a sentence or
    /// a CJK clause.
    private static func endsAtPhraseBoundary(_ text: String) -> Bool {
        var index = text.endIndex
        while index > text.startIndex {
            let prev = text.index(before: index)
            if text[prev].isPhraseClosingPunctuation {
                index = prev
            } else {
                break
            }
        }
        guard index > text.startIndex else {
            return false
        }
        let prev = text.index(before: index)
        // The ideographic / fullwidth comma marks a clause boundary in CJK prose. Space-less scripts
        // have no whitespace rhythm, so without this stop a Japanese phrase accept swallows an entire
        // sentence in one Tab; with it, Tab advances clause by clause. ASCII "," is deliberately NOT
        // a boundary, so English phrase cadence is unchanged.
        if text[prev].isPhraseClauseBoundary {
            return true
        }
        guard text[prev].isPhraseSentenceTerminator else {
            return false
        }
        // `!`/`?` and the CJK terminators always end a sentence. An ASCII period is ambiguous:
        // decimals, list/ordinal numbers, single-letter initials, and common abbreviations are not
        // sentence ends, so consult the classifier rather than treating every "." as terminal. The
        // ideographic `。` has no such ambiguity (it never marks decimals or abbreviations).
        if text[prev] == "." {
            return SentenceBoundaryClassifier.isTerminalPeriod(in: text, at: prev)
        }
        return true
    }

    /// Returns the index just past a word token's final alphanumeric character when that token has
    /// trailing punctuation worth splitting off. Returns `nil` — meaning "accept the whole token" —
    /// for punctuation-only tokens and for words that already end in an alphanumeric character.
    private static func wordEndTrimmingTrailingPunctuation(
        in text: String,
        from tokenStart: String.Index,
        to tokenEnd: String.Index
    ) -> String.Index? {
        var lastWordCharacterEnd: String.Index?
        var cursor = tokenStart
        while cursor < tokenEnd {
            if text[cursor].isAcceptanceWordCharacter {
                lastWordCharacterEnd = text.index(after: cursor)
            }
            cursor = text.index(after: cursor)
        }

        guard let wordEnd = lastWordCharacterEnd, wordEnd < tokenEnd else {
            return nil
        }

        return wordEnd
    }

    /// Returns the text to actually type for an acceptance chunk, reconciling the chunk's leading
    /// whitespace against the live text before the caret.
    ///
    /// One rule runs here: if the live preceding text already ends in horizontal whitespace, drop the
    /// chunk's leading whitespace run so we never stack a second space onto a boundary the field
    /// already provides. This is the accept-time counterpart to the generation-time space handling in
    /// `SuggestionTextNormalizer`, re-checked against live text because the request-time prefix
    /// snapshot can be stale by the time the user accepts — most often because they typed the
    /// separating space themselves after the ghost appeared, or because AX reported the prefix before
    /// that space landed.
    ///
    /// We deliberately do NOT synthesize a word boundary. The base-model prompt preserves the exact
    /// caret prefix, so generation continues from the boundary the user actually typed. When that
    /// prefix has no trailing whitespace, a leading model space means "new word", while its absence
    /// means "continue the current word". Honoring that makes "after" + "noon" land as
    /// "afternoon" instead of "after noon", while a genuine new word arrives with the model's own
    /// leading space already attached to the first acceptance chunk (`nextAcceptanceChunk` keeps it).
    /// The cost of trusting the model is that when it omits a space it should have emitted, the words
    /// glue ("Hello" + "World" -> "HelloWorld") — but that glue is exactly what the ghost text showed,
    /// so accept stays WYSIWYG rather than inserting a separator the user never saw. A previous
    /// version synthesized that separator here and produced the inverse, more confusing bug: ghost
    /// text "afternoon" that committed as "after noon".
    ///
    /// Session accounting: the session advances by the full (untrimmed) acceptedChunk; the only
    /// whitespace we skip typing is the field's own, so the consumed-suffix reconciliation lines up.
    static func insertionChunk(forAcceptedChunk chunk: String, precedingText: String) -> String {
        guard let lastScalar = precedingText.unicodeScalars.last,
              CharacterSet.whitespaces.contains(lastScalar) else {
            // Field does not end in whitespace: type the chunk verbatim and let the model's own
            // leading space (or its absence) decide the boundary.
            return chunk
        }

        // The drop predicate mirrors the guard's horizontal-whitespace definition so a chunk that
        // legitimately starts with a newline (e.g. a full-accept spanning a line break) is not
        // silently dropped when the field happens to end in a space or tab.
        return String(chunk.drop(while: { $0.unicodeScalars.allSatisfy(CharacterSet.whitespaces.contains) }))
    }

    /// Appends a single trailing space to the text inserted by an accept that *exhausts* the
    /// suggestion, so the user can keep typing the next word without reaching for the space bar.
    ///
    /// The caller gates this on exhaustion: only the final chunk of a suggestion is eligible. A
    /// mid-suggestion word accept is already followed by the next chunk's own leading space, so a
    /// space here would double it. The space is also suppressed unless the inserted text ends on a
    /// finished word — a letter or digit that is not a space-less-script (CJK, Thai, ...) glyph.
    /// Trailing punctuation (`done.`, `(yes)`, `really?!`) and existing whitespace already mark a
    /// boundary, and space-less scripts never separate words with spaces, so for all of those the
    /// chunk is returned untouched. This is the opt-in counterpart to the WYSIWYG default that
    /// `insertionChunk` documents: the space is a deliberate convenience the user enabled, not a
    /// separator silently synthesized behind a suggestion they never saw.
    static func insertionChunkAppendingTrailingSpace(_ chunk: String) -> String {
        guard let last = chunk.last,
              last.isAcceptanceWordCharacter,
              !last.beginsSpacelessScriptWord else {
            return chunk
        }
        return chunk + " "
    }

    /// Extends a word-ending accepted chunk to also take the suggestion's *own* following horizontal
    /// whitespace, so when "add space after accepting" is on the trailing space lands with this
    /// accept rather than arriving only on the next one. This is what makes the setting fire on every
    /// word of a multi-word suggestion, not just the final chunk that exhausts it.
    ///
    /// Only whitespace the model already placed after the word is consumed — never a synthesized
    /// character — so the session stays in lockstep with the live field: the extended chunk is still
    /// an exact prefix of the buffered suggestion, and the next chunk simply loses the leading space
    /// this one absorbed, so no double space is produced. The chunk is returned unchanged when it
    /// does not end on a finished word, ends on a space-less script, or the suggestion's next
    /// character is not horizontal whitespace (punctuation stays attached to the model's own layout;
    /// a newline must not be swallowed as a space; and the end-of-suggestion case is handled at
    /// exhaustion by `insertionChunkAppendingTrailingSpace` instead).
    ///
    /// `remainingText` is the session's full remaining tail, which begins with `chunk`; the
    /// whitespace examined is what follows it.
    static func acceptanceChunkConsumingTrailingSpace(_ chunk: String, remainingText: String) -> String {
        guard let last = chunk.last,
              last.isAcceptanceWordCharacter,
              !last.beginsSpacelessScriptWord else {
            return chunk
        }
        let remainder = remainingText.dropFirst(chunk.count)
        let trailingSpace = remainder.prefix(while: { $0 == " " || $0 == "\t" })
        return trailingSpace.isEmpty ? chunk : chunk + trailingSpace
    }

    /// Counts word-like tokens so punctuation-only accepts do not inflate productivity metrics.
    static func acceptedWordCount(in text: String) -> Int {
        text
            .split(whereSeparator: { $0.isWhitespace })
            .filter { token in
                token.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) })
            }
            .count
    }

    /// True when a freshly generated suggestion only reproduces the chunk the user just fully
    /// accepted while the live field still shows the exact pre-acceptance text. That pairing is the
    /// signature of the Chromium AX-publish race: the synthetic insert has not surfaced in AX yet, so
    /// the model regenerated against stale text and proposed the same tail again. Dropping it breaks
    /// the final-word accept/regenerate/accept loop. Any change to the preceding text (the insert
    /// landed, or the user typed) flips this to false so a legitimately repeated continuation still
    /// shows.
    static func isStaleAcceptanceEcho(
        resultText: String,
        acceptedChunk: String,
        currentPrecedingText: String,
        acceptedPrecedingText: String
    ) -> Bool {
        let trimmedChunk = acceptedChunk.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedChunk.isEmpty else {
            return false
        }
        guard resultText.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedChunk else {
            return false
        }
        return currentPrecedingText == acceptedPrecedingText
    }

    static func overlayHideReason(for event: CapturedInputEvent) -> String {
        switch event.kind {
        case .textMutation, .shortcutMutation:
            return "Overlay hidden because typing invalidated the current suggestion."
        case .navigation:
            return "Overlay hidden because caret navigation invalidated the current suggestion."
        case .dismissal:
            return "Overlay hidden because a dismissal key was pressed."
        case .acceptance, .fullAcceptance, .other:
            return "Overlay hidden."
        }
    }

    /// The overlay may be hidden briefly while waiting for the host app to publish an updated
    /// caret position, so hidden does not automatically mean "reject Tab."
    ///
    /// `heldPresentationText` is the text the overlay controller was last asked to show but is
    /// still holding off screen (a pixel caret read in flight, or a caret that lags the host's
    /// published text; see `SuggestionOverlayControlling.heldPresentationText`). While a present is
    /// held, `overlayState` still describes the *previous* presentation, so after a Tab accept it
    /// names the tail as it was before that accept. A rapid follow-up Tab then compared the new
    /// tail with the old one, failed, and passed through: the session was torn down and the host
    /// received a real Tab, moving focus to the page's next control. The held text is the offer
    /// Cotabby itself is committed to painting for this exact session, so it authorizes acceptance
    /// just as a painted ghost does. Any other mismatch still rejects: a visible ghost that is
    /// neither the tail nor its pending replacement is stale UI, not something the user was offered.
    static func overlayAllowsAcceptance(
        of text: String,
        overlayState: OverlayState,
        heldPresentationText: String? = nil
    ) -> Bool {
        guard case let .visible(visibleText, _, _) = overlayState else {
            return true
        }

        return visibleText == text || heldPresentationText == text
    }

    /// The leading part of `remainingText` the user has actually been shown, when that is less than
    /// all of it; nil when nothing limits what one press may accept.
    ///
    /// An inline ghost on a host that offers one row paints only the head that fits and stops at a
    /// newline, and a multi-row ghost stops at the field's bottom edge, while the session keeps the
    /// whole suggestion so each accept can reveal more (`GhostTextLayout.isTruncated`). `truncatedDisplayText` is that painted head of the
    /// overlay's current text. The live tail is not always that same text: reconciliation may have
    /// counted letters the user typed through before the ghost slid, an accept may have advanced
    /// the session while the overlay still holds its next present, or a held present may extend
    /// the painted one. The head is re-based onto the tail for each of those. Anything else means
    /// none of the tail is on screen, and the result is empty.
    ///
    /// A head that does not describe the visible text is a controller inconsistency, not a reason
    /// to swallow every press, so it imposes no limit (the behavior before the limit existed).
    static func shownHead(
        of remainingText: String,
        overlayState: OverlayState,
        truncatedDisplayText: String?
    ) -> String? {
        guard let truncatedDisplayText,
              case let .visible(visibleText, _, _) = overlayState,
              visibleText.hasPrefix(truncatedDisplayText) else {
            return nil
        }
        if remainingText.hasPrefix(visibleText) {
            return truncatedDisplayText
        }
        guard visibleText.hasSuffix(remainingText) else {
            return ""
        }
        let consumedSincePainted = visibleText.count - remainingText.count
        let head = String(truncatedDisplayText.dropFirst(consumedSincePainted))
        // Character counts can disagree with the suffix match when a combining mark straddles the
        // consumed boundary; a head that is not a prefix of the tail was not shown as that tail.
        return remainingText.hasPrefix(head) ? head : ""
    }

    /// `chunk` cut back to `shownHead` when it would run past it, so a phrase or whole-suggestion
    /// accept inserts only what was painted and leaves the rest as the session's next offer. Both
    /// are prefixes of the same live tail, so one always contains the other; anything else fails
    /// closed to the empty chunk, which inserts nothing.
    static func acceptanceChunk(_ chunk: String, limitedTo shownHead: String?) -> String {
        guard let shownHead, !shownHead.hasPrefix(chunk) else {
            return chunk
        }
        return chunk.hasPrefix(shownHead) ? shownHead : ""
    }
}

private extension String {
    /// Direct text input is the only mutation we can safely reconcile optimistically from the
    /// key event alone. Control characters such as backspace or return require regeneration.
    var isDirectTextMutation: Bool {
        guard !isEmpty else {
            return false
        }

        return unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }
}

/// The CJK punctuation primitives, internal because they are the single source of truth shared by
/// this file's acceptance policy and `SentenceBoundaryClassifier`'s sentence-end detection. Adding a
/// codepoint here updates phrase boundaries, chunk binding, and the generation stop in one edit.
nonisolated extension Character {
    /// The CJK sentence terminators: ideographic full stop `。`, fullwidth `！` `？`, and the halfwidth
    /// ideographic stop `｡`. Unlike the ASCII period these are unambiguous (they never mark decimals,
    /// list numbers, or abbreviations), so every consumer treats them as terminal without classifier
    /// disambiguation.
    var isCJKSentenceTerminator: Bool {
        self == "\u{3002}" || self == "\u{FF01}" || self == "\u{FF1F}" || self == "\u{FF61}"
    }

    /// The CJK closing punctuation: corner brackets `」` `』` (and the halfwidth corner `｣`),
    /// fullwidth parenthesis `）`, lenticular bracket `】`, and angle brackets `〉` `》`. Walk-backs
    /// skip a run of these to find the real terminator underneath, and chunk binding attaches them to
    /// the word they close.
    var isCJKClosingPunctuation: Bool {
        self == "\u{300D}" || self == "\u{300F}" || self == "\u{FF09}"
            || self == "\u{3011}" || self == "\u{3009}" || self == "\u{300B}" || self == "\u{FF63}"
    }
}

nonisolated private extension Character {
    /// True when the character begins a word of a space-less script (Han, Hiragana, Katakana, Hangul,
    /// Thai, Lao, Khmer, Myanmar, ...). These scripts write words without separating spaces, so the
    /// whitespace-run acceptance rule would over-accept a whole run; `nextAcceptanceChunk` switches to
    /// ICU word segmentation when a token begins with one of them. Detection is by leading scalar so it
    /// stays a cheap, allocation-free check on the common (space-delimited) path.
    var beginsSpacelessScriptWord: Bool {
        guard let scalar = unicodeScalars.first else {
            return false
        }
        switch scalar.value {
        case 0x3040...0x30FF,   // Hiragana + Katakana
             0x3400...0x4DBF,   // CJK Unified Ideographs Extension A
             0x4E00...0x9FFF,   // CJK Unified Ideographs
             0xF900...0xFAFF,   // CJK Compatibility Ideographs
             0xAC00...0xD7A3,   // Hangul syllables
             0x1100...0x11FF,   // Hangul Jamo
             0x0E00...0x0E7F,   // Thai
             0x0E80...0x0EFF,   // Lao
             0x1780...0x17FF,   // Khmer
             0x1000...0x109F,   // Myanmar
             0x20000...0x2A6DF, // CJK Unified Ideographs Extension B
             0x30000...0x3134F: // CJK Unified Ideographs Extension G
            return true
        default:
            return false
        }
    }

    /// Alphanumerics form the core of a "word"; everything else trailing a word is punctuation that
    /// can be peeled into its own acceptance part when auto-accept is disabled.
    var isAcceptanceWordCharacter: Bool {
        isLetter || isNumber
    }

    /// The CJK opening brackets: corner brackets `「` `『` (and the halfwidth corner `｢`), fullwidth
    /// parenthesis `（`, lenticular bracket `【`, and angle brackets `〈` `《`. These lead the word
    /// they quote, so the trailing-binding rule stops before them while the punctuation-led peel
    /// takes them; without the peel a chunk starting at `「` would skip ICU segmentation and swallow
    /// the rest of a flat quoted run to the next whitespace.
    var isCJKOpeningBracket: Bool {
        self == "\u{300C}" || self == "\u{300E}" || self == "\u{FF08}"
            || self == "\u{3010}" || self == "\u{3008}" || self == "\u{300A}" || self == "\u{FF62}"
    }

    /// Sentence-ending punctuation for phrase mode, in both ASCII and CJK forms: `.` `!` `?` plus the
    /// ideographic full stop `。`, fullwidth `！` `？`, and the halfwidth ideographic stop `｡`. `\n` is
    /// handled separately because it can appear inside a leading-whitespace prefix of a composed chunk
    /// rather than at the chunk's tail end.
    var isPhraseSentenceTerminator: Bool {
        self == "." || self == "!" || self == "?" || isCJKSentenceTerminator
    }

    /// Clause-boundary punctuation for phrase mode: the ideographic comma `、` (and its halfwidth
    /// form `､`) and the fullwidth comma `，`. CJK prose marks its natural pause points with these
    /// rather than whitespace, so phrase acceptance treats them as boundaries to advance clause by
    /// clause instead of swallowing a whole sentence per Tab. All three codepoints occur only in CJK
    /// text, and ASCII "," is deliberately excluded, so space-delimited scripts never stop at a comma.
    var isPhraseClauseBoundary: Bool {
        self == "\u{3001}" || self == "\u{FF0C}" || self == "\u{FF64}"
    }

    /// Closing punctuation that may follow a sentence terminator in prose: straight + curly
    /// quotes, parentheses, square brackets, and braces, plus the CJK closers (corner brackets,
    /// fullwidth parenthesis, lenticular and angle brackets). The phrase scanner walks back past a
    /// run of these to find the real sentence terminator underneath, so `"done."` and `終わり。」`
    /// stop as complete sentences even though their final character is the closer.
    var isPhraseClosingPunctuation: Bool {
        self == "\"" || self == "'" || self == ")" || self == "]" || self == "}"
            || self == "\u{201D}" || self == "\u{2019}" || isCJKClosingPunctuation
    }

    /// CJK punctuation that binds to the space-less word it follows for acceptance chunking: clause
    /// commas, sentence terminators, and closing brackets/quotes. One Tab then accepts `読み、` as a
    /// unit, and a chunk can never start at a punctuation cliff that would swallow the rest of the
    /// run. Opening brackets are excluded because they belong to the next word, and every contributing
    /// set is CJK-only (ASCII punctuation is never a member), so this can never affect space-delimited
    /// text.
    var bindsToPrecedingSpacelessWord: Bool {
        isPhraseClauseBoundary || isCJKSentenceTerminator || isCJKClosingPunctuation
    }
}
