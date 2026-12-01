import CoreGraphics
import Foundation

/// A terminal cursor measured from the terminal's pixels, for terminals whose Accessibility element
/// reports no cursor offset or character bounds (`TerminalAppDetector.reportsNoCursor`). Produced by
/// `TerminalCursorTracker`, consumed by `FocusSnapshotResolver`, which turns it into the field's
/// selection and caret rect.
nonisolated struct TerminalCursorFix: Equatable, Sendable {
    /// The terminal text area's frame the measurement was taken in (Accessibility coordinates).
    let elementFrame: CGRect
    /// The cursor's cell, zero width, in Accessibility coordinates (top-left origin).
    let caretRect: CGRect
    /// Text rows from the cursor's row down to the lowest inked row on screen.
    let rowsAboveLastInk: Int
    /// The cursor's column in cells.
    let column: Int
    let measuredAt: Date
}

/// The narrow seam the resolver needs. Returns the latest fix for the terminal at `elementFrame` at
/// once, and may start a fresh measurement in the background (`textLength` tells a changed terminal
/// from a repeat poll); the provider then asks focus tracking to resolve again once it has it.
///
/// A protocol rather than the concrete `TerminalCursorTracker` so the value-typed resolver stays free
/// of ScreenCaptureKit and its scheduling; resolvers built without one (tests, previews) skip it.
@MainActor
protocol TerminalCursorProviding: AnyObject {
    func cursorFix(processIdentifier: pid_t, elementFrame: CGRect, textLength: Int) -> TerminalCursorFix?
}
