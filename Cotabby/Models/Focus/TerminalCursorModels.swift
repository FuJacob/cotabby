import CoreGraphics
import Foundation

/// File overview:
/// The values that pass between a terminal that reports no cursor (Ghostty), the tracker that finds
/// the cursor in its pixels, and the resolver that publishes the caret. A caret is made in two steps
/// from two sources: `TerminalCursorSighting` is what a screen capture showed, `TerminalCaret` is that
/// sighting confirmed against the terminal's text. Only the second ever leaves the tracker.

/// The terminal text area a cursor is measured in: a moved or resized window lays out a different
/// grid, and two tabs or splits of one window share its process and can share its frame while showing
/// different text. Built by `FocusSnapshotResolver` on each poll and compared by
/// `TerminalCursorTracker`, which forgets everything it knows when it changes.
nonisolated struct TerminalTextArea: Equatable, Sendable {
    let processIdentifier: pid_t
    /// `AXHelper.elementIdentity`: every tab and split is its own Accessibility element.
    let elementIdentity: String
    /// In Accessibility coordinates.
    let frame: CGRect
}

/// Where a cursor stands on the terminal's grid, counted in cells.
nonisolated struct TerminalCursorCell: Equatable, Sendable {
    let column: Int
    /// The grid's width, which decides how many screen rows a line of the text takes.
    let columns: Int
    /// Rows from the cursor's row down to the lowest inked row on screen (0 when it is that row).
    let rowsAboveLastInk: Int
}

/// A cursor seen in one capture of the terminal's pixels.
nonisolated struct TerminalCursorSighting: Equatable, Sendable {
    let cell: TerminalCursorCell
    /// The cursor's cell with zero width, in Accessibility coordinates (top-left origin).
    let caretRect: CGRect
    let cellWidth: CGFloat
}

/// The caret's own line: the only text of a terminal screen that may leave the resolver.
nonisolated struct TerminalCaretLine: Equatable, Sendable {
    let before: String
    let after: String
}

/// A sighting confirmed against the terminal's text: what `FocusSnapshotResolver` publishes.
nonisolated struct TerminalCaret: Equatable, Sendable {
    let line: TerminalCaretLine
    /// Zero width, in Accessibility coordinates.
    let caretRect: CGRect
    let cellWidth: CGFloat
}

/// Reads of the terminal's Accessibility text, handed over as closures so the provider decides
/// whether to pay for them (each is a round trip to the terminal) and tests can answer without one.
struct TerminalTextReader {
    /// `AXNumberOfCharacters`. Ghostty counts characters here but answers ranges in UTF-16 units.
    let characterCount: () -> Int?
    /// `AXStringForRange`; nil when the range reaches past the text, and possibly when it cuts a
    /// character in two.
    let string: (NSRange) -> String?
}

/// The narrow seam the resolver needs. A protocol rather than the concrete `TerminalCursorTracker` so
/// the value-typed resolver stays free of ScreenCaptureKit and its scheduling; resolvers built without
/// one (tests, previews) skip it.
@MainActor
protocol TerminalCaretProviding: AnyObject {
    /// Whether the user turned terminal carets on. While false the resolver asks nothing else, so a
    /// terminal resolves exactly as it does without this feature.
    var isEnabled: Bool { get }

    /// The caret of `textArea`, or nil while it is not certain. Answers at once; measuring happens on
    /// the provider's own schedule.
    func caret(in textArea: TerminalTextArea, text: TerminalTextReader) -> TerminalCaret?
}
