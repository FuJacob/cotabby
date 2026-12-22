import CoreGraphics
import Foundation

/// File overview:
/// Undoes the rounding in the caret boxes Chromium (Chrome, Edge, every Electron app) reports.
///
/// Why this exists: Chromium grows every text box outwards twice before it answers, first to device
/// pixels and then to whole points. The previous character's right edge is therefore rounded right
/// and the caret's own left edge is rounded left, and a caret taken from either one alone lands up
/// to a point off. Text fields used the first edge and contenteditables the second. The two errors
/// point in opposite directions, so the middle of the edges cancels most of them; on a 2x display
/// what remains is a steady quarter point to the right, which is subtracted. Replayed over 5,412
/// recorded carets on a 2x display (headless Chrome 159), carets over half a point off fell from
/// 23.3% to 0.3%. Neither half works alone: the average without the constant left 14.9%.
///
/// The second thing settled here is the line. At a soft wrap the end of one line and the start of
/// the next are the same text offset, and each edge names a different line. Only the caret's own
/// text marker knows which side it is on, so the text on *its* line before the caret decides.
///
/// Pure on purpose: boxes and one string in, a decision out, no Accessibility. When a decision needs
/// the line's text it says so (`Decision.needsLineText`) instead of taking it up front, because that
/// text costs cross-process calls and ordinary typing never needs it: in all 9,814 recorded carets
/// whose two edges met, it only confirmed them. `ChromiumCaretReader` does the asking.
enum ChromiumCaretRounding {
    /// What the caret marker's own line said about the text before the caret.
    enum LineText: Equatable, Sendable {
        case notAsked
        /// Asked, and the host gave nothing.
        case unanswered
        /// The text from the line's start to the caret; empty when the caret starts the line.
        case answered(String)
    }

    /// One poll's answers. Boxes are in global Cocoa points, all from the same poll.
    struct Input: Equatable, Sendable {
        /// The caret's own box: zero-width, or as wide as the whole line on an empty one.
        let caretBox: CGRect
        /// The box of the character before the caret, or nil when the host gave none.
        let previousCharacterBox: CGRect?
        let lineTextBeforeCaret: LineText
        /// Pixels per point of the display the caret is on, or nil when it is on none.
        let displayScale: CGFloat?
    }

    enum Decision: Equatable, Sendable {
        /// The caret's x and line box, as a zero-width rect.
        case corrected(CGRect)
        /// The answer depends on which line the caret marker is on: ask, then decide again.
        case needsLineText
        /// Too little evidence to correct anything: the caret stays wherever it is placed today.
        case keepHostAnswer
    }

    /// Widest box, in points, still read as an insertion point. An empty line's caret box is as wide as
    /// the line; its left edge is the caret, which is what the host's answer is already read as.
    static let maximumCaretWidth: CGFloat = 2
    /// Largest gap, in points, between two edges that describe one position. Outward rounding
    /// separates them by at most a point; edges further apart are different positions.
    static let maximumEdgeGap: CGFloat = 1
    /// A previous-character box taller than this many caret boxes is a block of text, not a glyph.
    static let maximumCharacterHeightRatio: CGFloat = 2
    /// Mean rightward error, in points, of the edges' middle and of the previous character's right
    /// edge alone, at exactly 2x. Both follow from the rounding: at 2x a device pixel is half a
    /// point, so growing to whole points moves an edge by 0 or 0.5pt on top of the pixel rounding.
    /// At 1x the two steps coincide and the middle has no bias (subtracting there doubled the misses,
    /// 10.9% to 20.3%), and at every other scale none was measured.
    static let middleBiasAt2x: CGFloat = 0.25
    static let rightEdgeBiasAt2x: CGFloat = 0.5

    /// Whether a text field's caret is left as the host gives it: one-line fields at exactly 1x. There
    /// the two roundings coincide, `GhostCaretRefinement` often repairs the caret afterwards, and the
    /// recorded carets show no gain: over half a point off were 1 of 171 before and 13 after in the
    /// final set, 15 and 7 of 46 in the development set. Four pages, so this is caution, not a law.
    static func keepsHostCaret(inSingleLineField isSingleLine: Bool, displayScale: CGFloat?) -> Bool {
        isSingleLine && displayScale == 1
    }

    static func decide(_ input: Input) -> Decision {
        let caret = input.caretBox
        guard caret.height > 0, caret.width <= maximumCaretWidth,
              let previous = input.previousCharacterBox, previous.height > 0,
              previous.height <= caret.height * maximumCharacterHeightRatio
        else {
            return .keepHostAnswer
        }
        // A character with no width of its own (the "i" of a joined "fi", a line break) has no edge to
        // average with. The caret's own edge stands, and carries no steady bias.
        guard previous.width > 0 else { return .corrected(edge(caret.minX, on: caret)) }
        let isAt2x = input.displayScale == 2
        guard abs(previous.midY - caret.midY) < caret.height / 2 else {
            return decideAcrossLines(caret, previous: previous, lineText: input.lineTextBeforeCaret, isAt2x: isAt2x)
        }
        // The side of the character the caret touches is the way the text runs. Neither side: the caret
        // stands where two directions meet ("mixed " before a Hebrew word) and its box is drawn at the
        // far side of the other run, 28 to 102pt away in all 10 recorded text-field carets of that
        // shape. Both sides: a sliver no wider than the rounding, which cannot say which way it runs.
        let touchesRightEdge = abs(previous.maxX - caret.minX) <= maximumEdgeGap
        let touchesLeftEdge = abs(previous.minX - caret.minX) <= maximumEdgeGap
        guard touchesRightEdge != touchesLeftEdge else { return .keepHostAnswer }
        // Right-to-left text: the character is drawn to the right of the caret and ends at its left edge.
        guard touchesRightEdge else { return .corrected(edge(caret.minX, on: caret)) }
        let middle = (previous.maxX + caret.minX) / 2
        return .corrected(edge(middle - (isAt2x ? middleBiasAt2x : 0), on: caret))
    }

    /// The previous character is on another line than the caret's box: the caret starts a line, or it
    /// ends a soft-wrapped one (End, a click past the last word) and the host drew its box at the start
    /// of the next. Text before the caret on the marker's own line means the second.
    private static func decideAcrossLines(
        _ caret: CGRect, previous: CGRect, lineText: LineText, isAt2x: Bool
    ) -> Decision {
        switch lineText {
        case .notAsked:
            return .needsLineText
        case .unanswered:
            return .keepHostAnswer
        case .answered(let text):
            guard let last = text.last, !last.isNewline else {
                return .corrected(edge(caret.minX, on: caret))
            }
            // Right-to-left text ends at its last character's *left* edge. No such caret was recorded,
            // so nothing is claimed about it.
            guard !TextDirectionDetector.isRightToLeft(text) else { return .keepHostAnswer }
            return .corrected(edge(previous.maxX - (isAt2x ? rightEdgeBiasAt2x : 0), on: previous))
        }
    }

    private static func edge(_ caretX: CGFloat, on line: CGRect) -> CGRect {
        CGRect(x: caretX, y: line.minY, width: 0, height: line.height)
    }
}
