import AppKit
import CoreGraphics
import Foundation

/// Pure layout math for the mirror-overlay rendering mode.
///
/// Mirror mode is reached when the host's caret geometry is not precise enough for inline text.
/// The card can still use the caret's vertical line box: estimated single-line fallbacks deliberately
/// center that box inside the field chrome, while multiline/full-frame fallbacks keep its bottom edge
/// aligned with the field. This lets the popup follow the visible text without claiming enough
/// precision to draw glyphs inline.
///
/// Layout decisions live here as a pure value type so `OverlayController` can stay focused on
/// AppKit window plumbing and the rules below stay easy to test without spinning up SwiftUI.
struct MirrorOverlayLayout: Equatable {
    /// Final panel frame in screen coordinates. The caller passes this directly to `NSPanel.setFrame`.
    let panelFrame: CGRect

    /// Fixed font size for the suggestion text. Mirror mode deliberately ignores the caret-derived
    /// font sizing used by inline ghost text. The whole reason we are in mirror mode is that the
    /// caret rect (and therefore its height) is untrustworthy, so deriving font size from it would
    /// just propagate the same unreliable signal into the UI.
    let fontSize: CGFloat

    /// The suggestion to render. Whitespace collapsed for single-line display.
    let suggestionText: String

    /// The leading run of `suggestionText` that the next accept-word keypress will insert, so the
    /// card can highlight it as the word being completed. Always a prefix of `suggestionText` (empty
    /// when there is nothing to highlight) so the renderer can split safely on its length.
    let highlightedPrefix: String

    /// Reading direction of the host text. `MirrorOverlayView` flips its layout direction from it,
    /// so the keycap lands on the leading side of the suggestion the way an RTL reader expects.
    let isRightToLeft: Bool

    /// The user's bold/italic suggestion style (Settings → Appearance). Carried here, rather than
    /// passed to the view separately, because the card's width is measured in the styled face: a
    /// bold suggestion measured as regular would be cut short by the trailing ellipsis.
    let isBold: Bool
    let isItalic: Bool

    /// What the card sits beneath: the caret's line, or the whole field when that line cannot be
    /// trusted. Kept, with the screen, so `panelFrame(clearOf:)` can move the card later without
    /// covering the text it was placed against. Only the setters are private, and both have a default:
    /// a private stored property would make the memberwise initializer private too, and the Look
    /// settings page uses that to draw an example card that is never placed on a screen.
    private(set) var anchorFrame: CGRect = .zero
    private(set) var visibleFrame: CGRect = .zero

    private enum Metrics {
        /// Fixed font size for the suggestion in the card. Sized for legibility at typical viewing
        /// distance, not to match the host editor (mirror is explicitly a preview, not a forgery).
        static let fontSize: CGFloat = 13
        /// Tight visual gap between the bottom of the input field (or caret rect) and the top of
        /// the card. The card already has a distinct backdrop, so it does not need a full text-row
        /// buffer to read as separate UI.
        static let anchorGap: CGFloat = 1

        /// Internal padding inside the card around the text + keycap row. Must stay in lockstep with
        /// the `.padding` on `MirrorOverlayView`, since the card fills this computed panel frame.
        static let horizontalPadding: CGFloat = 10
        static let verticalPadding: CGFloat = 4

        /// Estimated keycap pill width (matches GhostKeycap's roughly 28pt label + spacing). Used to
        /// reserve room for the acceptance hint when computing card width.
        static let keycapReservation: CGFloat = 36

        /// Width budget cap. The card hugs short suggestions instead of imposing a minimum text
        /// width, while long completions clamp to a comfortable reading width and SwiftUI supplies
        /// the trailing ellipsis.
        static let maxCardWidth: CGFloat = 520

        /// Distance the card must keep from screen edges so it never clips against the menu bar or
        /// dock. The visibleFrame already excludes those, but a small inset still looks more
        /// intentional than touching the edge.
        static let screenMargin: CGFloat = 12
    }

    /// Computes the layout for one presentation.
    ///
    /// The caret line is the preferred vertical anchor. AXFrame-only multiline and degenerate
    /// fallbacks share the field's bottom edge, so they naturally retain the conservative field
    /// anchor. `visibleFrame` is the target screen's visible region and keeps the card on-screen.
    static func make(
        suggestion: String,
        geometry: SuggestionOverlayGeometry,
        visibleFrame: CGRect,
        showsAcceptanceHint: Bool,
        autoAcceptTrailingPunctuation: Bool = true,
        sizeMultiplier: CGFloat = 1,
        hostFontSize: CGFloat? = nil,
        smallestFontSize: CGFloat = 0,
        largestFontSize: CGFloat = 0,
        isBold: Bool = false,
        isItalic: Bool = false,
        reason: CompletionRenderMode.MirrorReason
    ) -> MirrorOverlayLayout {
        let normalizedSuggestion = normalizedDisplayText(suggestion)
        let highlightedPrefix = highlightedAcceptancePrefix(
            in: normalizedSuggestion,
            autoAcceptTrailingPunctuation: autoAcceptTrailingPunctuation
        )
        // Mirror mode's font is fixed (the caret height is untrustworthy here), but the user's
        // "Ghost Text Size" knob still scales it so suggestions stay one consistent size across both
        // display modes. The user's smallest and largest sizes hold here as they do inline, over the
        // shared legibility floor; the keycap pill keeps its own fixed size, so its width reservation
        // below is intentionally left unscaled.
        // With Match Original Text Size on, the host's reported size replaces the fixed one (the
        // caret height is what is untrustworthy here, not a size the host states outright).
        let baseFontSize = hostFontSize.flatMap { $0 > 0 && $0.isFinite ? $0 : nil } ?? Metrics.fontSize
        let scaledFontSize = GhostFontSizeLimits.clamped(
            baseFontSize * sizeMultiplier, floor: smallestFontSize, ceiling: largestFontSize
        )
        let measuredTextWidth = measuredWidth(
            of: normalizedSuggestion, highlightedPrefix: highlightedPrefix,
            fontSize: scaledFontSize, isBold: isBold, isItalic: isItalic
        )
        let keycapReservation = showsAcceptanceHint ? Metrics.keycapReservation : 0

        // Reserve the keycap on top of the measured text width so the panel follows the actual
        // suggestion rather than carrying empty space from an arbitrary minimum card width.
        let textBudget = max(0, Metrics.maxCardWidth - keycapReservation)
        let textContentWidth = min(textBudget, measuredTextWidth)
        let contentWidth = textContentWidth + keycapReservation
        let cardWidth = contentWidth + (Metrics.horizontalPadding * 2)
        let cardHeight = ceil(scaledFontSize * 1.6) + (Metrics.verticalPadding * 2)

        // An uncalibrated line is the one anchor no reason may trust: the popup reason only says why
        // the card is up ("Always Popup" shows it for a layout-estimated caret too), not how good
        // the caret is. Below the field the card cannot cover the text the guessed line may sit on.
        let fieldToStayOutsideOf = uncalibratedEstimateField(geometry: geometry, reason: reason)
        let anchorTopY = fieldToStayOutsideOf.map { $0.minY - Metrics.anchorGap }
            ?? computeAnchorTopY(geometry: geometry)
        var originX = computeAnchorOriginX(geometry: geometry, cardWidth: cardWidth)
        // Card sits BELOW the field/caret. AppKit screen coordinates are bottom-up, so subtracting
        // the card height from the anchor's bottom edge places the card just under the anchor line.
        var originY = anchorTopY - cardHeight

        // Clamp to the visible frame so the card never disappears off-screen for hosts near edges.
        let minX = visibleFrame.minX + Metrics.screenMargin
        let maxX = visibleFrame.maxX - Metrics.screenMargin - cardWidth
        if maxX >= minX {
            originX = min(max(originX, minX), maxX)
        } else {
            originX = minX
        }

        let minY = visibleFrame.minY + Metrics.screenMargin
        let maxY = visibleFrame.maxY - Metrics.screenMargin - cardHeight
        if maxY < minY {
            originY = minY
        } else if let field = fieldToStayOutsideOf {
            originY = originYOutside(field: field, cardHeight: cardHeight, minY: minY, maxY: maxY)
        } else {
            originY = min(max(originY, minY), maxY)
        }

        let panelFrame = CGRect(
            x: originX,
            y: originY,
            width: cardWidth,
            height: cardHeight
        ).integral

        return MirrorOverlayLayout(
            panelFrame: panelFrame,
            fontSize: scaledFontSize,
            suggestionText: normalizedSuggestion,
            highlightedPrefix: highlightedPrefix,
            isRightToLeft: geometry.isRightToLeft,
            isBold: isBold,
            isItalic: isItalic,
            anchorFrame: fieldToStayOutsideOf ?? anchorRect(for: geometry),
            visibleFrame: visibleFrame
        )
    }

    /// Where the card goes while an input method has windows on screen (AppKit coordinates).
    ///
    /// An input method opens its candidate list right under the line being composed, which is this
    /// card's own spot, and above the line when the screen ends below it. Most native fields never
    /// show both, because the card is held back while text is marked (`HostMarkedTextPolicy`). Word
    /// and Electron apps such as Feishu publish no marked range, so there the card has to give way.
    ///
    /// It moves only when a window is really in its spot, so a card nothing covers stays exactly
    /// where `make` put it. The other side of the anchor comes first, as the nearest free place that
    /// still reads as belonging to the line; next to the list itself comes after that, for a caret
    /// at the top of the screen or a list that opened above. Those spots are tried nearest first,
    /// because an input method can also own a toolbar far from the caret. No spot may be more than
    /// half the screen away (the far side of a document-tall field): a card that jumps that far is
    /// lost to the reader. If nothing fits, the card stays put: partly covered is what it would have
    /// been anyway, and off screen is worse.
    func panelFrame(clearOf inputMethodWindows: [CGRect]) -> CGRect {
        guard inputMethodWindows.contains(where: panelFrame.intersects) else { return panelFrame }

        // Whole points, rounded away from what each spot must clear, like the `.integral` frame.
        let aboveAnchor = (anchorFrame.maxY + Metrics.anchorGap).rounded(.up)
        let belowWindows = inputMethodWindows.map { ($0.minY - Metrics.anchorGap - panelFrame.height).rounded(.down) }
        let aboveWindows = inputMethodWindows.map { ($0.maxY + Metrics.anchorGap).rounded(.up) }

        let besideWindows = (belowWindows + aboveWindows).sorted {
            abs($0 - panelFrame.minY) < abs($1 - panelFrame.minY)
        }

        return ([aboveAnchor] + besideWindows)
            .map { CGRect(x: panelFrame.minX, y: $0, width: panelFrame.width, height: panelFrame.height) }
            .first { spot in
                // Compared by height alone: the anchor may be a caret two points wide, but the text
                // to keep clear of runs along its whole line.
                let clearsAnchor = spot.minY >= anchorFrame.maxY || spot.maxY <= anchorFrame.minY
                return clearsAnchor
                    && abs(spot.minY - panelFrame.minY) <= visibleFrame.height / 2
                    && spot.minY >= visibleFrame.minY + Metrics.screenMargin
                    && spot.maxY <= visibleFrame.maxY - Metrics.screenMargin
                    && !inputMethodWindows.contains(where: spot.intersects)
            } ?? panelFrame
    }

    /// The Y coordinate the card sits *under*. In AppKit's bottom-up coordinate system this is the
    /// bottom edge of the anchor minus the gap.
    ///
    /// The anchor is the caret's line whatever put the card up. Where the caret is trustworthy (the
    /// user pinned the card, or the caret is mid-line) the card tracks the cursor like the inline
    /// ghost does, instead of floating below the whole field. Where it is an estimate, its line box
    /// is still the best anchor: `AXTextGeometryResolver.estimatedCaretRect` centers a single-line
    /// field's box in the field chrome, which keeps an omnibox card from dropping a text row too
    /// low, and gives multiline or full-frame fallbacks a box whose bottom is the field's own, so
    /// they keep the conservative field-bottom placement. The caret rect already describes the full
    /// line box, so no further line-height offset is added. An uncalibrated estimate never reaches
    /// here: `uncalibratedEstimateField` anchors it under the field instead.
    private static func computeAnchorTopY(geometry: SuggestionOverlayGeometry) -> CGFloat {
        anchorRect(for: geometry).minY - Metrics.anchorGap
    }

    /// The caret's line when it has one (see `CGRect.describesCaretLine`), else the field, else the
    /// caret rect as published: with no field frame either, it is the only position there is.
    private static func anchorRect(for geometry: SuggestionOverlayGeometry) -> CGRect {
        if geometry.caretRect.describesCaretLine {
            return geometry.caretRect
        }
        if let inputFrame = geometry.inputFrameRect?.standardized, !inputFrame.isEmpty {
            return inputFrame
        }
        return geometry.caretRect
    }

    /// The field the card must stay outside of, when the caret is a layout estimate whose line Y
    /// was never measured. That Y is the estimator's default inset, and the host's real line can
    /// sit below it: a Claude desktop textarea with 20pt of padding drew its text 12pt under the
    /// guess, and a card under the guess covered that text. Outside the field the card cannot
    /// cover any of it, and it keeps the caret's x.
    ///
    /// Gated on the caret being a layout estimate (the quality, or the reason that reports it)
    /// rather than on the reason alone, because `.alwaysMirror` reports `.userPreference` whatever
    /// the caret quality. Trusted carets measured their own line and
    /// never qualify. Nil without a usable field frame: then the caret line is the only anchor.
    private static func uncalibratedEstimateField(
        geometry: SuggestionOverlayGeometry,
        reason: CompletionRenderMode.MirrorReason
    ) -> CGRect? {
        guard geometry.isCaretLineVerticallyUncalibrated,
              geometry.caretQuality == .layoutEstimated || reason == .caretLayoutEstimated,
              let inputFrame = geometry.inputFrameRect?.standardized, !inputFrame.isEmpty else {
            return nil
        }
        return inputFrame
    }

    /// Clamps the card onto the screen without moving it back over `field`. The plain clamp would
    /// lift a below-the-field card into a field that ends near the screen's bottom, right over the
    /// text it was moved off, so the card goes above the field when below does not fit. When
    /// neither side fits (a field nearly as tall as the screen), some overlap is unavoidable, and
    /// the card is pinned to the side that covers less of the field; below wins a tie, matching
    /// where the card sits whenever it fits.
    private static func originYOutside(
        field: CGRect,
        cardHeight: CGFloat,
        minY: CGFloat,
        maxY: CGFloat
    ) -> CGFloat {
        let below = field.minY - Metrics.anchorGap - cardHeight
        if below >= minY {
            return min(below, maxY)
        }
        let above = field.maxY + Metrics.anchorGap
        if above <= maxY {
            return max(above, minY)
        }
        let overlapPinnedBelow = (minY + cardHeight) - field.minY
        let overlapPinnedAbove = field.maxY - maxY
        return overlapPinnedBelow <= overlapPinnedAbove ? minY : maxY
    }

    /// Places the card so the suggestion's first letter sits under the insertion point, the card
    /// padding reaching back past it: the suggestion reads as continuing from the caret, one line
    /// down. The insertion point is the caret rect's leading edge (`minX`), the convention the inline
    /// ghost's pen follows; a 2pt caret box's trailing edge put the text two points late, and the
    /// padding ten more. For RTL text the suggestion's first letter is its rightmost, so the card's
    /// text ends at the caret instead. A caret with no line falls back to centering the card
    /// beneath the field.
    private static func computeAnchorOriginX(
        geometry: SuggestionOverlayGeometry,
        cardWidth: CGFloat
    ) -> CGFloat {
        if !geometry.caretRect.describesCaretLine,
           let inputFrame = geometry.inputFrameRect?.standardized, !inputFrame.isEmpty {
            return inputFrame.midX - (cardWidth / 2)
        }
        return geometry.isRightToLeft
            ? geometry.caretRect.minX + Metrics.horizontalPadding - cardWidth
            : geometry.caretRect.minX - Metrics.horizontalPadding
    }

    /// The leading run of `suggestionText` the accept-word key will insert next, reused from the real
    /// acceptance chunker (`SuggestionSessionReconciler.nextAcceptanceChunk`) so the highlight matches
    /// exactly what one Tab takes, including the trailing-punctuation policy. Guarded to be a prefix of
    /// `suggestionText` so the renderer's split-by-length is always safe; returns "" otherwise.
    static func highlightedAcceptancePrefix(
        in suggestionText: String,
        autoAcceptTrailingPunctuation: Bool
    ) -> String {
        let chunk = SuggestionSessionReconciler.nextAcceptanceChunk(
            from: suggestionText,
            autoAcceptTrailingPunctuation: autoAcceptTrailingPunctuation
        )
        return suggestionText.hasPrefix(chunk) ? chunk : ""
    }

    /// Collapses internal whitespace and trims edges so the card never renders a multi-line block.
    /// Mirror mode is single-line by design — the inline ghost is what handles multi-line wrapping.
    private static func normalizedDisplayText(_ text: String) -> String {
        let collapsed = text
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return collapsed
    }

    /// Width of the card's text drawn the way `MirrorOverlayView` draws it: the system face with the
    /// user's bold and italic, and the highlighted next-accept prefix a weight heavier (semibold, or
    /// heavy when the suggestion is bold). Measuring the prefix at the base weight under-reserved the
    /// card and truncated the end of the suggestion near its width limit.
    static func measuredWidth(
        of text: String, highlightedPrefix: String, fontSize: CGFloat, isBold: Bool, isItalic: Bool
    ) -> CGFloat {
        let base = GhostFontStyler.styled(NSFont.systemFont(ofSize: fontSize), bold: isBold, italic: isItalic)
        let highlight = GhostFontStyler.styled(
            NSFont.systemFont(ofSize: fontSize, weight: isBold ? .heavy : .semibold), bold: false, italic: isItalic
        )
        let measured = NSMutableAttributedString(string: text, attributes: [.font: base])
        if !highlightedPrefix.isEmpty, text.hasPrefix(highlightedPrefix) {
            measured.addAttribute(
                .font, value: highlight, range: NSRange(location: 0, length: (highlightedPrefix as NSString).length)
            )
        }
        return measured.size().width
    }
}
