import CoreGraphics
import Foundation

/// Picks the characters that can testify about a field's zero-length caret box, asks the host for
/// their boxes, and applies the finding to the caret (see `ZeroLengthCaretClassifier` for the rules).
///
/// Kept apart from the classifier because the two fail differently: that one is arithmetic, this one
/// decides *which offsets* to ask about and *how many* questions a field may cost. Every question is
/// a synchronous cross-process call on the main thread, so the bound is part of the contract.
///
/// Created by `AXTextGeometryResolver` for one caret reading and thrown away with it. What a field
/// answered is remembered by `ZeroLengthCaretVerdictStore`. The host is a closure, so tests can
/// script one and count the calls.
nonisolated struct ZeroLengthCaretProbe {
    /// The text around the caret. May be a window of the document.
    let text: NSString
    /// The caret's UTF-16 offset in `text`.
    let caret: Int
    /// What to add to an offset in `text` to get the document offset the host understands.
    let documentOffset: Int
    /// `AXBoundsForRange` in document offsets, answered in Accessibility coordinates.
    let boundsForRange: (NSRange) -> CGRect?

    /// Two agreeing characters settle a field.
    static let wantedWitnesses = 2
    /// Characters asked about before giving up, at two calls each. One more than wanted, so a single
    /// unusable box does not cost the field its verdict. A fourth made no measurable difference over
    /// 620 carets in random text views.
    static let maximumCandidates = 3
    /// How far from the caret to look for a visible character.
    static let maximumDistance = 400

    enum Outcome: Equatable {
        /// At least one character testified. The verdict can still be `.unknown`.
        case witnessed(ZeroLengthCaretFinding)
        /// No character near the caret could testify. `asked` is false when there was none to ask
        /// about (an empty field), which costs nothing and so need not be paced.
        case noWitness(asked: Bool)
        /// The host left a question unanswered. The probe stops there: a busy app can hold each
        /// call for the whole messaging timeout, and the remaining ones would wait just as long.
        case declined
    }

    /// Asks the host about up to `maximumCandidates` characters. Only those on a line as tall as
    /// `reportedCaret`, the host's own box for the caret, can testify about it; the others cost one call
    /// instead of two.
    func run(for reportedCaret: CGRect) -> Outcome {
        var witnesses: [ZeroLengthCaretFinding] = []
        let candidates = witnessCandidates()
        for character in candidates {
            let start = NSRange(location: character.location + documentOffset, length: 0)
            let whole = NSRange(location: character.location + documentOffset, length: character.length)
            guard let caretBox = boundsForRange(start) else { return .declined }
            guard ZeroLengthCaretClassifier.isSameLineHeight(caretBox, reportedCaret) else { continue }
            guard let characterBox = boundsForRange(whole) else { return .declined }
            if let witness = ZeroLengthCaretClassifier.witness(caretBox: caretBox, characterBox: characterBox) {
                witnesses.append(witness)
            }
            if witnesses.count == Self.wantedWitnesses { break }
        }
        guard let finding = ZeroLengthCaretClassifier.finding(from: witnesses) else {
            return .noWitness(asked: !candidates.isEmpty)
        }
        return .witnessed(finding)
    }

    /// The caret's real box from the host's zero-length answer, or nil when `finding` proves no shift
    /// or the corrected box is not confirmed by the text.
    ///
    /// Right after a line break one more call checks that the caret stands below the line the break
    /// closes. A field can be classified correctly and still report this one caret on the old line.
    /// A break the host does not place leaves that question open, and an open question is a no: the
    /// caller publishes this box as exact, and a ghost on the old line is worse than the card.
    func correctedCaretBox(_ caretBox: CGRect, finding: ZeroLengthCaretFinding) -> CGRect? {
        // A caret outside the text (the two were read a moment apart) cannot be checked either.
        guard caret >= 0, caret <= text.length,
              let corrected = ZeroLengthCaretClassifier.correctedBox(caretBox, finding: finding)
        else {
            return nil
        }
        guard let lineBreak = lineBreakBeforeCaret else { return corrected }
        guard let breakAnswer = boundsForRange(NSRange(location: lineBreak + documentOffset, length: 0)),
              let breakBox = ZeroLengthCaretClassifier.correctedBox(breakAnswer, finding: finding),
              ZeroLengthCaretClassifier.isOnLaterLine(corrected, thanBreakAt: breakBox)
        else {
            return nil
        }
        return corrected
    }

    /// Visible characters worth asking about, nearest first: those before the caret, then those
    /// after it, then the one at the caret.
    ///
    /// The one at the caret comes last because AppKit answers the caret's own offset with the
    /// selection's affinity: at a soft wrap that box can be on the line above while the character is
    /// on the line below. Spaces are never asked about: past the end of a full line they have no
    /// width and stand at the margin, whatever line they belong to.
    func witnessCandidates() -> [NSRange] {
        guard caret >= 0, caret <= text.length else { return [] }
        var candidates: [NSRange] = []

        var end = caret
        while end > max(0, caret - Self.maximumDistance), candidates.count < Self.maximumCandidates {
            let character = text.rangeOfComposedCharacterSequence(at: end - 1)
            if isVisible(character) { candidates.append(character) }
            end = character.location
        }

        guard caret < text.length else { return candidates }
        let atCaret = text.rangeOfComposedCharacterSequence(at: caret)
        var start = NSMaxRange(atCaret)
        while start < min(text.length, caret + Self.maximumDistance), candidates.count < Self.maximumCandidates {
            let character = text.rangeOfComposedCharacterSequence(at: start)
            if isVisible(character) { candidates.append(character) }
            start = NSMaxRange(character)
        }
        if atCaret.location == caret, isVisible(atCaret), candidates.count < Self.maximumCandidates {
            candidates.append(atCaret)
        }
        return candidates
    }

    /// Offset in `text` of the line break directly before the caret, or nil.
    private var lineBreakBeforeCaret: Int? {
        guard caret > 0 else { return nil }
        let character = text.rangeOfComposedCharacterSequence(at: caret - 1)
        return text.substring(with: character).first?.isNewline == true ? character.location : nil
    }

    /// Attachments (U+FFFC: images, checkboxes) are left out with the spaces: their box is the
    /// picture's, not the line's.
    private func isVisible(_ range: NSRange) -> Bool {
        guard let character = text.substring(with: range).first else { return false }
        return !character.isWhitespace && character != "\u{FFFC}" && character != "\u{200B}" && character != "\u{FEFF}"
    }
}
