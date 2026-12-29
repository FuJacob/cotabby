import CoreGraphics
import Foundation

/// File overview:
/// Cuts a terminal's focus snapshot down to the line being typed.
///
/// Ghostty's text area holds the whole scrollback: earlier commands, program output, whatever a tool
/// printed. The resolver reads part of it like it reads any field, and from the snapshot that text
/// would flow on into prompts, history lookups and debug logs, for an endpoint engine off this Mac.
/// Replacing the text here, in the one value everything downstream is built from, is what keeps it
/// from leaving: nothing later has to remember to drop it.
///
/// Used by `FocusSnapshotResolver` for terminals that report no cursor, while the user has terminal
/// carets turned on. Pure.
enum TerminalCaretLineSnapshot {
    /// `caret` is nil while the cursor's place is not certain. The snapshot then has no text at all,
    /// and an empty field gets no suggestion.
    static func reducing(
        _ snapshot: FocusedInputSnapshot, to caret: TerminalCaret?, caretRect: CGRect?
    ) -> FocusedInputSnapshot {
        let before = caret?.line.before ?? ""
        return FocusedInputSnapshot(
            applicationName: snapshot.applicationName,
            bundleIdentifier: snapshot.bundleIdentifier,
            processIdentifier: snapshot.processIdentifier,
            elementIdentifier: snapshot.elementIdentifier,
            role: snapshot.role,
            subrole: snapshot.subrole,
            caretRect: caretRect ?? snapshot.caretRect,
            inputFrameRect: snapshot.inputFrameRect,
            caretSource: caret == nil ? snapshot.caretSource : "terminal pixels",
            // The cursor's own cell, painted by the terminal: as exact as a host-reported caret.
            caretQuality: caret == nil ? snapshot.caretQuality : .exact,
            observedCharWidth: caret?.cellWidth ?? snapshot.observedCharWidth,
            // Left out: measured around the start of the scrollback, not around this caret.
            observedContentEdges: nil,
            precedingText: before,
            trailingText: caret?.line.after ?? "",
            selection: NSRange(location: before.utf16.count, length: 0),
            isSecure: snapshot.isSecure,
            isIntegratedTerminal: snapshot.isIntegratedTerminal,
            isWebContentField: snapshot.isWebContentField,
            isTerminalCaretLine: true,
            focusChangeSequence: snapshot.focusChangeSequence,
            focusedURLString: snapshot.focusedURLString,
            resolvedFieldStyle: snapshot.resolvedFieldStyle,
            // Left out: a shell puts the running command and the folder in the window's title, and a
            // title that changes with each command would read as a new field each time.
            windowTitle: nil,
            fieldPlaceholder: nil,
            hostTextMetrics: nil,
            elementFrameRect: snapshot.elementFrameRect,
            hostMarkedTextRange: snapshot.hostMarkedTextRange
        )
    }
}
