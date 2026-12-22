import CoreGraphics
import Foundation

/// File overview:
/// Measures how wide the host really renders its text by watching the caret move as the user
/// types: between two focus polls on the same line, the characters that arrived and the distance
/// the caret travelled are one width sample of the host's own glyphs.
///
/// Why this exists: `HostTextMetricsProbe` asks the host for the rendered width of the text before
/// the caret, and a Chromium contenteditable answers nothing. The only size such a host reports is
/// the CSS font size, which knows nothing about page or Electron zoom: the Claude desktop composer
/// reported 14 while painting its face at 15.4 (110% zoom, measured 2026-09-10 from the caret's
/// own movement, `hostadv.py`), so the ghost was drawn a tenth too small, its typed-through pens
/// drifted off the host's caret, the leading space visibly collapsed, and the tail left after an
/// accepted word landed on the inserted text. The caret is the one width the host cannot misreport:
/// after "the " it sits exactly one "the " further right, in the host's real face at the host's
/// real size. `GhostFontResolver` scales its stand-in face to this sample exactly as it would to
/// the probe's, so the ghost's advances match the host's whatever the reported size says.
///
/// Rules, all measured against Chromium's behavior:
///   - only a caret that is a measured glyph position counts (an exact one, or one derived from
///     character bounds); an estimated one is a guess about the field, and one placed inside a run
///     by its share of the run's characters spreads the run frame evenly over them, so both are
///     simply skipped, never reset on: CodeMirror's polls alternate between the two (Obsidian,
///     2026-09-10), and resetting on every such poll left the field without a sample for good;
///   - a caret with Chromium's rounding undone and one without it are never subtracted from each
///     other: up to a point of the difference would be the correction, not text. When one query of
///     a corrected field fails, that poll's caret comes uncorrected, and it is skipped in the same
///     way; more than `maximumMissedCorrections` of them in a row are no miss but the field's new
///     state (its window moved to a 1x display, where one-line fields are not corrected), and the
///     sample starts over from them. A field whose carets are never corrected samples as it always did;
///   - a corrected caret also tells the two sides of a soft wrap apart, which share one text offset:
///     a click from a row's start to the end of the row above moves it far right with no text
///     changed. That is no caret ahead of its keystroke, so it starts over;
///   - an observation extends the running sample only when it is on the same line (a wrap or a new
///     paragraph moves the caret to another y), the caret did not move backward, the document
///     caret grew by a keystroke's worth (`maximumStep`) and the text before the new characters
///     still ends the way it did (a window that slid, a backspace or a pasted block all fail this
///     and start over); a poll that saw no change at all (most polls) changes nothing;
///   - a character whose poll shows no caret movement is held back until the caret moves: a
///     space typed at the end of a line hangs with no advance until the next letter, and a host
///     can publish a keystroke's text a poll before its caret box (measured in Chrome's
///     contenteditable, 2026-09-10: the first twelve-character sample was one advance short,
///     eight percent, and the ghost rendered at 13.7 for a 15px field); the held text joins the
///     next chunk whose advance covers it, so text and width always describe the same glyphs;
///   - the other order holds too: a caret box that moves before its keystroke's text is published
///     keeps that movement for the text that follows, once. Reading it as an edit started the
///     sample over with the character still to come, which then took the next character's
///     advance: every chunk paid one character late, and the sample held one more character than
///     its width covered (Chrome's contenteditable, 2026-09-10: "i Sarah, thanks for s" measured
///     131.0 for 135.3, which read as a face 3% narrow and briefly matched Avenir Next);
///     the sample is offered once it holds `minimumLength` characters;
///   - the sample is trimmed to its newest `maximumLength` characters by whole chunks, so an
///     early integer-rounded caret position weighs less as the evidence grows;
///   - a non-breaking space reads as a space: Chromium stores a space typed at the end of a line
///     as U+00A0 and turns it into U+0020 once the next character arrives, which would otherwise
///     break the text's continuity at every word (measured 2026-09-10: no sample ever formed in a
///     Chrome contenteditable, 389 presentations without one).
///
/// Pure value type in `Support/`: the resolver keeps one per focused field and feeds it every poll;
/// nothing here touches Accessibility.
nonisolated struct CaretAdvanceSampler: Equatable, Sendable {
    /// One focus poll's view of the caret.
    struct Observation: Equatable, Sendable {
        /// Leading x of the caret box in global Cocoa points.
        let caretX: CGFloat
        /// Top of the caret box; same-line observations share it within `lineTolerance`.
        let lineY: CGFloat
        /// The caret's offset in the host's own document, so a slid text window cannot masquerade
        /// as typing.
        let documentCaret: Int
        /// The text before the caret as the snapshot carries it (possibly a bounded tail).
        let precedingText: String
        /// True when the caret is a measured glyph position (see
        /// `FocusSnapshotResolver.caretMeasuresGlyphs`); other polls are skipped.
        let isPositioned: Bool
        /// True when Chromium's box rounding was undone in `caretX` (see `ChromiumCaretRounding`).
        var isRoundingCorrected = false
    }

    struct Sample: Equatable, Sendable {
        /// The characters the caret travelled across, oldest first.
        let text: String
        /// How far the caret travelled across them, in points.
        let width: CGFloat
    }

    /// Characters a sample needs before it is worth scaling a face to: Chromium rounds caret boxes
    /// to whole pixels, so a sample this long carries at most about a percent of rounding.
    static let minimumLength = 12
    /// Newest characters kept; older chunks fall off the front.
    static let maximumLength = 32
    /// Most characters one poll may add before the change is not typing (a paste, an autocorrect).
    static let maximumStep = 8
    /// Uncorrected polls in a row that are skipped as failed queries once a field's caret came
    /// corrected; focus polls run about every 80ms, so this waits out a quarter of a second.
    static let maximumMissedCorrections = 3
    /// Vertical slack between two carets on one line (web engines round line tops to pixels).
    static let lineTolerance: CGFloat = 1.5
    /// Characters of the previous text that must still precede the new ones.
    private static let continuityLength = 24

    /// Which half of a keystroke the polls have seen without the other (see the file overview). A
    /// host publishes the text and moves the caret box in either order, never both ahead at once:
    /// whichever half arrives second settles the first.
    private enum Lag: Equatable, Sendable {
        /// Text and caret agree.
        case inStep
        /// Characters typed whose advance the caret has not shown yet; never empty.
        case textAhead(String)
        /// Caret movement seen before the text it belongs to, always positive: at most one poll's
        /// worth, claimed by the next text that arrives.
        case caretAhead(CGFloat)

        /// The chunk a keystroke settles into when `typed` arrives with the caret `advance` further
        /// on: held text joins it, and a caret that moved ahead of it already showed (part of) its
        /// advance.
        func settling(typed: String, advance: CGFloat) -> Sample {
            switch self {
            case .inStep:
                return Sample(text: typed, width: advance)
            case .textAhead(let held):
                return Sample(text: held + typed, width: advance)
            case .caretAhead(let early):
                return Sample(text: typed, width: advance + early)
            }
        }
    }

    private var last: Observation?
    private var chunks: [Sample] = []
    private var lag = Lag.inStep
    /// Uncorrected polls skipped since the last corrected one.
    private var missedCorrections = 0

    /// The current sample, or nil until enough same-line typing has been seen. Chunks that end in
    /// whitespace are left off its end (their advance may still be pending), never off its front.
    var sample: Sample? {
        let usable = chunks.reversed().drop(while: { $0.text.last?.isWhitespace == true }).reversed()
        let text = usable.map(\.text).joined()
        guard text.count >= Self.minimumLength else { return nil }
        return Sample(text: text, width: usable.reduce(0) { $0 + $1.width })
    }

    /// Characters typed so far that no chunk accounts for yet, for diagnostics.
    var pendingCharacterCount: Int {
        guard case .textAhead(let text) = lag else { return 0 }
        return text.count
    }

    /// Feeds one poll. Returns the sample after it, for callers that merge it into metrics.
    @discardableResult
    mutating func observe(_ observation: Observation) -> Sample? {
        guard observation.isPositioned else { return sample }
        if let last, last.isRoundingCorrected, !observation.isRoundingCorrected,
           missedCorrections < Self.maximumMissedCorrections {
            missedCorrections += 1
            return sample
        }
        missedCorrections = 0
        defer { last = observation }
        guard let previous = last, previous.isRoundingCorrected == observation.isRoundingCorrected else {
            startOver()
            return nil
        }
        let step = observation.documentCaret - previous.documentCaret
        let advance = observation.caretX - previous.caretX
        if step == 0 {
            // Nothing typed since the last poll: the field is unchanged and so is the sample. Any
            // other zero-step change (a character replaced in place, a corrected caret that stepped
            // to the row above at a wrap) is not typing. A page that scrolled moves no x.
            let steppedToAnotherRow = observation.isRoundingCorrected && advance > 0
                && abs(observation.lineY - previous.lineY) > Self.lineTolerance
            guard !steppedToAnotherRow,
                  Self.spaceNormalized(observation.precedingText) == Self.spaceNormalized(previous.precedingText)
            else {
                startOver()
                return nil
            }
            return observeCaretMove(advance)
        }
        let next = Self.spaceNormalized(observation.precedingText)
        let typed = String(next.suffix(max(step, 0)))
        guard step >= 1, step <= Self.maximumStep,
              abs(observation.lineY - previous.lineY) <= Self.lineTolerance,
              advance >= 0,
              typed.count == step,
              !typed.contains(where: \.isNewline),
              Self.continues(Self.spaceNormalized(previous.precedingText), into: next, typed: typed)
        else {
            startOver()
            return nil
        }
        let chunk = lag.settling(typed: typed, advance: advance)
        // A zero advance is a space hanging at the line's end, or a caret box the host has not
        // moved yet; either way the next movement carries it, so the text waits for it.
        guard chunk.width > 0 else {
            lag = .textAhead(chunk.text)
            return sample
        }
        chunks.append(chunk)
        lag = .inStep
        while chunks.count > 1, chunks.map(\.text.count).reduce(0, +) > Self.maximumLength {
            chunks.removeFirst()
        }
        return sample
    }

    /// A poll whose text is unchanged: nothing happened, or the caret box moved for text
    /// published earlier or still to come.
    private mutating func observeCaretMove(_ advance: CGFloat) -> Sample? {
        if advance > 0 {
            switch lag {
            case .textAhead(let text):
                // The caret caught up with text already counted: its advance belongs to that text.
                chunks.append(Sample(text: text, width: advance))
                lag = .inStep
                return sample
            case .inStep:
                // The caret moved ahead of its text: the text that arrives next claims the movement.
                lag = .caretAhead(advance)
                return sample
            case .caretAhead:
                // A second such move before any text is not the host's lag; past rounding, the
                // check below starts over.
                break
            }
        }
        guard abs(advance) < 0.01 else {
            startOver()
            return nil
        }
        return sample
    }

    private mutating func startOver() {
        chunks.removeAll()
        lag = .inStep
    }

    /// Whether `next` is `previous` plus `typed`, judged on their tails so a text window that slid
    /// forward by the same characters still passes and any other change (a backspace, a paste over
    /// a selection, a moved caret) fails.
    private static func continues(_ previous: String, into next: String, typed: String) -> Bool {
        let before = next.dropLast(typed.count)
        let tail = previous.suffix(continuityLength)
        return before.hasSuffix(tail)
    }

    /// Text with every non-breaking space read as a plain space (one UTF-16 unit each, so offsets
    /// are unchanged); see `SuggestionSessionReconciler.spaceNormalized`.
    private static func spaceNormalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{00A0}", with: " ")
    }
}
