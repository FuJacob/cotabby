import CoreGraphics

/// How a host's answer to a zero-length `AXBoundsForRange` relates to the line the caret is on.
nonisolated enum ZeroLengthCaretVerdict: Equatable, Sendable {
    /// The box is on the character's own line. Nothing to undo.
    case honest
    /// The box is exactly one line too high: its bottom edge is the caret's top edge. AppKit's own
    /// text views do this at every offset. The likely cause is that AppKit converts the caret's
    /// origin to the screen and then hangs the height above that point instead of below it.
    case shifted
    /// Measured, but it fits neither, or two characters disagreed. Never correct from it.
    case unknown
}

/// What one or two witness characters said about a field.
nonisolated struct ZeroLengthCaretFinding: Equatable, Sendable {
    let verdict: ZeroLengthCaretVerdict
    /// Real caret height divided by the height the host reports. It is not 1 in a magnified
    /// `NSTextView`, where the box's position is scaled to the screen but its height is not.
    let heightScale: CGFloat
}

/// Decides from measured boxes whether a host's zero-length caret box is a line too high, and undoes
/// that when it is.
///
/// A caret box alone cannot show that it is a line off: it looks like a perfectly good caret on the
/// line above. The box of a visible character can, because hosts answer that correctly. So a
/// character standing next to the caret is used as a witness: its box and the zero-length box at its
/// own offset must describe the same line.
///
/// Correcting without a witness is not an option. The shift is right for AppKit's text views and
/// puts the ghost one line too low in every host without the fault, including an `NSTextView`
/// subclass that already repairs it.
///
/// Everything here is arithmetic on rectangles in Accessibility coordinates (top-left origin, so a
/// larger y is lower on the screen). `ZeroLengthCaretProbe` chooses the characters and asks the
/// host; `AXTextGeometryResolver` uses the corrected box. No state, so it is tested with plain numbers.
nonisolated enum ZeroLengthCaretClassifier {
    /// Widest box still read as a caret. Hosts answer 0 to 2 points; anything wider is some other
    /// rectangle (a whole line fragment, say) whose edges say nothing about a caret.
    static let maximumCaretWidth: CGFloat = 2
    /// How far the character's nearer side may sit from the zero-length box at the same offset. A
    /// line box starts exactly where its caret stands (or ends there, right to left). TextKit 1
    /// answers lines set tighter than the font with the glyphs' ink instead, sometimes shared by
    /// several characters: 0.2pt off for a Japanese ideograph, tens of points for a shared box. That
    /// box is taller than the caret's line, so nothing it says about height can be used.
    static let maximumEdgeGap: CGFloat = 0.1
    /// Vertical distance between the two boxes' centres, in units of their mean height. Centres are
    /// compared rather than edges so that a line height far from the font's own, or a magnified
    /// view, does not blur the decision. The gaps between the bands are deliberate: a host that is
    /// half a line off is not repaired by moving it a whole one.
    static let honestOffset: ClosedRange<CGFloat> = -0.25...0.25
    static let shiftedOffset: ClosedRange<CGFloat> = 0.65...1.15
    /// How far a shifted box's bottom edge may be from the top of the character it belongs to.
    static let maximumMeetingGap: CGFloat = 0.5
    /// Height differences below this share are rounding, not magnification.
    static let heightScaleTolerance: CGFloat = 0.02

    /// Whether a zero-length answer has the shape of a caret at all.
    static func isCaretBox(_ box: CGRect) -> Bool {
        isFinite(box) && box.height > 0 && box.width <= maximumCaretWidth
    }

    /// Whether two zero-length boxes of one field are equally tall, so that a character at one says how
    /// tall the text at the other is drawn.
    ///
    /// Any character can prove the shift, but the ghost's baseline follows the height, and TextKit 1
    /// draws a line set tighter than its font in a taller box than the caret's. An empty line set that
    /// way has no character of its own to show it, and one on a line of the usual height would vouch
    /// for a ghost 2 to 4pt below the text. Magnification scales neither box, so it does not matter.
    static func isSameLineHeight(_ box: CGRect, _ other: CGRect) -> Bool {
        abs(box.height - other.height) <= heightScaleTolerance * max(box.height, other.height)
    }

    /// What one character says, given the host's zero-length box and character box for the *same*
    /// offset. Nil when the pair is no evidence either way, so the caller can try another character.
    static func witness(caretBox: CGRect, characterBox: CGRect) -> ZeroLengthCaretFinding? {
        guard isCaretBox(caretBox), isFinite(characterBox), characterBox.width > 0, characterBox.height > 0 else {
            return nil
        }
        let edgeGap = min(abs(characterBox.minX - caretBox.midX), abs(characterBox.maxX - caretBox.midX))
        guard edgeGap <= maximumEdgeGap else { return nil }

        let offset = (characterBox.midY - caretBox.midY) / ((characterBox.height + caretBox.height) / 2)
        if honestOffset.contains(offset) {
            return ZeroLengthCaretFinding(verdict: .honest, heightScale: 1)
        }
        if shiftedOffset.contains(offset) {
            // The boxes must meet edge to edge. Where they do not (TextKit 1 lines set tighter than
            // the font), the text is drawn in a taller box than the caret's. The ghost's baseline
            // follows the box's height, so the short caret box moved down is on the right line with
            // the ghost below the text: 3.4pt for a 14pt font at 0.8. Such a character is no witness.
            guard abs(caretBox.maxY - characterBox.minY) <= maximumMeetingGap else { return nil }
            let scale = characterBox.height / caretBox.height
            return ZeroLengthCaretFinding(
                verdict: .shifted, heightScale: abs(scale - 1) > heightScaleTolerance ? scale : 1
            )
        }
        return ZeroLengthCaretFinding(verdict: .unknown, heightScale: 1)
    }

    /// One finding from up to two witnesses, or nil without any. Witnesses that disagree, on the line
    /// or on the height, make the field unknown: a wrong correction is worse than none.
    static func finding(from witnesses: [ZeroLengthCaretFinding]) -> ZeroLengthCaretFinding? {
        guard let first = witnesses.first else { return nil }
        let agree = witnesses.allSatisfy {
            $0.verdict == first.verdict && abs($0.heightScale - first.heightScale) <= heightScaleTolerance
        }
        return agree ? first : ZeroLengthCaretFinding(verdict: .unknown, heightScale: 1)
    }

    /// The box the caret is really in, or nil unless `finding` proves the shift. The x is the host's
    /// own: it was right in every host measured, whatever the line.
    static func correctedBox(_ caretBox: CGRect, finding: ZeroLengthCaretFinding) -> CGRect? {
        guard finding.verdict == .shifted, isCaretBox(caretBox) else { return nil }
        // The bottom edge, not `minY + height`: that edge is the caret's top at any magnification,
        // while the reported height is only right at 100%.
        return CGRect(
            x: caretBox.minX, y: caretBox.maxY,
            width: caretBox.width, height: caretBox.height * finding.heightScale
        )
    }

    /// Whether a caret that follows a line break really stands on a later line than the break.
    /// Both boxes are corrected ones. Chromium, for one, reports the caret after a trailing newline
    /// at the end of the line the newline closes.
    static func isOnLaterLine(_ caretBox: CGRect, thanBreakAt breakBox: CGRect) -> Bool {
        caretBox.minY >= breakBox.minY + 0.3 * min(caretBox.height, breakBox.height)
    }

    /// Accessibility answers can carry NaN or infinity (see `AXHelper.rectHasFiniteComponents`).
    /// Repeated here so the rules stay free of the AX layer.
    private static func isFinite(_ box: CGRect) -> Bool {
        box.origin.x.isFinite && box.origin.y.isFinite && box.size.width.isFinite && box.size.height.isFinite
    }
}
