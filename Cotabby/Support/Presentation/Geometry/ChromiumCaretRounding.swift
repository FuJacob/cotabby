import CoreGraphics
import Foundation

/// File overview:
/// Undoes the rounding in the caret boxes Chromium (Chrome, Edge, every Electron app) reports.
///
/// Why this exists: Chromium grows every text box outwards twice before it answers Accessibility,
/// first to device pixels and then to whole points. The previous character's right edge is therefore
/// rounded right and the caret's own left edge is rounded left, and a caret taken from either one
/// alone lands up to a point off. Text fields use the first edge and contenteditables the second. The
/// two errors point in opposite directions, so the middle of the edges cancels most of them; on a 2x
/// display what remains is a steady quarter point to the right, which is subtracted.
///
/// The gain is under a point, so the rule only speaks when the two boxes plainly describe one spot
/// in left-to-right text, and otherwise leaves the host's caret alone: at a soft wrap, beside raised,
/// lowered or differently sized text, where two writing directions meet, and beside a character no
/// wider than the rounding itself. It answers with an x and nothing else, so it can never move a caret
/// to another line. Replayed over 5,412 carets recorded while typing in headless Chrome 159 at 2x,
/// ghosts over half a point off fell from 23.3% to 0.3%, none that was right became wrong, and no
/// caret moved more than 0.75pt.
///
/// Pure on purpose: two boxes in, an x or nil out. `AXTextGeometryResolver` asks the host for the
/// boxes and applies the answer.
enum ChromiumCaretRounding {
    /// The only display scale the rule applies at. At 1x the same recordings improved on average but
    /// 167 of 3,453 carets got worse, and no other scale was measured.
    static let displayScale: CGFloat = 2
    /// Widest caret box, in points, still read as an insertion point. An empty line's box is as wide as
    /// the line, and its left edge is the caret already.
    static let maximumCaretWidth: CGFloat = 2
    /// Most that outward rounding can put between two edges that are really one, in points.
    static let maximumRounding: CGFloat = 1
    /// How far right of the caret the middle of the two edges sits at 2x, on average, in points.
    static let middleBias: CGFloat = 0.25

    /// The caret's x with the rounding undone, or nil when the boxes leave any doubt and the caret must
    /// stay where the host's own answer puts it. Both boxes are in points, from the same poll.
    static func caretX(caretBox caret: CGRect, previousCharacterBox previous: CGRect) -> CGFloat? {
        // One line box: the previous character stands on the caret's line, in text of its size.
        guard caret.height > 0, caret.width <= maximumCaretWidth,
              abs(previous.minY - caret.minY) <= maximumRounding,
              abs(previous.maxY - caret.maxY) <= maximumRounding
        else {
            return nil
        }
        // The character's right edge is the caret's. Rounding outwards can only push that edge to the
        // right of the caret's own, so a gap the other way round means two different positions.
        let overlap = previous.maxX - caret.minX
        guard overlap >= 0, overlap <= maximumRounding else { return nil }
        // Its left edge is not. A character narrower than this touches the caret on both sides, so it
        // cannot say which way the text runs; one without width (the "i" of a joined "fi") has no edge.
        guard caret.minX - previous.minX > maximumRounding else { return nil }
        return (previous.maxX + caret.minX) / 2 - middleBias
    }
}
