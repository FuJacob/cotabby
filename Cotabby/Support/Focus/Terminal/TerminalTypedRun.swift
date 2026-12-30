import CoreGraphics
import Foundation

/// File overview:
/// Remembers what the user typed on a terminal's current line. It is two things at once: the proof that
/// a caret found in the terminal's pixels is really where the user is typing, and the only text of the
/// terminal that a request may hold (see `TerminalScreenTextMapper`).
///
/// A caret from pixels rests on several readings that can each be off without showing it: the text can
/// be half a second old, a row can be miscounted, a line drawn in the cursor's colour can pass for the
/// cursor. All of those put the caret on text that does not end with what was just typed. So a caret
/// is only believed when the text before it ends with this run, and `git s` read as `git ` is refused
/// instead of completed to `git sstatus`. The same rule keeps carets away from password prompts that
/// do not echo, from an editor's command mode, and from shells that rewrite what was typed.
///
/// Anything whose effect on the line is not known from the key alone (arrows, Return, Escape, Tab,
/// Command and Control shortcuts, a mouse click) empties the run, and a caret waits until enough has
/// been typed again. Return is one of them, so the run never reaches back to an earlier line.
///
/// Held in memory by `TerminalCursorTracker` until the line ends, never logged.
nonisolated struct TerminalTypedRun: Equatable, Sendable {
    /// More than fits a request. A longer line keeps its end.
    static let maximumLength = 1000
    /// How many of the last characters the terminal must show before the cursor. Fewer would let
    /// another line pass; more would refuse a text that a program broke into rows by itself.
    static let proofLength = 16
    /// Fewer characters than this occur at the end of too many lines to prove anything, and a single
    /// key is often an answer to a prompt rather than writing.
    static let minimumLength = 3

    /// What a key did to the line, as far as the key alone tells.
    enum Edit: Equatable, Sendable {
        case append(String)
        case deleteLast
        case unknown
    }

    private(set) var text = ""

    /// Whether the run is long enough to tell its line from others.
    var identifiesLine: Bool {
        text.count >= Self.minimumLength && text.filter { !$0.isWhitespace }.count >= 2
    }

    mutating func apply(_ edit: Edit) {
        switch edit {
        case let .append(typed):
            text = String((text + typed).suffix(Self.maximumLength))
        case .deleteLast:
            text = String(text.dropLast())
        case .unknown:
            text = ""
        }
    }

    /// Reads a key as an edit. The values are those of a `CapturedInputEvent`.
    static func edit(
        isTextMutation: Bool, keyCode: CGKeyCode, characters: String, flags: CGEventFlags
    ) -> Edit {
        guard isTextMutation, !flags.contains(.maskCommand), !flags.contains(.maskControl) else { return .unknown }
        // Option-Backspace takes a whole word, and what a word is depends on the shell.
        if keyCode == backspaceKeyCode { return flags.contains(.maskAlternate) ? .unknown : .deleteLast }
        return edit(inserting: characters)
    }

    /// Text put on the line without a key: an accepted suggestion.
    static func edit(inserting text: String) -> Edit {
        isPrintable(text) ? .append(text) : .unknown
    }

    /// Whether every scalar puts a mark or a space on the line. Function keys arrive as private-use
    /// characters (U+F700 and up) and a dead key as nothing at all.
    static func isPrintable(_ characters: String) -> Bool {
        !characters.isEmpty && characters.unicodeScalars.allSatisfy { scalar in
            if scalar == " " { return true }
            return !(0xF700...0xF8FF).contains(scalar.value)
                && scalar.properties.generalCategory != .control
                && !scalar.properties.isWhitespace
        }
    }

    /// `kVK_Delete`. Forward delete changes the text after the caret, so it counts as unknown.
    private static let backspaceKeyCode: CGKeyCode = 51
}
