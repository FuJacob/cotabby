import ApplicationServices
import CoreGraphics
import Foundation

/// File overview:
/// Gathers the Accessibility answers `ChromiumCaretRounding` decides from, and nothing else.
///
/// Why this is its own type: the rule is pure and can be replayed over recorded carets, while asking
/// a host is a main-thread, cross-process call whose cost has to stay visible. This file owns only
/// *which* questions are asked, when, and in what order. `AXTextGeometryResolver` builds one per
/// resolution, and only for an element Chromium vends (`support(...)` is nil for everything else, so
/// WebKit and AppKit fields never reach this code). It hands over the one box it already has; a nil
/// answer means "no correction", and the resolver returns the caret it would have returned anyway.
///
/// Cost on top of the resolver's own calls, per poll:
///   - text field: 1 (the caret's own box), and 3 more at a soft wrap for the caret's line; none in a
///     one-line field at 1x;
///   - contenteditable: 2 (the previous character's box), and 2 more at a soft wrap;
///   - at the start of the text, after a line break, on an empty line: none.
@MainActor
struct ChromiumCaretReader {
    /// What is known about the element before anything is asked, from the role and the attribute lists
    /// already fetched for it.
    struct Support: Equatable {
        /// Whether it advertises the marker queries for the text around the caret. A text field's two
        /// edges come from index queries and need none of them.
        let readsTextMarkers: Bool
        /// Whether it is a one-line field by role (an `<input>`, not a `<textarea>`).
        let isSingleLineField: Bool
    }

    private let support: Support
    private let queries: AXTextGeometryResolver.CaretQueries
    /// The element's frame in Cocoa points, which every box is checked against.
    private let anchorFrame: CGRect?

    /// Nil when there is nothing to correct: the element is not Chromium's, text is selected, or no
    /// character touches the caret because it starts the text or a paragraph.
    init?(
        support: Support?,
        selection: NSRange,
        previousCharacter: Character?,
        queries: AXTextGeometryResolver.CaretQueries,
        anchorFrame: CGRect?
    ) {
        guard let support, selection.length == 0, selection.location > 0, previousCharacter?.isNewline != true else {
            return nil
        }
        self.support = support
        self.queries = queries
        self.anchorFrame = anchorFrame
    }

    /// Nil unless Chromium vends the element.
    static func support(role: String, attributes: Set<String>, parameterizedAttributes: Set<String>) -> Support? {
        guard WebContentFieldDetector.isChromiumElement(attributes) else { return nil }
        return Support(
            readsTextMarkers: AXHelper.readsTextAroundMarkerCaret(parameterizedAttributes: parameterizedAttributes),
            isSingleLineField: FocusedInputContext.isSingleLineRole(role)
        )
    }

    /// The corrected caret of a `<textarea>` or `<input>`, whose previous character's box (in Cocoa
    /// points) the resolver has just read. `zeroLengthBox` asks for the caret's own box, a zero-length
    /// `AXBoundsForRange` as answered: it equals the text marker's in all 448 recorded carets where
    /// both answered, and unlike the marker's it also answers at the end of the text, where people
    /// type. The resolver passes it in because a later branch may need the same answer.
    func correctedCaret(previousCharacterBox: CGRect, zeroLengthBox: () -> CGRect?) -> CGRect? {
        guard !keepsHostCaret(at: previousCharacterBox), let caretBox = cocoaBox(zeroLengthBox()) else {
            return nil
        }
        return correctedCaret(caretBox: caretBox, previousCharacterBox: previousCharacterBox) {
            support.readsTextMarkers ? queries.selectedMarkerRange().flatMap(queries.lineTextBeforeMarker) : nil
        }
    }

    /// The corrected caret of a contenteditable, whose marker range and its box (in Cocoa points) the
    /// resolver has just read. Its root answers no index query at all. A box as wide as an empty line
    /// is left alone before anything is asked: its left edge is already the caret. An `<input>` whose
    /// index queries failed on this poll comes here too, and keeps to the same policy as on the others.
    func correctedCaret(markerRange: CFTypeRef, caretBox: CGRect) -> CGRect? {
        guard support.readsTextMarkers, caretBox.width <= ChromiumCaretRounding.maximumCaretWidth,
              !keepsHostCaret(at: caretBox),
              let previousBox = cocoaBox(queries.characterBoxBeforeMarker(markerRange))
        else {
            return nil
        }
        return correctedCaret(caretBox: caretBox, previousCharacterBox: previousBox) {
            queries.lineTextBeforeMarker(markerRange)
        }
    }

    /// See `ChromiumCaretRounding.keepsHostCaret`, for the display `box` is on.
    private func keepsHostCaret(at box: CGRect) -> Bool {
        ChromiumCaretRounding.keepsHostCaret(
            inSingleLineField: support.isSingleLineField, displayScale: queries.displayScale(box)
        )
    }

    /// Decides, and asks for the line's text only if the decision needs it.
    private func correctedCaret(caretBox: CGRect, previousCharacterBox: CGRect, lineText: () -> String?) -> CGRect? {
        let scale = queries.displayScale(caretBox)
        func decide(_ text: ChromiumCaretRounding.LineText) -> ChromiumCaretRounding.Decision {
            ChromiumCaretRounding.decide(ChromiumCaretRounding.Input(
                caretBox: caretBox, previousCharacterBox: previousCharacterBox, lineTextBeforeCaret: text, displayScale: scale
            ))
        }
        var decision = decide(.notAsked)
        if decision == .needsLineText {
            decision = decide(lineText().map { .answered($0) } ?? .unanswered)
        }
        guard case .corrected(let caret) = decision else { return nil }
        return caret
    }

    /// An Accessibility box in Cocoa points, or nil when it is missing, empty of height, not finite, or
    /// not at this field: the same checks the resolver applies to its own answers.
    private func cocoaBox(_ raw: CGRect?) -> CGRect? {
        guard let raw, raw.height > 0, AXHelper.rectHasFiniteComponents(raw) else { return nil }
        let cocoa = AXHelper.validatedCocoaTextRect(fromAccessibilityRect: raw, anchorFrame: anchorFrame)
        return AXHelper.isRect(cocoa, nearAnchor: anchorFrame) ? cocoa : nil
    }
}
