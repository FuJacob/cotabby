import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// File overview:
/// Resolves caret and input-frame geometry from AX elements. This file centralizes the fragile
/// browser/native heuristics used to place overlays, caret badges, and screenshot crops correctly.
///
/// Separating geometry heuristics from candidate selection in `FocusSnapshotResolver` makes
/// compatibility bugs easier to reason about: if the wrong element is selected, the snapshot
/// resolver is at fault; if the right element is selected but the caret anchor is wrong, this
/// geometry layer is the place to debug.

/// Pairs a caret rect with the method that produced it, so callers can decide
/// whether to trust the position or search for a better geometry source.
struct CaretGeometryResult {
    let rect: CGRect
    let quality: CaretGeometryQuality
    /// Observed average character width in Cocoa points, derived from real AX child frame
    /// measurements. Used by caret prediction after tab insertion so the overlay shift matches
    /// the actual font instead of guessing with a system font fallback. Nil when no child
    /// frame data was available (e.g. BoundsForRange worked directly).
    let observedCharWidth: CGFloat?
    /// Content edges measured from the same child text-run frames (see `ObservedContentEdges`).
    /// Nil when no child frame data was available.
    let observedContentEdges: ObservedContentEdges?
    /// Which answer or mapping placed the rect (e.g. which caret-to-run mapping mode ran).
    /// Surfaces in the debug caret badge and the structured logs via the caret source label.
    let sourceDetail: CaretSourceDetail?
    /// Whether a weak primary result should trigger the expensive descendant geometry search.
    /// False when this resolver already inspected the relevant descendants and intentionally
    /// demoted an ambiguous frame so presentation-time text layout can repair it.
    let allowsDeepSearch: Bool
    /// Points `ChromiumCaretRounding` added to the x the host's own answer gave, 0 for every other
    /// caret. Kept so a consumer that compares one poll's caret with the last can take it out again.
    let roundingCorrection: CGFloat

    init(
        rect: CGRect,
        quality: CaretGeometryQuality,
        observedCharWidth: CGFloat? = nil,
        observedContentEdges: ObservedContentEdges? = nil,
        sourceDetail: CaretSourceDetail? = nil,
        allowsDeepSearch: Bool = true,
        roundingCorrection: CGFloat = 0
    ) {
        self.rect = rect
        self.quality = quality
        self.observedCharWidth = observedCharWidth
        self.observedContentEdges = observedContentEdges
        self.sourceDetail = sourceDetail
        self.allowsDeepSearch = allowsDeepSearch
        self.roundingCorrection = roundingCorrection
    }
}

@MainActor
struct AXTextGeometryResolver {
    /// Resolves the full input frame for workflows that need the whole field bounds, such as
    /// screenshot cropping and field-level diagnostics. This stays separate from caret resolution
    /// because not every consumer wants the same geometry contract.
    func resolveInputFrameRect(for element: AXUIElement) -> CGRect? {
        guard let frame = AXHelper.rectValue(for: "AXFrame" as CFString, on: element),
            !frame.isEmpty
        else {
            return nil
        }

        return AXHelper.cocoaRect(fromAccessibilityRect: frame)
    }

    /// Throttle window shared by the Branch 2.5 static-text-run walk and `FocusSnapshotResolver`'s
    /// deep caret BFS: short enough that caret geometry trails fast typing by at most one window,
    /// long enough to keep a few-hundred-node AX walk off every poll tick and keystroke in
    /// Gmail-class hosts.
    static let walkThrottleInterval: TimeInterval = 0.1

    /// The caret box's width in points: the insertion point is a position, so every branch
    /// publishes the same thin box whatever width the host's answer had.
    private static let caretWidth: CGFloat = 2

    /// Finds the best caret anchor available, preferring bounds-for-range and falling back to element frame.
    /// `cocoaAnchorFrame` is the element's AXFrame already converted to Cocoa coordinates — it serves
    /// as the ground-truth reference for detecting whether text-range rects need pixel-to-point scaling.
    /// `undoesChromiumRounding` is set only for elements Chromium vends on a display `ChromiumCaretRounding`
    /// covers; without it no branch asks or answers anything different. `queries` is for tests that
    /// stand in for a host.
    func resolveCaretRect(
        for element: AXUIElement,
        selection: NSRange,
        supportsBoundsForRange: Bool,
        supportsFrame: Bool,
        cocoaAnchorFrame: CGRect?,
        textValue: String? = nil,
        textSelection: NSRange? = nil,
        staticRunThrottle: FocusSessionWalkThrottle<[StaticTextRun]>? = nil,
        focusChangeSequence: UInt64 = 0,
        supportsLineQueries: Bool = false,
        zeroLengthVerdicts: ZeroLengthCaretVerdictStore? = nil,
        undoesChromiumRounding: Bool = false,
        queries: CaretQueries? = nil
    ) -> CaretGeometryResult? {
        let queries = queries ?? .accessibility(element)
        let selectionInTextValue = textSelection ?? selection

        // Branch 1 (previous-character trailing edge). Ask the host for the bounds of the character
        // before the caret and take its trailing edge: for left-to-right text that IS the insertion
        // point, and its box is the real rendered line. Measured against TextEdit and Chrome, this
        // answer coincides with the zero-length caret query on x while the zero-length query is the
        // less trustworthy one: TextKit reports the end-of-document caret one line too high, and
        // Chrome reports a caret after a trailing newline at the end of the previous line. A previous
        // character that is itself a line break describes the previous line, so that case defers to
        // the zero-length query below.
        // Gated on `supportsBoundsForRange` because the API is a synchronous cross-process call into
        // the focused app's AX implementation; the `AXHelper.isRect(_:nearAnchor:)` validator stays as
        // a correctness guard for supporters that return rects belonging to an unrelated range.
        let previousCharacter = Self.character(before: selectionInTextValue.location, in: textValue)
        // `ChromiumCaretRounding` needs the edge a branch does not already have, which costs the host
        // another question. Nil, and so never asked, unless the caret is an insertion point with a
        // character before it in its own paragraph.
        let followsCharacter = selection.length == 0 && previousCharacter?.isNewline == false
        let secondEdge = undoesChromiumRounding && followsCharacter ? queries : nil
        if supportsBoundsForRange,
            selection.location > 0,
            let previousCharacter, !previousCharacter.isNewline,
            let rect = queries.boundsForRange(NSRange(location: selection.location - 1, length: 1)),
            rect.width > 0, rect.height > 0, AXHelper.rectHasFiniteComponents(rect) {
            let cocoaRect = AXHelper.validatedCocoaTextRect(
                fromAccessibilityRect: rect,
                anchorFrame: cocoaAnchorFrame
            )
            if AXHelper.isRect(cocoaRect, nearAnchor: cocoaAnchorFrame) {
                let isRightToLeft = textValue.map(TextDirectionDetector.isRightToLeft) ?? false
                let caret = CaretGeometryResult(
                    rect: Self.caretRect(afterCharacterFrame: cocoaRect, rightToLeft: isRightToLeft),
                    quality: .exact,
                    sourceDetail: .previousCharacter
                )
                let caretBox = isRightToLeft ? nil : secondEdge?.boundsForRange(NSRange(location: selection.location, length: 0))
                return Self.undoingChromiumRounding(
                    in: caret, caretBox: Self.cocoaTextBox(caretBox, anchorFrame: cocoaAnchorFrame), previousCharacterBox: cocoaRect
                )
            }
        }

        // Branch 1.2: zero-length BoundsForRange at the caret. Reached at the start of a field or
        // right after a line break. Hosts answer this with a zero-WIDTH rect, so the check is on
        // height, not `isEmpty` (which is true for any zero-width rect and used to discard every
        // legitimate caret box here).
        if supportsBoundsForRange,
            let rect = queries.boundsForRange(NSRange(location: selection.location, length: 0)),
            rect.height > 0, AXHelper.rectHasFiniteComponents(rect) {
            let cocoaRect = AXHelper.validatedCocoaTextRect(
                fromAccessibilityRect: rect,
                anchorFrame: cocoaAnchorFrame
            )
            if AXHelper.isRect(cocoaRect, nearAnchor: cocoaAnchorFrame) {
                let normalized = normalizedCaretRect(fromZeroLengthRangeRect: cocoaRect)
                return zeroLengthCaretResult(
                    normalized,
                    context: ZeroLengthCaretContext(
                        element: element,
                        caretLocation: selection.location,
                        supportsLineQueries: supportsLineQueries,
                        anchorFrame: cocoaAnchorFrame,
                        isAtTextEndAfterNewline: previousCharacter?.isNewline == true
                            && selectionInTextValue.location >= ((textValue ?? "") as NSString).length,
                        hostAnswer: rect,
                        probe: ZeroLengthCaretProbe(
                            text: (textValue ?? "") as NSString,
                            caret: selectionInTextValue.location,
                            documentOffset: selection.location - selectionInTextValue.location,
                            boundsForRange: LineGeometryQueries.accessibility(element).boundsForRange
                        ),
                        verdicts: zeroLengthVerdicts,
                        focusChangeSequence: focusChangeSequence
                    )
                )
            }
        }

        // Branch 1.5: Chromium / WebKit AXTextMarker fallback.
        // Apps like Discord/Chrome fail NSRange queries but return a correct bounding box
        // when we ask for the caret via their internal AXTextMarkerRange objects. The caret box is
        // zero-width, so only its height is checked.
        if let markerCaret = queries.markerCaret(),
            markerCaret.box.height > 0, AXHelper.rectHasFiniteComponents(markerCaret.box) {
            let cocoaRect = AXHelper.validatedCocoaTextRect(
                fromAccessibilityRect: markerCaret.box,
                anchorFrame: cocoaAnchorFrame
            )
            if AXHelper.isRect(cocoaRect, nearAnchor: cocoaAnchorFrame) {
                let caret = CaretGeometryResult(
                    rect: normalizedCaretRect(fromZeroLengthRangeRect: cocoaRect),
                    quality: .exact,
                    sourceDetail: .textMarker
                )
                // A box as wide as an empty line is one the rule declines, so nothing is asked about it.
                let isInsertionPoint = cocoaRect.width <= ChromiumCaretRounding.maximumCaretWidth
                let previousBox = isInsertionPoint ? secondEdge?.characterBoxBeforeMarker(markerCaret.range) : nil
                return Self.undoingChromiumRounding(
                    in: caret, caretBox: cocoaRect,
                    previousCharacterBox: Self.cocoaTextBox(previousBox, anchorFrame: cocoaAnchorFrame)
                )
            }
        }

        // Branch 2.5: Child text-run proportional estimation.
        // Gmail, Outlook, and other Chromium editors fail BoundsForRange entirely but expose
        // AXStaticText children with tight per-text-run AXFrames. Walk those children to find
        // which one contains the caret, then estimate position proportionally within its frame.
        if let parentText = textValue, !parentText.isEmpty {
            if let result = resolveCaretFromChildTextRuns(
                element: element,
                parentSelection: selectionInTextValue,
                parentText: parentText,
                fallbackFrame: cocoaAnchorFrame,
                staticRunThrottle: staticRunThrottle,
                focusChangeSequence: focusChangeSequence
            ) {
                return result
            }
        }

        // Branch 3: AXFrame fallback — no text-range data available, estimate from element bounds.
        if supportsFrame,
            let frame = AXHelper.rectValue(for: "AXFrame" as CFString, on: element), !frame.isEmpty {
            let cocoaRect = AXHelper.cocoaRect(fromAccessibilityRect: frame)
            if cocoaRect.width > 10, let text = textValue {
                let estimatedX = conservativeEstimatedCaretX(
                    in: cocoaRect,
                    text: text,
                    selection: selectionInTextValue
                )
                let clampedX = min(estimatedX, cocoaRect.maxX)
                return CaretGeometryResult(
                    rect: estimatedCaretRect(
                        in: cocoaRect,
                        caretX: clampedX,
                        text: text
                    ),
                    quality: .estimated
                )
            }
            return CaretGeometryResult(rect: cocoaRect, quality: .estimated)
        }

        return nil
    }

    /// `caret` with Chromium's rounding taken out of its x, or `caret` itself when either box is missing
    /// or `ChromiumCaretRounding` finds any doubt in them. Line, height, quality and source always stay
    /// the host answer's.
    private static func undoingChromiumRounding(
        in caret: CaretGeometryResult, caretBox: CGRect?, previousCharacterBox: CGRect?
    ) -> CaretGeometryResult {
        guard let caretBox, let previousCharacterBox,
              let caretX = ChromiumCaretRounding.caretX(caretBox: caretBox, previousCharacterBox: previousCharacterBox)
        else {
            return caret
        }
        return CaretGeometryResult(
            rect: CGRect(x: caretX, y: caret.rect.minY, width: caret.rect.width, height: caret.rect.height),
            quality: caret.quality,
            sourceDetail: caret.sourceDetail,
            roundingCorrection: caretX - caret.rect.minX
        )
    }

    /// A host's text box in Cocoa points, or nil when it is missing, has no height, is not finite, or is
    /// not at this field: the checks each branch makes on the answer it places the caret from.
    private static func cocoaTextBox(_ raw: CGRect?, anchorFrame: CGRect?) -> CGRect? {
        guard let raw, raw.height > 0, AXHelper.rectHasFiniteComponents(raw) else { return nil }
        let box = AXHelper.validatedCocoaTextRect(fromAccessibilityRect: raw, anchorFrame: anchorFrame)
        return AXHelper.isRect(box, nearAnchor: anchorFrame) ? box : nil
    }

    /// The three host queries a line-margin lookup issues, in call order.
    ///
    /// A value of closures rather than direct `AXHelper` calls so tests can stand in for a host and
    /// count calls: the capability gate's whole job is to issue *none* of these against a host that
    /// does not implement them, and only an injected host can prove that.
    struct LineGeometryQueries {
        /// `AXLineForIndex`: character offset -> visual line number.
        let lineForIndex: (Int) -> Int?
        /// `AXRangeForLine`: visual line number -> that line's character range.
        let rangeForLine: (Int) -> NSRange?
        /// `AXBoundsForRange`: character range -> its box, in Accessibility (top-left) coordinates.
        let boundsForRange: (NSRange) -> CGRect?

        /// A line number at or above this is treated as a malformed answer rather than a line to
        /// ask the host about.
        static let lineIndexLimit = 100_000

        /// The visual line holding the character at `offset` and that line's character range, or
        /// nil when the host declines, answers an implausible line number, or names a line with no
        /// characters (which has no box to measure). Two host round trips at most; the caller must
        /// already know the element advertises both line attributes.
        func nonEmptyLine(containing offset: Int) -> (index: Int, range: NSRange)? {
            guard let index = lineForIndex(offset), index >= 0, index < Self.lineIndexLimit,
                  let range = rangeForLine(index), range.length > 0
            else {
                return nil
            }
            return (index, range)
        }

        /// The real cross-process queries against `element`.
        static func accessibility(_ element: AXUIElement) -> LineGeometryQueries {
            LineGeometryQueries(
                lineForIndex: { index in
                    AXHelper.parameterizedIntValue(
                        for: kAXLineForIndexParameterizedAttribute as CFString, parameter: index, on: element
                    )
                },
                rangeForLine: { line in
                    AXHelper.parameterizedRangeValue(
                        for: kAXRangeForLineParameterizedAttribute as CFString, parameter: line, on: element
                    )
                },
                boundsForRange: { range in
                    AXHelper.parameterizedRectValue(
                        for: kAXBoundsForRangeParameterizedAttribute as CFString,
                        range: range,
                        on: element
                    )
                }
            )
        }
    }

    /// What one line-margin lookup is asked, bundled so both entry points stay small.
    struct LineEdgeRequest {
        /// The caret's document offset. Must be document-relative: a marker-synthesized selection is
        /// window-relative and would resolve some other visual line.
        let caretLocation: Int
        /// Document offset where the caret's paragraph starts, or nil when it lies before the text
        /// window. Nil means the paragraph began more than a window of text back, and no visual line
        /// is that long, so the caret's line cannot be the paragraph's first.
        let paragraphStart: Int?
        /// The field frame in Cocoa coordinates, used to convert and sanity-check the line's box.
        let anchorFrame: CGRect?
        /// Whether the element advertises all three line-query attributes.
        let supportsLineGeometry: Bool
    }

    /// Resolves where the host starts drawing text on the caret's visual line, using the host's
    /// line-query attributes (`AXLineForIndex` -> `AXRangeForLine` -> `AXBoundsForRange`).
    ///
    /// This exists because a field's `AXFrame` is not its text area. Microsoft Word publishes the
    /// whole page as one `AXTextArea`, so the frame's left edge is the edge of the *paper*, not the
    /// document's text margin — roughly an inch further left. Ghost text that wrapped onto a second
    /// line therefore started outside the margin, visibly out of alignment with the user's own text.
    /// The child-run walk that fills `ObservedContentEdges` elsewhere never runs for hosts like Word,
    /// because their caret resolves through `AXBoundsForRange` first.
    ///
    /// The result records whether the measured line is its paragraph's first visual line. A first
    /// line's left edge includes any first-line indent, so it is only a provisional stand-in for the
    /// margin the paragraph wraps to; `FocusSnapshotResolver` re-measures once the caret reaches a
    /// continuation line. Only the left edge is published: one line's top is not the text block's
    /// top, which is why the margin carries no `topY`.
    ///
    /// Up to three cross-process AX calls, so `supportsLineGeometry` must be true before any of them
    /// run. That gate is not a nicety: a synchronous AX call into a host that does not implement the
    /// attribute blocks the caller for the full messaging timeout, and issuing them from the focus
    /// path is what froze typing in the `AXBoundsForRange` incident that Branch 1 above still carries
    /// its own gate for. The caller already holds the element's parameterized-attribute set, so the
    /// check costs nothing extra, and it caches results per paragraph so steady typing issues none.
    ///
    /// Returns `.measured` only when every step succeeds, leaving callers on their existing
    /// frame-based guess otherwise. An empty line — which has no box to measure yet — is reported as
    /// `.emptyLine` rather than `.unavailable`, because typing makes it measurable and the caller
    /// retries it once the caret moves; every other failure would simply fail again.
    func resolveLineContentEdges(
        for element: AXUIElement,
        request: LineEdgeRequest
    ) -> LineContentEdgesOutcome {
        resolveLineContentEdges(using: .accessibility(element), request: request)
    }

    /// The same lookup against injected queries; see `resolveLineContentEdges(for:request:)`.
    func resolveLineContentEdges(
        using queries: LineGeometryQueries,
        request: LineEdgeRequest
    ) -> LineContentEdgesOutcome {
        guard request.supportsLineGeometry,
              request.caretLocation >= 0,
              let line = queries.lineForIndex(request.caretLocation),
              let lineRange = queries.rangeForLine(line)
        else {
            return .unavailable
        }
        // The caret's line right after Return has no characters yet, and a line holding only a
        // paragraph break can come back with a zero-width box: nothing to measure either way, but
        // only until the user types.
        guard lineRange.length > 0 else {
            return .emptyLine(caretLocation: request.caretLocation)
        }
        guard let rect = queries.boundsForRange(lineRange) else {
            return .unavailable
        }
        guard !rect.isEmpty else {
            return .emptyLine(caretLocation: request.caretLocation)
        }

        let cocoaRect = AXHelper.validatedCocoaTextRect(
            fromAccessibilityRect: rect,
            anchorFrame: request.anchorFrame
        )
        // `validatedCocoaTextRect` returns `.zero` for a non-finite AX rect, and with no anchor frame
        // to check against that would publish an edge at the screen origin — anchoring ghost text to
        // the corner of the display. Reject the degenerate rect before the anchor test, so the guard
        // does not depend on an anchor frame being present.
        guard AXHelper.rectHasFiniteComponents(cocoaRect), !cocoaRect.isEmpty else {
            return .unavailable
        }
        // A line rect that escapes the field is a mis-reported range, not a margin; ignore it rather
        // than anchoring ghost text somewhere the host is not drawing.
        if let anchorFrame = request.anchorFrame,
           !anchorFrame.isEmpty,
           !anchorFrame.insetBy(dx: -1, dy: -1).intersects(cocoaRect) {
            return .unavailable
        }

        // First line of its paragraph when the line starts at the paragraph's first character — or
        // before it, because some hosts answer an offset on an empty paragraph with the previous
        // line (NSTextView does). Either way the edge is not proven to be the wrap margin yet.
        let isParagraphFirstLine = request.paragraphStart.map { lineRange.location <= $0 } ?? false

        return .measured(
            LineContentEdgesMeasurement(
                edges: .lineQueryMargin(leftX: cocoaRect.minX),
                lineRect: cocoaRect,
                isParagraphFirstLine: isParagraphFirstLine,
                caretLocation: request.caretLocation
            )
        )
    }

    /// Best-effort caret estimate when AX exposes only the full field frame.
    ///
    /// This path is intentionally conservative. The previous `prefix.count * 8` heuristic drifted
    /// farther right as more text was accepted, especially in apps whose real font is narrower
    /// than the hard-coded guess or whose prefix spans multiple lines. We now:
    /// 1. Measure only the current line fragment after the last newline.
    /// 2. Use a system-font width estimate as a fallback proxy for rendered width.
    /// 3. Apply a modest upward bias because this fallback routinely underestimates larger editors
    ///    that only expose `AXFrame`, then keep a loose per-character ceiling as a guardrail.
    private func conservativeEstimatedCaretX(
        in cocoaRect: CGRect,
        text: String,
        selection: NSRange
    ) -> CGFloat {
        let nsText = text as NSString
        let safeLocation = min(selection.location, nsText.length)
        let prefix = nsText.substring(to: safeLocation)
        let currentLinePrefix = prefix.components(separatedBy: .newlines).last ?? prefix
        let lineNSString = currentLinePrefix as NSString

        let estimatedWidthBias: CGFloat = 1.1
        let measuredWidth =
            lineNSString.size(withAttributes: [
                .font: NSFont.systemFont(ofSize: 15)
            ]).width * estimatedWidthBias
        let perCharacterCeiling: CGFloat = 13.3 * estimatedWidthBias
        let estimatedWidth = min(
            measuredWidth,
            CGFloat(lineNSString.length) * perCharacterCeiling
        )

        return cocoaRect.minX + estimatedWidth
    }

    /// Converts an AX field frame into a one-line caret rect without pretending that the field's
    /// full chrome height is a text line. Single-line controls (such as browser omniboxes) center
    /// their text inside a substantially taller AX frame; using that frame verbatim makes
    /// caret-centered overlays land roughly one line too low. Explicit multiline values keep the
    /// last line at the field's bottom because the AX-only fallback cannot infer scrolling or
    /// paragraph layout safely.
    func estimatedCaretRect(in fieldFrame: CGRect, caretX: CGFloat, text: String) -> CGRect {
        let font = NSFont.systemFont(ofSize: 15)
        let estimatedLineHeight = ceil(font.ascender - font.descender + font.leading)
        let caretHeight = min(estimatedLineHeight, fieldFrame.height)
        let caretY = text.contains(where: \.isNewline)
            ? fieldFrame.minY
            : fieldFrame.midY - (caretHeight / 2)

        return CGRect(x: caretX, y: caretY, width: Self.caretWidth, height: caretHeight)
    }

    /// Walks AXStaticText children of a text container to find the one containing the caret,
    /// then estimates caret position proportionally within that child's AXFrame. This is the
    /// primary caret resolution path for Gmail, Outlook, and other Chromium editors where
    /// BoundsForRange fails but per-text-run child frames are precise.
    private func resolveCaretFromChildTextRuns(
        element: AXUIElement,
        parentSelection: NSRange,
        parentText: String,
        fallbackFrame: CGRect?,
        staticRunThrottle: FocusSessionWalkThrottle<[StaticTextRun]>? = nil,
        focusChangeSequence: UInt64 = 0
    ) -> CaretGeometryResult? {
        let parentTextLength = (parentText as NSString).length
        guard parentSelection.location <= parentTextLength else {
            return nil
        }

        // With a throttle, the expensive node walk is reused within the window while the
        // caret-placement math below still reruns against the live text and selection, so the
        // caret keeps tracking keystrokes inside slightly stale run frames. Deep-walk leaf calls
        // pass no throttle: they are already bounded by the resolver's deep-walk throttle upstream.
        let textRuns: [StaticTextRun]
        if let staticRunThrottle {
            textRuns = staticRunThrottle.value(
                focusChangeSequence: focusChangeSequence,
                interval: Self.walkThrottleInterval
            ) {
                collectStaticTextRuns(from: element)
            }
        } else {
            textRuns = collectStaticTextRuns(from: element)
        }

        guard !textRuns.isEmpty else { return nil }

        // Map the caret offset to a run by aligning run texts inside the parent value (see
        // `caretRunPlacementWithStart`). The run frame's Y is a real rendered line position, so a correct
        // run choice is what makes derived geometry trustworthy vertically.
        guard let placementWithStart = Self.caretRunPlacementWithStart(
            runTexts: textRuns.map(\.text),
            parentText: parentText,
            caretOffset: parentSelection.location
        ) else {
            return nil
        }
        let placement = placementWithStart.placement
        // The caret's own run up to the caret (see `runTextBeforeCaret`), from the live parent
        // value: the run's own text lags while typing.
        let runTextBeforeCaret = Self.runTextBeforeCaret(
            in: parentText, runStartOffset: placementWithStart.runStartOffset, caretOffset: parentSelection.location
        )

        // Electron editors may expose one AXStaticText child whose frame is the union of several
        // soft-wrapped lines. A proportional X inside that union has no relationship to the caret,
        // and the union's height is not a line box. Prefer the selected leaf's character bounds;
        // if the host withholds those too, demote to field-frame geometry so presentation-time
        // TextKit repair can lay out the complete prefix.
        let selectedRun = textRuns[placement.runIndex]
        let siblingLines = Self.lineGeometry(fromSingleLineRuns: textRuns)

        // Derive metrics only from runs that plausibly describe one visual line. A wrapped union
        // frame would divide one line's width by several lines' characters, poisoning both the
        // observed character width and the layout estimator that consumes it. Runs of a few
        // characters (CodeMirror's single-space spacers) carry more padding than glyph and skip
        // the width average.
        let measurableRuns = textRuns.filter(\.allowsProportionalCaretPlacement)
        var totalChars = 0
        var totalWidth: CGFloat = 0
        for run in measurableRuns where (run.text as NSString).length >= 4 {
            totalChars += (run.text as NSString).length
            totalWidth += run.frame.width
        }
        let charWidth: CGFloat? = totalChars > 0 ? totalWidth / CGFloat(totalChars) : nil

        guard selectedRun.allowsProportionalCaretPlacement else {
            return resolveWrappedRunCaret(
                selectedRun,
                parentText: parentText,
                parentSelection: parentSelection,
                paragraphTextBeforeCaret: runTextBeforeCaret,
                fallbackFrame: fallbackFrame,
                siblingLines: siblingLines,
                observedCharWidth: charWidth
            )
        }

        // Measure content edges from the same single-line frames. These reveal the field's real
        // padding without letting a multi-line union frame masquerade as calibrated geometry.
        let cocoaRunFrames = measurableRuns.map {
            AXHelper.cocoaRect(fromAccessibilityRect: $0.frame)
        }
        let runFrame = AXHelper.cocoaRect(fromAccessibilityRect: selectedRun.frame)
        let contentEdges: ObservedContentEdges?
        if let leftX = cocoaRunFrames.map(\.minX).min(),
            let topY = cocoaRunFrames.map(\.maxY).max() {
            // The run's frame and the caret's paragraph let the presentation layer read the caret
            // from the run's own pixels (`PixelCaretLocator`), exactly as for a wrapped union run.
            // The proportional x below is a fraction of the frame by character count, which in a
            // proportional face lands several points off (measured 2026-09-10 in Obsidian's
            // single-line paragraphs: 3 to 3.5pt on a fifty-character line, the ghost's every word
            // that far from the host's); the pixels put the caret at the last glyph's edge. It is
            // marked as one line: its frame is already the caret's line box, so only x is read from
            // the pixels and nothing lays the text out again to find its line.
            contentEdges = ObservedContentEdges(
                leftX: leftX,
                topY: topY,
                isRunMeasured: true,
                linePitch: siblingLines.pitch,
                lineBoxHeight: siblingLines.boxHeight,
                wrappedRun: WrappedRunAnchor(
                    frame: runFrame,
                    paragraphTextBeforeCaret: runTextBeforeCaret,
                    spansOneLine: true
                )
            )
        } else {
            contentEdges = nil
        }

        var caretX = runFrame.minX + placement.fraction * runFrame.width
        // The parent value extends past the matched runs (text published, frames not yet
        // reflowed): extend the estimate by the measured per-character advance instead of parking
        // the caret at the stale trailing edge, which sat a full inserted-word left of the truth
        // and bounced the overlay on the fresh walk. The overlay layout clamps to the usable
        // frame at present time, so a wrap the frames cannot show yet over-extends rightward at
        // worst, and the fresh walk settles it forward-only.
        if placement.trailingGapCharacters > 0, let charWidth, charWidth > 0 {
            caretX += charWidth * CGFloat(placement.trailingGapCharacters)
        }
        return CaretGeometryResult(
            rect: CGRect(x: caretX, y: runFrame.minY, width: Self.caretWidth, height: runFrame.height),
            quality: .derived,
            observedCharWidth: charWidth,
            observedContentEdges: contentEdges,
            sourceDetail: placement.mode.sourceDetail
        )
    }

    /// Resolves an ambiguous multi-line AXStaticText frame without proportional placement.
    ///
    /// Keeping this recovery path separate makes the main child-run resolver describe only run
    /// selection and single-line geometry. It also keeps Claude's exact-character preference and
    /// TextKit fallback as one invariant: both paths must avoid repeating the same deep AX walk.
    private func resolveWrappedRunCaret(
        _ selectedRun: StaticTextRun,
        parentText: String,
        parentSelection: NSRange,
        paragraphTextBeforeCaret: String,
        fallbackFrame: CGRect?,
        siblingLines: (pitch: CGFloat?, boxHeight: CGFloat?) = (nil, nil),
        observedCharWidth: CGFloat? = nil
    ) -> CaretGeometryResult? {
        // Claude's wrapped leaf still exposes the exact previous-character rectangle even though
        // its zero-length caret query fails. The trailing edge is the real caret insertion point.
        if let characterFrame = selectedRun.caretCharacterFrame {
            let cocoaCharacterFrame = AXHelper.validatedCocoaTextRect(
                fromAccessibilityRect: characterFrame,
                anchorFrame: fallbackFrame
            )
            if !cocoaCharacterFrame.isEmpty,
                AXHelper.isRect(cocoaCharacterFrame, nearAnchor: fallbackFrame) {
                let unionFrame = AXHelper.cocoaRect(fromAccessibilityRect: selectedRun.frame)
                return CaretGeometryResult(
                    rect: Self.caretRect(afterCharacterFrame: cocoaCharacterFrame),
                    quality: .derived,
                    observedContentEdges: ObservedContentEdges(
                        leftX: unionFrame.minX,
                        topY: unionFrame.maxY,
                        isRunMeasured: true
                    ),
                    sourceDetail: .wrappedRunCharacterBounds
                )
            }
        }

        guard let fallbackFrame, !fallbackFrame.isEmpty else {
            return nil
        }
        let estimatedX = conservativeEstimatedCaretX(
            in: fallbackFrame,
            text: parentText,
            selection: parentSelection
        )
        // The union frame and the caret's paragraph let the presentation layer lay the paragraph
        // out and find the caret's visual line (see `WrappedRunAnchor`); the rect below is only
        // the whole-field fallback for when that layout is rejected.
        let unionFrame = AXHelper.cocoaRect(fromAccessibilityRect: selectedRun.frame)
        let wrappedRun = WrappedRunAnchor(frame: unionFrame, paragraphTextBeforeCaret: paragraphTextBeforeCaret)
        return CaretGeometryResult(
            rect: CGRect(
                x: min(estimatedX, fallbackFrame.maxX),
                y: fallbackFrame.minY,
                width: Self.caretWidth,
                height: fallbackFrame.height
            ),
            quality: .estimated,
            observedCharWidth: observedCharWidth,
            observedContentEdges: ObservedContentEdges(
                leftX: unionFrame.minX,
                topY: unionFrame.maxY,
                linePitch: siblingLines.pitch,
                lineBoxHeight: siblingLines.boxHeight,
                wrappedRun: wrappedRun
            ),
            sourceDetail: .wrappedRun,
            // The child walk already found the best descendant and proved its frame ambiguous.
            // Repeating a deep BFS would rediscover the same union rect on every poll.
            allowsDeepSearch: false
        )
    }

    /// Where the caret landed among the child text runs.
    ///
    /// Mapping is text-alignment based: each run's text is located inside the parent value, and
    /// the caret offset (a parent-value coordinate) is tested against the matched ranges. The
    /// previous cumulative-length mapping silently assumed the parent value is the run texts
    /// concatenated with nothing in between; Chromium editors separate blocks with newlines the
    /// runs do not contain, so every line break before the caret dragged the mapping one character
    /// deeper — several paragraphs in, the caret landed whole visual lines below its real run.
    ///
    /// Real captured values forced three hardenings beyond plain sequential search:
    ///   - Whitespace variants: hosts mix non-breaking and plain spaces between the parent value
    ///     and run texts, so matching runs on a length-preserving normalized form.
    ///   - Word-boundary anchoring: flattened values can fuse adjacent blocks with no separator at
    ///     all ("i'm"+"hi" → "i'mhi"), so a short run like "hi" must not match inside a fused
    ///     clump it does not belong to. Pass one only accepts boundary-clean matches.
    ///   - Gap fill: runs rejected by the boundary rule (their real occurrence IS fused) are
    ///     re-searched in pass two, constrained between their already-anchored neighbors, where a
    ///     non-boundary match cannot land in the wrong region.
    enum CaretRunMappingMode: Equatable {
        /// Every run anchored inside the parent value.
        case aligned
        /// Some runs could not be anchored and were skipped; the caret mapped against the rest.
        case partiallyAligned
        /// No run could be anchored; fell back to the legacy cumulative-length walk.
        case legacyCumulative

        /// The provenance a caret placed under this mode carries.
        var sourceDetail: CaretSourceDetail {
            switch self {
            case .aligned:
                return .runsAligned
            case .partiallyAligned:
                return .runsPartiallyAligned
            case .legacyCumulative:
                return .runsLegacyCumulative
            }
        }
    }

    /// Whether an AXStaticText frame can safely support proportional caret placement.
    ///
    /// AX does not say whether a static-text frame describes one rendered line or the union of a
    /// wrapped paragraph. We conservatively compare the frame width with the text's one-line width
    /// at a small font derived from the frame height. If the text cannot plausibly fit even under
    /// those forgiving assumptions, the frame is wrapped or clipped and proportional placement is
    /// invalid. False negatives merely keep the existing fallback; false positives would put ghost
    /// text over user content, so the threshold intentionally favors declining ambiguous frames.
    static func canUseProportionalCaretPlacement(text: String, frame: CGRect) -> Bool {
        guard !text.isEmpty, AXHelper.rectHasFiniteComponents(frame), !frame.isEmpty else {
            return false
        }
        guard !text.contains(where: \.isNewline) else {
            return false
        }

        // A single-line AXStaticText frame is close to the rendered line box. Using 75% of its
        // height remains smaller than the likely host font (so the test is conservative) without
        // shrinking so far that a two-line union can pretend all of its text fits on one line.
        let conservativePointSize = min(max(frame.height * 0.75, 8), 72)
        let estimatedSingleLineWidth = (text as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: conservativePointSize)
        ]).width
        let widthTolerance: CGFloat = 1.15
        return estimatedSingleLineWidth <= frame.width * widthTolerance
    }

    /// Converts the measured character immediately before the selection into Cotabby's normalized
    /// caret shape. The trailing edge—not the character origin—is the insertion point: the right
    /// edge for left-to-right text, the left edge for right-to-left text.
    static func caretRect(afterCharacterFrame frame: CGRect, rightToLeft: Bool = false) -> CGRect {
        CGRect(x: rightToLeft ? frame.minX : frame.maxX, y: frame.minY, width: caretWidth, height: frame.height)
    }

    /// The character immediately before `caretLocation` (a UTF-16 offset into `text`), or nil.
    static func character(before caretLocation: Int, in text: String?) -> Character? {
        guard let text, caretLocation > 0 else { return nil }
        let nsText = text as NSString
        guard caretLocation <= nsText.length else { return nil }
        let clusterRange = nsText.rangeOfComposedCharacterSequence(at: caretLocation - 1)
        return nsText.substring(with: clusterRange).first
    }

    /// What the zero-length caret answer needs to be finished (see `zeroLengthCaretResult`).
    private struct ZeroLengthCaretContext {
        let element: AXUIElement
        let caretLocation: Int
        let supportsLineQueries: Bool
        let anchorFrame: CGRect?
        let isAtTextEndAfterNewline: Bool
        /// The host's box as answered, in Accessibility coordinates.
        let hostAnswer: CGRect
        /// Asks characters near the caret how far off that box is.
        let probe: ZeroLengthCaretProbe
        /// Nil for web fields and for geometry-only descendants, which keep the line-query path.
        let verdicts: ZeroLengthCaretVerdictStore?
        let focusChangeSequence: UInt64
    }

    /// Finishes a zero-length caret answer. Its x is trustworthy in every measured host, but its
    /// line differs: TextKit reports the caret one line too high at every position (measured in
    /// TextEdit at line starts, mid-line, and at the end of the document), while Chromium reports a
    /// caret that follows a trailing line break at the end of the previous line.
    ///
    /// A native field whose own characters prove that shift (`shiftedCaretResult`) is settled by
    /// undoing it. That takes the place of the line queries below; applied on top of them it would
    /// put the caret one line low.
    ///
    /// Otherwise, TextKit hosts expose `AXLineForIndex`/`AXRangeForLine`, so the caret's real line box
    /// is read from them: the line containing the caret, or the (still empty) line below it when the caret
    /// sits past that line's trailing break. Hosts without line queries keep the rect as answered,
    /// except the trailing-break-at-end case, which is demoted to `.estimated` so the card shows
    /// rather than an inline ghost on the wrong line.
    private func zeroLengthCaretResult(_ rect: CGRect, context: ZeroLengthCaretContext) -> CaretGeometryResult {
        if let shifted = shiftedCaretResult(context) {
            return shifted
        }
        if context.supportsLineQueries,
           let lineBox = lineBoxForCaret(
               element: context.element,
               caretLocation: context.caretLocation,
               cocoaAnchorFrame: context.anchorFrame
           ) {
            return CaretGeometryResult(
                rect: CGRect(x: rect.minX, y: lineBox.minY, width: rect.width, height: lineBox.height),
                quality: .exact,
                sourceDetail: .zeroLengthWithLine
            )
        }
        if context.isAtTextEndAfterNewline {
            return CaretGeometryResult(rect: rect, quality: .estimated, sourceDetail: .zeroLengthAfterBreak)
        }
        return CaretGeometryResult(rect: rect, quality: .exact, sourceDetail: .zeroLength)
    }

    /// The caret from a zero-length answer that characters near it prove to be a line too high, or nil
    /// when they do not (an honest field, an empty one, tight TextKit 1 lines).
    ///
    /// Always `.exact`: the position is the host's own measurement and its line is proven. That
    /// includes the caret after a trailing line break, which the line queries leave `.estimated` (so
    /// a card) when the host names no line for it, as TextKit 1 does.
    private func shiftedCaretResult(_ context: ZeroLengthCaretContext) -> CaretGeometryResult? {
        guard let corrected = context.verdicts?.correctedCaretBox(
            context.hostAnswer,
            probe: context.probe,
            elementKey: AXHelper.elementIdentity(for: context.element),
            focusChangeSequence: context.focusChangeSequence
        ) else {
            return nil
        }
        let cocoaRect = AXHelper.validatedCocoaTextRect(fromAccessibilityRect: corrected, anchorFrame: context.anchorFrame)
        guard AXHelper.isRect(cocoaRect, nearAnchor: context.anchorFrame) else { return nil }
        return CaretGeometryResult(
            rect: normalizedCaretRect(fromZeroLengthRangeRect: cocoaRect),
            quality: .exact,
            sourceDetail: .zeroLengthShifted
        )
    }

    /// The Cocoa box of the visual line the caret is on, from the host's own line queries. When the
    /// caret sits after the trailing break of the reported line, the caret is on the next (empty)
    /// line, which the host does not enumerate; that box is the reported one moved down by its
    /// own height.
    private func lineBoxForCaret(element: AXUIElement, caretLocation: Int, cocoaAnchorFrame: CGRect?) -> CGRect? {
        let queries = LineGeometryQueries.accessibility(element)
        guard let lineRange = queries.nonEmptyLine(containing: caretLocation)?.range,
              let raw = queries.boundsForRange(lineRange),
              raw.height > 0, AXHelper.rectHasFiniteComponents(raw)
        else {
            return nil
        }
        let lineBox = AXHelper.validatedCocoaTextRect(fromAccessibilityRect: raw, anchorFrame: cocoaAnchorFrame)
        guard AXHelper.isRect(lineBox, nearAnchor: cocoaAnchorFrame) else { return nil }
        let lineText = AXHelper.parameterizedStringValue(
            for: kAXStringForRangeParameterizedAttribute as CFString,
            range: lineRange,
            on: element
        ) ?? ""
        let caretPastTrailingBreak = caretLocation >= lineRange.location + lineRange.length
            && (lineText.last?.isNewline ?? false)
        return caretPastTrailingBreak ? lineBox.offsetBy(dx: 0, dy: -lineBox.height) : lineBox
    }

    struct CaretRunPlacement: Equatable {
        let runIndex: Int
        /// Position inside the run: 0 is the leading edge, 1 the trailing edge.
        let fraction: CGFloat
        let mode: CaretRunMappingMode
        /// Characters the caret sits past the run's trailing edge when the parent value has grown
        /// beyond the matched runs: the signature of text the host has published but whose run
        /// frames have not reflowed yet (Cotabby's own just-accepted insert, or fast typing at
        /// the document end against throttled frames). Callers extend the X estimate by this many
        /// measured character widths instead of parking the caret at the stale trailing edge,
        /// which sat a full word left of the truth. Zero when the caret lies inside a run, the
        /// gap spans a line break (extrapolating across one would be wrong), or the gap is too
        /// large to extrapolate credibly.
        let trailingGapCharacters: Int

        init(
            runIndex: Int,
            fraction: CGFloat,
            mode: CaretRunMappingMode,
            trailingGapCharacters: Int = 0
        ) {
            self.runIndex = runIndex
            self.fraction = fraction
            self.mode = mode
            self.trailingGapCharacters = trailingGapCharacters
        }
    }

    /// Beyond this many characters of unmatched trailing text, per-character extrapolation stops
    /// being credible (a large paste reflows everything anyway); the placement falls back to the
    /// trailing-edge snap and lets the next fresh walk correct it.
    private static let maximumExtrapolatedGapCharacters = 64

    /// The caret's run placement plus where that run begins in the parent value, as a UTF-16
    /// offset (valid in the original string, since matching normalizes one unit for one). The
    /// offset is nil when the run was not anchored: the legacy cumulative walk matches no text.
    /// Internal (not private) so the mapping math is unit-testable without live AX elements.
    static func caretRunPlacementWithStart(
        runTexts: [String],
        parentText: String,
        caretOffset: Int
    ) -> (placement: CaretRunPlacement, runStartOffset: Int?)? {
        guard !runTexts.isEmpty else {
            return nil
        }
        let parent = normalizedForMatching(parentText) as NSString
        let normalizedRuns = runTexts.map(normalizedForMatching)
        let caret = min(max(caretOffset, 0), parent.length)

        let anchored = anchoredRunRanges(normalizedRuns: normalizedRuns, parent: parent)
        guard !anchored.isEmpty else {
            return (legacyCumulativePlacement(runTexts: runTexts, caretOffset: caret), nil)
        }
        let mode: CaretRunMappingMode = anchored.count == runTexts.count
            ? .aligned
            : .partiallyAligned
        let result = placementAmongAnchors(anchored, caret: caret, mode: mode, parent: parent)
        return (result.placement, result.runStartOffset)
    }

    /// The caret's run text up to the caret: the parent value from where the run was anchored.
    /// A paragraph cannot be found by line breaks in every host: CodeMirror's value (Obsidian)
    /// runs its paragraphs together with nothing between them, so the text after the last line
    /// break was every paragraph before the caret, and laying that out in one run's frame put the
    /// caret eight to fourteen lines away, off screen (measured 2026-09-10). Falls back to the text
    /// after the last line break when the run was not anchored, and never reaches back across one.
    static func runTextBeforeCaret(in parentText: String, runStartOffset: Int?, caretOffset: Int) -> String {
        let parent = parentText as NSString
        let caret = min(max(caretOffset, 0), parent.length)
        guard let runStartOffset, runStartOffset >= 0 else {
            return paragraphTextBeforeCaret(in: parentText, caretOffset: caret)
        }
        guard runStartOffset < caret else { return "" }
        let runText = parent.substring(with: NSRange(location: runStartOffset, length: caret - runStartOffset))
        return paragraphTextBeforeCaret(in: runText, caretOffset: (runText as NSString).length)
    }

    /// Anchors each run's text inside the parent value. Pass one accepts only boundary-clean
    /// matches, in order. Pass two retries the rejected runs with a plain search, but only inside
    /// the window between their nearest anchored neighbors, where a fused match cannot land in the
    /// wrong region. Returns the anchored (runIndex, range) pairs in document order.
    private static func anchoredRunRanges(
        normalizedRuns: [String],
        parent: NSString
    ) -> [(runIndex: Int, range: NSRange)] {
        var matchedRanges = [NSRange?](repeating: nil, count: normalizedRuns.count)

        // A run that is only whitespace (CodeMirror puts a single-space spacer run at the start of
        // every line) matches at any space in the parent, so anchoring it there pushes every run
        // after it past its real location; such runs contribute no position and are never anchored.
        var searchLocation = 0
        for (index, text) in normalizedRuns.enumerated() where !isWhitespaceOnly(text) {
            let found = boundaryCleanRange(of: text as NSString, in: parent, from: searchLocation)
            if found.location != NSNotFound {
                matchedRanges[index] = found
                searchLocation = found.location + found.length
            }
        }

        var lowerBound = 0
        for (index, text) in normalizedRuns.enumerated() {
            if let matched = matchedRanges[index] {
                lowerBound = matched.location + matched.length
                continue
            }
            let upperBound = matchedRanges[(index + 1)...]
                .compactMap { $0 }
                .first?.location ?? parent.length
            guard !isWhitespaceOnly(text), upperBound > lowerBound else {
                continue
            }
            let window = NSRange(location: lowerBound, length: upperBound - lowerBound)
            let found = parent.range(of: text, options: [], range: window)
            if found.location != NSNotFound {
                matchedRanges[index] = found
                lowerBound = found.location + found.length
            }
        }

        return matchedRanges.enumerated().compactMap { index, range in
            range.map { (index, $0) }
        }
    }

    /// Maps the caret offset onto the anchored runs: inside a range is proportional, inside a
    /// separator gap snaps to the nearest rendered edge (a line break or a blank line the runs
    /// cannot represent — either choice is at most one line from the truth, which text alone
    /// cannot resolve), and beyond every anchor lands on the last run's trailing edge, extended
    /// by the unmatched trailing characters when they are extrapolable (see
    /// `CaretRunPlacement.trailingGapCharacters`).
    private static func placementAmongAnchors(
        _ anchored: [(runIndex: Int, range: NSRange)],
        caret: Int,
        mode: CaretRunMappingMode,
        parent: NSString
    ) -> (placement: CaretRunPlacement, runStartOffset: Int) {
        for (position, entry) in anchored.enumerated() {
            if caret < entry.range.location {
                if position > 0 {
                    let previous = anchored[position - 1]
                    let previousEnd = previous.range.location + previous.range.length
                    if caret - previousEnd <= entry.range.location - caret {
                        let placement = CaretRunPlacement(
                            runIndex: previous.runIndex,
                            fraction: 1,
                            mode: mode,
                            trailingGapCharacters: extrapolableGapCharacters(
                                from: previousEnd, to: caret, in: parent
                            )
                        )
                        return (placement, previous.range.location)
                    }
                }
                return (CaretRunPlacement(runIndex: entry.runIndex, fraction: 0, mode: mode), entry.range.location)
            }
            if caret <= entry.range.location + entry.range.length {
                let fraction = entry.range.length > 0
                    ? CGFloat(caret - entry.range.location) / CGFloat(entry.range.length)
                    : 1
                return (CaretRunPlacement(runIndex: entry.runIndex, fraction: fraction, mode: mode), entry.range.location)
            }
        }

        let last = anchored[anchored.count - 1]
        let placement = CaretRunPlacement(
            runIndex: last.runIndex,
            fraction: 1,
            mode: mode,
            trailingGapCharacters: extrapolableGapCharacters(
                from: last.range.location + last.range.length, to: caret, in: parent
            )
        )
        return (placement, last.range.location)
    }

    private static func isWhitespaceOnly(_ text: String) -> Bool {
        text.allSatisfy(\.isWhitespace)
    }

    /// The distances between two single-line runs' tops that can be one line's pitch, as multiples
    /// of the runs' line box. Only single-line runs are seen here, so two of them can be lines apart
    /// with a wrapped paragraph between: in an Obsidian note whose only one-line paragraphs were the
    /// second and fourth, the pitch came out 72pt for 20pt boxes on 24pt lines (measured 2026-09-11,
    /// 163 presentations), was remembered for the host, and would have stepped a wrapped ghost's next
    /// row three lines down. A pitch below the box would overlap the lines.
    static let plausibleRunPitchRange: ClosedRange<CGFloat> = 0.95...2.2

    /// The host's line pitch and line box from the single-line runs: the median distance between
    /// consecutive distinct run tops that can be a pitch (see `plausibleRunPitchRange`), and the
    /// median run height. Nil until two adjacent lines were seen.
    static func lineGeometry(
        fromSingleLineRuns runs: [StaticTextRun]
    ) -> (pitch: CGFloat?, boxHeight: CGFloat?) {
        let frames = runs.filter(\.allowsProportionalCaretPlacement).map { AXHelper.cocoaRect(fromAccessibilityRect: $0.frame) }
        guard !frames.isEmpty else { return (nil, nil) }
        let heights = frames.map(\.height).sorted()
        let boxHeight = heights[heights.count / 2]
        var tops = Array(Set(frames.map { ($0.maxY * 2).rounded() / 2 })).sorted(by: >)
        tops = tops.filter { $0.isFinite }
        let plausible = (boxHeight * plausibleRunPitchRange.lowerBound)...(boxHeight * plausibleRunPitchRange.upperBound)
        var deltas: [CGFloat] = []
        for (upper, lower) in zip(tops, tops.dropFirst()) {
            let delta = upper - lower
            if delta >= 6, delta <= 120, plausible.contains(delta) {
                deltas.append(delta)
            }
        }
        guard !deltas.isEmpty else { return (nil, boxHeight) }
        deltas.sort()
        return (deltas[deltas.count / 2], boxHeight)
    }

    /// The caret's paragraph (parent text between line breaks) up to the caret, in the live parent
    /// value's coordinates.
    static func paragraphTextBeforeCaret(in parentText: String, caretOffset: Int) -> String {
        let parent = parentText as NSString
        let caret = min(max(caretOffset, 0), parent.length)
        let before = parent.substring(to: caret)
        let start = before.rangeOfCharacter(from: .newlines, options: .backwards)
        guard let start, let index = start.upperBound.samePosition(in: before) else { return before }
        return String(before[index...])
    }

    /// The number of characters between a run's trailing edge and the caret when extending the
    /// caret estimate by that many measured character widths is credible: a short, same-line gap.
    /// A gap containing a line break renders on another line entirely (the snap is closer to the
    /// truth there), and a huge gap means a reflow-everything edit no linear extension can model.
    private static func extrapolableGapCharacters(from runEnd: Int, to caret: Int, in parent: NSString) -> Int {
        let gap = caret - runEnd
        guard gap > 0, gap <= maximumExtrapolatedGapCharacters else {
            return 0
        }
        let gapText = parent.substring(with: NSRange(location: runEnd, length: gap))
        guard !gapText.contains(where: \.isNewline) else {
            return 0
        }
        return gap
    }

    /// Maps non-breaking space variants to a plain space so matching survives hosts that mix the
    /// two between the parent value and run texts. Every replacement is a single UTF-16 unit for a
    /// single UTF-16 unit, so matched ranges stay valid coordinates in the original string.
    private static func normalizedForMatching(_ text: String) -> String {
        String(text.map { character in
            character == "\u{00A0}" || character == "\u{2007}" || character == "\u{202F}"
                ? " "
                : character
        })
    }

    /// First occurrence of `needle` at or after `location` whose edges look like real token
    /// boundaries. A match is boundary-clean on a side when either the needle's edge character or
    /// the adjacent parent character is not alphanumeric — i.e. we only reject matches that would
    /// split a longer alphanumeric clump, the signature of flattened block boundaries.
    private static func boundaryCleanRange(
        of needle: NSString,
        in haystack: NSString,
        from location: Int
    ) -> NSRange {
        var searchStart = location
        while searchStart < haystack.length {
            let remaining = NSRange(location: searchStart, length: haystack.length - searchStart)
            let found = haystack.range(of: needle as String, options: [], range: remaining)
            guard found.location != NSNotFound else {
                return found
            }
            let cleanBefore = found.location == 0
                || !isAlphanumeric(haystack.character(at: found.location - 1))
                || !isAlphanumeric(needle.character(at: 0))
            let endIndex = found.location + found.length
            let cleanAfter = endIndex >= haystack.length
                || !isAlphanumeric(haystack.character(at: endIndex))
                || !isAlphanumeric(needle.character(at: needle.length - 1))
            if cleanBefore && cleanAfter {
                return found
            }
            searchStart = found.location + 1
        }
        return NSRange(location: NSNotFound, length: 0)
    }

    /// UTF-16 unit classification for the boundary rule. Surrogate halves (emoji, rare CJK) are
    /// treated as alphanumeric so a match never anchors mid-character.
    private static func isAlphanumeric(_ unit: unichar) -> Bool {
        guard let scalar = UnicodeScalar(unit) else {
            return true
        }
        return CharacterSet.alphanumerics.contains(scalar)
    }

    private static func legacyCumulativePlacement(
        runTexts: [String],
        caretOffset: Int
    ) -> CaretRunPlacement {
        var cumulative = 0
        for (index, text) in runTexts.enumerated() {
            let length = (text as NSString).length
            if caretOffset <= cumulative + length {
                let local = caretOffset - cumulative
                let fraction = length > 0 ? CGFloat(local) / CGFloat(length) : 1
                return CaretRunPlacement(runIndex: index, fraction: fraction, mode: .legacyCumulative)
            }
            cumulative += length
        }
        return CaretRunPlacement(runIndex: runTexts.count - 1, fraction: 1, mode: .legacyCumulative)
    }

    /// Chromium-based editors sometimes nest text runs under intermediary wrappers (`AXGroup`,
    /// anonymous containers, etc.). Walking only one child level misses those runs and forces
    /// Branch 3 (`AXFrame`) fallback. We scan descendants in pre-order so cumulative text length
    /// still tracks visual reading order in most editor trees.
    private func collectStaticTextRuns(
        from root: AXUIElement
    ) -> [StaticTextRun] {
        let maxDepth = 8
        let maxNodes = 300
        var visitedNodes = 0
        var seen = Set<String>()
        var runs: [StaticTextRun] = []

        func walk(_ element: AXUIElement, depth: Int) {
            guard depth <= maxDepth, visitedNodes < maxNodes else {
                return
            }

            let identity = AXHelper.elementIdentity(for: element)
            guard seen.insert(identity).inserted else {
                return
            }

            visitedNodes += 1

            let role = AXHelper.stringValue(for: kAXRoleAttribute as CFString, on: element)
            if role == kAXStaticTextRole as String,
                let text = AXHelper.stringValue(for: kAXValueAttribute as CFString, on: element),
                !text.isEmpty,
                let frame = AXHelper.rectValue(for: "AXFrame" as CFString, on: element),
                !frame.isEmpty {
                let allowsProportionalCaretPlacement = Self.canUseProportionalCaretPlacement(
                    text: text,
                    frame: frame
                )
                var caretCharacterFrame: CGRect?
                // Pay the extra parameterized AX query only for an ambiguous wrapped frame that
                // also carries the active zero-length selection. Ordinary Gmail-style line runs
                // keep the existing walk cost.
                if !allowsProportionalCaretPlacement,
                    let selection = AXHelper.rangeValue(
                        for: kAXSelectedTextRangeAttribute as CFString,
                        on: element
                    ),
                    selection.length == 0,
                    selection.location > 0,
                    selection.location <= (text as NSString).length,
                    AXHelper.parameterizedAttributeNames(on: element).contains(
                        kAXBoundsForRangeParameterizedAttribute as String
                    ) {
                    caretCharacterFrame = AXHelper.parameterizedRectValue(
                        for: kAXBoundsForRangeParameterizedAttribute as CFString,
                        range: NSRange(location: selection.location - 1, length: 1),
                        on: element
                    )
                }
                runs.append(
                    StaticTextRun(
                        text: text,
                        frame: frame,
                        caretCharacterFrame: caretCharacterFrame,
                        allowsProportionalCaretPlacement: allowsProportionalCaretPlacement
                    )
                )
            }

            guard depth < maxDepth else {
                return
            }

            for child in AXHelper.childElements(of: element) {
                walk(child, depth: depth + 1)
            }
        }

        for child in AXHelper.childElements(of: root) {
            walk(child, depth: 1)
        }

        return runs
    }

    /// Some browser-based editors return a full line fragment for a zero-length range instead of
    /// a narrow caret box. Collapse those wide rects back down to a caret-like anchor.
    private func normalizedCaretRect(fromZeroLengthRangeRect rect: CGRect) -> CGRect {
        guard !rect.isEmpty else {
            return rect
        }

        return CGRect(x: rect.minX, y: rect.minY, width: Self.caretWidth, height: rect.height)
    }
}
