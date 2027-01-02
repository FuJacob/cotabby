import Foundation

/// File overview:
/// Pure decision rule for the typo gate that runs before each prediction. Extracted from
/// `SuggestionCoordinator` so the "suppress vs correct vs proceed" logic is unit-testable without
/// `NSSpellChecker` or a live AX snapshot: the coordinator passes the spell-check behaviors in as
/// closures, and tests pass deterministic stubs.
nonisolated enum TypoGateDecision: Equatable {
    /// No actionable typo on the current word. Proceed with a normal continuation.
    case proceed
    /// The current word looks misspelled and corrections are off (or none was available). Hide the
    /// continuation so completions never pile on top of a broken word, but show nothing.
    case suppress
    /// The current word looks misspelled and a correction is available. Offer it as a replace-the-word
    /// suggestion. `word` is the typo to replace; the accept path recomputes the edit from live text.
    case offerCorrection(word: String, correctedWord: String)
    /// The user finished a misspelled word with Space and enabled automatic fixing. Apply the edit
    /// immediately instead of creating an accept-key session.
    case applyCorrection(word: String, correctedWord: String)
}

enum TypoGate {
    /// The user settings that shape the gate decision, grouped so `resolve` takes one cohesive value
    /// instead of three loose Bools (which also keeps it within the parameter-count budget).
    struct Settings {
        let suppressCompletionsOnTypo: Bool
        let offerTypoCorrections: Bool
        let automaticallyFixTypos: Bool

        /// `bundleIdentifier` is the app being typed in. Ghostty is never judged for spelling, whatever
        /// the user's settings: a command, a flag or a file name is not a misspelled word, and replacing
        /// one changes what a live shell runs.
        init(
            suppressCompletionsOnTypo: Bool, offerTypoCorrections: Bool, automaticallyFixTypos: Bool,
            bundleIdentifier: String? = nil
        ) {
            self.suppressCompletionsOnTypo = suppressCompletionsOnTypo
                && !TerminalAppDetector.reportsNoCursor(bundleIdentifier: bundleIdentifier)
            self.offerTypoCorrections = offerTypoCorrections
            self.automaticallyFixTypos = automaticallyFixTypos
        }
    }

    /// Resolves the gate decision for the trailing word of `precedingText`.
    ///
    /// `isTypo` and `bestCorrection` are injected so this stays pure: in production they wrap
    /// `CurrentWordSpellChecker`; in tests they are stubs. Automatic fixing takes precedence only
    /// after a literal trailing Space. Before a delimiter, neither correction nor typo suppression
    /// is eligible: a partial word must reach the completion engine unchanged.
    static func resolve(
        precedingText: String,
        settings: Settings,
        isTypo: (String) -> Bool,
        bestCorrection: (String) -> String?
    ) -> TypoGateDecision {
        guard settings.suppressCompletionsOnTypo else {
            return .proceed
        }
        // Only a word committed by a delimiter is judged (see `CaretWordContext.committedWord`):
        // automatic mode applies the fix after a bare Space, offer mode keeps the green correction
        // alive across the delimiter, and a still-growing word is never flagged.
        guard let current = CaretWordContext.committedWord(in: precedingText) else {
            return .proceed
        }
        guard isTypo(current.word) else {
            return .proceed
        }
        guard let corrected = bestCorrection(current.word) else {
            return .suppress
        }
        if settings.automaticallyFixTypos, isAutomaticallyFixable(current) {
            return .applyCorrection(word: current.word, correctedWord: corrected)
        }
        if settings.offerTypoCorrections {
            return .offerCorrection(word: current.word, correctedWord: corrected)
        }
        return .suppress
    }

    /// Whether automatic fixing, when it is on, would change the last word of `precedingText` without
    /// asking. The caller looks a correction up before the gate decides what to do with it, and needs this
    /// to be stricter about a fix nobody confirms. Both use one rule, so they cannot disagree.
    static func endsWithAutomaticallyFixableWord(_ precedingText: String) -> Bool {
        CaretWordContext.committedWord(in: precedingText).map(isAutomaticallyFixable) ?? false
    }

    /// Only a bare Space: after punctuation the word is offered instead.
    private static func isAutomaticallyFixable(_ word: CaretWordContext.CommittedWord) -> Bool {
        word.delimiter == " "
    }
}
