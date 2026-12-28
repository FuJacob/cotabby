import Foundation

/// File overview:
/// Turns a cursor found in a terminal's pixels into an offset in the terminal's Accessibility text.
///
/// Ghostty's text is its whole scrollback, one line per screen row (no line is longer than the grid's
/// columns, measured 2026-10-02), and the screen shows its last rows. The lowest inked row on screen
/// is therefore the last non-blank line of the text, and the cursor's line is that many rows above
/// it as the pixels show (`TerminalCursorDetector.Measurement.rowsFromCursorToLastInk`). Counting
/// rows from the bottom of the *text* instead was off by one in a live window: the screen keeps
/// blank rows at the bottom that the text does not end with.
///
/// Pure: the resolver reads the tail of the text and the tracker supplies the measurement.
nonisolated enum TerminalScreenTextMapper {
    /// The UTF-16 offset in `tail` of the cell `column` on the line `rowsAboveLastInk` lines above
    /// `tail`'s last non-blank line. The column is clamped to its line: the text drops a row's
    /// trailing blanks, so a cursor after typed spaces sits past the line's end. `nil` when the tail
    /// is blank, when that line may have been cut mid-way (`tail`'s first line, unless
    /// `isCompleteText` says nothing was cut), or when a character before the cursor does not take
    /// exactly one cell: the column then no longer counts characters.
    static func caretOffset(in tail: String, isCompleteText: Bool, rowsAboveLastInk: Int, column: Int) -> Int? {
        let lines = (tail as NSString).components(separatedBy: "\n")
        guard let lastInked = lines.lastIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else {
            return nil
        }
        let cursorLine = lastInked - max(0, rowsAboveLastInk)
        guard cursorLine >= (isCompleteText ? 0 : 1) else { return nil }
        let lineStart = lines[..<cursorLine].reduce(0) { $0 + ($1 as NSString).length + 1 }
        // Every scalar let through is one cell and one UTF-16 unit, so one count serves as both.
        var cells = 0
        for scalar in lines[cursorLine].unicodeScalars {
            guard cells < column else { break }
            guard takesOneCell(scalar) else { return nil }
            cells += 1
        }
        return lineStart + cells
    }

    /// Whether a terminal draws `scalar` in exactly one cell, as far as that is certain. East Asian
    /// wide characters and emoji take two, combining marks and joiners none. Everything past the
    /// Basic Multilingual Plane is refused as well: it is mostly emoji, and two UTF-16 units.
    private static func takesOneCell(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x1100...0x11FF, 0x2E80...0xA4CF, 0xA960...0xA97F, 0xAC00...0xD7FF, 0xF900...0xFAFF,
             0xFE30...0xFE6F, 0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x10000...:
            return false
        default:
            break
        }
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark, .format, .control:
            return false
        default:
            return !scalar.properties.isEmojiPresentation
        }
    }
}
