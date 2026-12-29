import Foundation

/// File overview:
/// Finds the line a terminal's cursor stands on in the terminal's Accessibility text, and gives back
/// that line alone, split at the cursor.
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
        /// A character stands where the cursor is: text after the cursor (a shell's own suggestion),
        /// or not a cursor at all.
        case occupiedCell = "occupied-cell"
        case notWhatWasTyped = "not-what-was-typed"
        case passwordPrompt = "password-prompt"
    }

    /// The cursor's line in `tail` (see `TerminalTextTail`) and the line's start within it, in UTF-16
    /// units.
    static func caretLine(
        in tail: String, isCompleteText: Bool, cursor: TerminalCursorCell, typedRun: String
    ) -> Result<(line: TerminalCaretLine, start: Int), Refusal> {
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
        guard caret >= cells.count || cells[caret] == " " else { return .failure(.occupiedCell) }
        // The text drops cells nothing was ever written to, so a cursor can stand past its line's end.
        let padding = String(repeating: " ", count: max(0, caret - cells.count))
        let line = TerminalCaretLine(
            before: lastSegment(of: string(cells.prefix(caret)) + padding),
            after: firstSegment(of: string(cells.dropFirst(caret)))
        )
        guard !typedRun.isEmpty, line.before.hasSuffix(typedRun) else { return .failure(.notWhatWasTyped) }
        // The whole row, not only the part kept above: the prompt may stand on the far side of a gap.
        guard !looksLikePasswordPrompt(string(cells.prefix(caret))) else { return .failure(.passwordPrompt) }
        let start = lines[..<index].reduce(0) { $0 + $1.utf16.count + 1 }
        return .success((line, start))
    }

    /// Whether `line` asks for a password. Ghostty reports a local prompt through secure input, but one
    /// on the far side of ssh looks like any other line. Text after the prompt counts too: whatever is
    /// typed there is still the secret.
    static func looksLikePasswordPrompt(_ line: String) -> Bool {
        let lowercased = line.lowercased()
        return ["password", "passphrase", "passcode", "passwd"].contains { word in
            lowercased.range(of: word).map { lowercased[$0.upperBound...].contains(":") } ?? false
        }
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

    // MARK: - Panes

    /// A row of the screen can hold more than the user's line: tmux and editors put panes side by side
    /// with a rule between them, boxes have a border, and a shell prints a clock at the right edge.
    /// The user's text is the part around the cursor that no box-drawing character and no wide gap
    /// interrupts; the rest is other output and stays here.
    static let gapLength = 8

    private static func lastSegment(of text: String) -> String {
        let characters = Array(text)
        let start = characters.lastIndex(where: isDivider).map { $0 + 1 } ?? 0
        var segment = characters[start...]
        // A gap that reaches the cursor is typed spaces, or a line that begins far to the right.
        if let gapEnd = lastGapEnd(in: segment) { segment = segment[gapEnd...] }
        return String(segment)
    }

    private static func firstSegment(of text: String) -> String {
        let characters = text.prefix { !isDivider($0) }
        var blanks = 0
        for (index, character) in characters.enumerated() {
            blanks = character == " " ? blanks + 1 : 0
            if blanks == gapLength { return String(characters.prefix(index + 1 - gapLength)) }
        }
        return String(characters)
    }

    /// The index just after the last gap that has text on its right.
    private static func lastGapEnd(in characters: ArraySlice<Character>) -> Int? {
        var blanks = 0
        for index in characters.indices.reversed() {
            blanks = characters[index] == " " ? blanks + 1 : 0
            // Blanks up to the cursor have nothing on their right: not a gap between two things.
            if blanks == gapLength, index + gapLength < characters.endIndex { return index + gapLength }
        }
        return nil
    }

    /// Box-drawing and block characters (U+2500 to U+259F).
    private static func isDivider(_ character: Character) -> Bool {
        character.unicodeScalars.contains { (0x2500...0x259F).contains($0.value) }
    }

    private static func string(_ scalars: ArraySlice<Unicode.Scalar>) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }
}
