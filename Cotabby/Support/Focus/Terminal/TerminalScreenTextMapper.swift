import Foundation

/// File overview:
/// Finds the line a terminal's cursor stands on in the terminal's Accessibility text, and gives back
/// the part of it the user typed.
///
/// Only that part, because a row of the screen can hold more than the user's line: Vim, Emacs and tmux
/// put windows side by side, with a rule, an ASCII `|` or just a blank between them, and nothing in the
/// text says where one ends. With a `.env` file in the left window, "the line up to the cursor" would
/// be a secret and then the user's words. The characters that were typed and that stand right before the
/// cursor are the user's whatever is around them, so nothing else read off the screen is handed on.
///
/// Ghostty's text is its whole scrollback. A long line that the screen wraps over several rows is one
/// line of the text, so rows and lines are not the same thing: the grid's column count says how many
/// rows each line takes. Counting starts at the bottom, where the lowest inked row on screen is the
/// last non-blank row of the text, and goes up as many rows as the pixels show between it and the
/// cursor. The screen may keep blank rows below that the text does not end with, and nothing above the
/// cursor is looked at, so an emoji further up changes nothing.
///
/// Every step that would have to be guessed is a refusal instead. A missing suggestion is fine; a
/// suggestion for another line, typed into a live shell, is not. The last word belongs to the typed
/// run (`TerminalTypedRun`): the line must end, at the cursor, with what the user just typed.
///
/// Pure. `TerminalCursorTracker` passes in the text, the sighting and the run.
nonisolated enum TerminalScreenTextMapper {
    /// Why no line was given. Logged by name, so the names say nothing about the text.
    enum Refusal: String, Error {
        /// The text is blank, or ends above the cursor's row.
        case noText = "no-text"
        /// The line, or one below it, began before the part of the text that was read.
        case cutLine = "cut-line"
        /// A wide, combining or emoji character on the cursor's line or below it: rows and columns
        /// then no longer count characters.
        case uncertainWidth = "uncertain-width"
        /// A line that exactly fills its rows. The terminal keeps the same text whether or not a blank
        /// row belongs to the line after it, so the rows it takes cannot be told.
        case fullRows = "full-rows"
        /// Something stands at the cursor or close after it: the rest of the line, a shell's own
        /// suggestion, another window, or a glyph that was taken for the cursor.
        case textAfterCursor = "text-after-cursor"
        case notWhatWasTyped = "not-what-was-typed"
        /// What was typed continues a word that was not (`cd Docum⇥ents/pro`), so it says too little.
        case startsInsideWord = "starts-inside-word"
        case secretPrompt = "secret-prompt"
    }

    /// Cells that must be free from the cursor on. Farther right may be a clock or another window.
    static let freeCells = 8

    /// What the user typed up to the cursor, as the terminal shows it, and where the cursor's line starts
    /// in `tail` (see `TerminalTextTail`), in UTF-16 units.
    static func typedText(
        in tail: String, isCompleteText: Bool, cursor: TerminalCursorCell, typedRun: String
    ) -> Result<(text: String, lineStart: Int), Refusal> {
        let lines = (tail as NSString).components(separatedBy: "\n")
        guard cursor.columns > 0, (0..<cursor.columns).contains(cursor.column), cursor.rowsAboveLastInk >= 0,
              let lastInked = lines.lastIndex(where: { inkedLength($0) > 0 })
        else { return .failure(.noText) }

        // Walk up from the last inked row, line by line, taking off the rows each line covers.
        var index = lastInked
        var rowsLeft = cursor.rowsAboveLastInk
        // The last line's rows end at its last inked one: typed spaces can reach a row further, and
        // that row shows nothing the pixels could have counted from.
        var lastRow = (inkedLength(lines[lastInked]) - 1) / cursor.columns
        while true {
            if let refusal = refusal(for: lines[index], at: index, columns: cursor.columns, isCompleteText: isCompleteText) {
                return .failure(refusal)
            }
            if rowsLeft <= lastRow { break }
            rowsLeft -= lastRow + 1
            index -= 1
            guard index >= 0 else { return .failure(.noText) }
            lastRow = max(0, lines[index].utf16.count - 1) / cursor.columns
        }

        // Every character of the line takes one cell and one UTF-16 unit (checked above), so cells,
        // characters and units are the same count from here on.
        let cells = Array(lines[index].unicodeScalars)
        let caret = (lastRow - rowsLeft) * cursor.columns + cursor.column
        guard cells.dropFirst(caret).prefix(freeCells).allSatisfy(\.properties.isWhitespace) else {
            return .failure(.textAfterCursor)
        }
        // The text drops cells nothing was ever written to, so a cursor can stand past its line's end.
        let row = cells.prefix(caret) + Array(repeating: " ", count: max(0, caret - cells.count))
        let typed = Array(typedRun.unicodeScalars)
        let shown = zip(typed.reversed(), row.reversed()).prefix { $0 == $1 }.count
        guard !typed.isEmpty, shown >= min(typed.count, TerminalTypedRun.proofLength) else { return .failure(.notWhatWasTyped) }

        let label = row.dropLast(shown)
        let text = typed.suffix(shown)
        guard text.first?.properties.isWhitespace == true || label.last.map(canPrecedeInput) ?? true else {
            return .failure(.startsInsideWord)
        }
        let above = lines[..<index].last { inkedLength($0) > 0 }
        guard !TerminalSecretPrompt.asks(string(label), lineAbove: above) else { return .failure(.secretPrompt) }
        let start = lines[..<index].reduce(0) { $0 + $1.utf16.count + 1 }
        return .success((string(text), start))
    }

    /// Whether what the user writes can begin right after `scalar`: after a blank, the end of a shell
    /// prompt, or the border of a window or box.
    private static func canPrecedeInput(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isWhitespace || "$%#>|".unicodeScalars.contains(scalar) || (0x2500...0x259F).contains(scalar.value)
    }

    // MARK: - Rows

    private static func refusal(for line: String, at index: Int, columns: Int, isCompleteText: Bool) -> Refusal? {
        guard index > 0 || isCompleteText else { return .cutLine }
        guard line.unicodeScalars.allSatisfy(takesOneCell) else { return .uncertainWidth }
        let length = line.utf16.count
        return length > 0 && length % columns == 0 ? .fullRows : nil
    }

    /// The line's length without the blanks at its end, which paint nothing.
    private static func inkedLength(_ line: String) -> Int {
        let scalars = line.unicodeScalars
        guard let last = scalars.lastIndex(where: { !$0.properties.isWhitespace }) else { return 0 }
        return line.utf16.distance(from: line.startIndex, to: scalars.index(after: last))
    }

    /// Whether a terminal draws `scalar` in exactly one cell, as far as that is certain. East Asian
    /// wide characters and emoji take two, combining marks and joiners none. Everything past the
    /// Basic Multilingual Plane is refused as well: it is mostly emoji, and two UTF-16 units.
    private static func takesOneCell(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x20..<0x7F:
            return true
        case 0x1100...0x11FF, 0x2329...0x232A, 0x2630...0x2637, 0x268A...0x268F, 0x2E80...0xA4CF, 0xA960...0xA97F,
             0xAC00...0xD7FF, 0xF900...0xFAFF, 0xFE30...0xFE6F, 0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x10000...:
            return false
        default:
            break
        }
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark, .format, .control, .unassigned:
            return false
        default:
            return !scalar.properties.isEmojiPresentation
        }
    }

    private static func string(_ scalars: some Sequence<Unicode.Scalar>) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }
}
