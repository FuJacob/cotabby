import CoreGraphics
import XCTest
@testable import Cotabby

/// Locks in the positioning, sizing, clamping, and fallback rules for the mirror-overlay card. The
/// layout is pure value math (no AppKit windows), so these tests run fast and isolate regressions to
/// a single helper.
///
/// Recurring numbers: at the default 13pt font the card is `ceil(13 * 1.6) + 2 * 4` = 29pt tall,
/// the anchor gap is 1pt, and the screen margin is 12pt. The final frame is `.integral`, so origins
/// computed from integer carets stay exact.
final class MirrorOverlayLayoutTests: XCTestCase {

    private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)

    private static let allReasons: [CompletionRenderMode.MirrorReason] = [
        .caretGeometryEstimated, .caretLayoutEstimated, .userPreference, .caretMidLine
    ]

    private func makeLayout(
        _ suggestion: String = "hello",
        caret: CGRect = CGRect(x: 720, y: 500, width: 2, height: 18),
        inputFrame: CGRect? = CGRect(x: 400, y: 400, width: 640, height: 200),
        isRightToLeft: Bool = false,
        visibleFrame: CGRect? = nil,
        showsHint: Bool = true,
        autoAcceptTrailingPunctuation: Bool = true,
        sizeMultiplier: CGFloat = 1,
        hostFontSize: CGFloat? = nil,
        smallestFontSize: CGFloat = 0,
        largestFontSize: CGFloat = 0,
        caretQuality: CaretGeometryQuality = .exact,
        isCaretLineVerticallyUncalibrated: Bool = false,
        reason: CompletionRenderMode.MirrorReason = .userPreference
    ) -> MirrorOverlayLayout {
        MirrorOverlayLayout.make(
            suggestion: suggestion,
            geometry: CotabbyTestFixtures.overlayGeometry(
                caretRect: caret,
                inputFrameRect: inputFrame,
                caretQuality: caretQuality,
                isRightToLeft: isRightToLeft,
                isCaretLineVerticallyUncalibrated: isCaretLineVerticallyUncalibrated
            ),
            visibleFrame: visibleFrame ?? screen,
            showsAcceptanceHint: showsHint,
            autoAcceptTrailingPunctuation: autoAcceptTrailingPunctuation,
            sizeMultiplier: sizeMultiplier,
            hostFontSize: hostFontSize,
            smallestFontSize: smallestFontSize,
            largestFontSize: largestFontSize,
            reason: reason
        )
    }

    // MARK: - Vertical anchor

    /// Every reason anchors just under the caret line. For trusted reasons the caret is precise; for
    /// `.caretGeometryEstimated` the resolver centers single-line estimates inside the field chrome
    /// and bottom-aligns multiline ones (caret.minY == field.minY), so following the caret line
    /// preserves the conservative field-bottom placement where that is all AX offers. The field's
    /// bottom (y 400) is ~100pt below the caret, and dropping to it was the original bug.
    func test_make_everyReasonSitsTightlyBelowANonEmptyCaret() {
        for reason in Self.allReasons {
            for inputFrame in [CGRect(x: 400, y: 400, width: 640, height: 200), nil] {
                let layout = makeLayout(inputFrame: inputFrame, reason: reason)
                let label = "reason: \(reason), frame: \(String(describing: inputFrame))"

                XCTAssertEqual(layout.panelFrame.maxY, 499, accuracy: 0.001, label)
                XCTAssertEqual(layout.panelFrame.height, 29, label)
            }
        }
    }

    /// The highlighted next-accept prefix is drawn a weight heavier than the rest, so it is measured
    /// that way too; measuring it at the base weight truncated the suggestion's end near the limit.
    func test_measuredWidth_countsTheHighlightedPrefixAtItsHeavierWeight() {
        let text = "a reasonably long suggestion"
        for bold in [false, true] {
            let plain = MirrorOverlayLayout.measuredWidth(
                of: text, highlightedPrefix: "", fontSize: 13, isBold: bold, isItalic: false
            )
            let highlighted = MirrorOverlayLayout.measuredWidth(
                of: text, highlightedPrefix: "a reasonably", fontSize: 13, isBold: bold, isItalic: false
            )
            XCTAssertGreaterThan(highlighted, plain, "bold: \(bold)")
        }
    }

    /// The card measures its text in the face it draws: a bold suggestion is wider than the same
    /// text in regular, and the card grows to fit it instead of truncating it.
    func test_make_boldSuggestionWidensTheCardAndCarriesTheStyle() {
        let geometry = CotabbyTestFixtures.overlayGeometry(
            caretRect: CGRect(x: 720, y: 500, width: 2, height: 18),
            inputFrameRect: CGRect(x: 400, y: 400, width: 640, height: 200)
        )
        func layout(bold: Bool, italic: Bool) -> MirrorOverlayLayout {
            MirrorOverlayLayout.make(
                suggestion: "a reasonably long suggestion", geometry: geometry, visibleFrame: screen,
                showsAcceptanceHint: true, isBold: bold, isItalic: italic, reason: .userPreference
            )
        }

        let regular = layout(bold: false, italic: false)
        let bold = layout(bold: true, italic: true)

        XCTAssertGreaterThan(bold.panelFrame.width, regular.panelFrame.width)
        XCTAssertTrue(bold.isBold)
        XCTAssertTrue(bold.isItalic)
        XCTAssertFalse(regular.isBold)
    }

    /// A layout estimate whose line was placed from a guessed top inset says nothing reliable
    /// about where the text is drawn: in a Claude desktop textarea it put the line 12pt above the
    /// real text, and the card under it landed on the text. The card drops below the field, which
    /// it can never cover, while keeping the caret's x.
    func test_make_uncalibratedLayoutEstimateSitsBelowTheFieldNotTheGuessedLine() {
        let caret = CGRect(x: 720, y: 584, width: 2, height: 16)
        let inputFrame = CGRect(x: 400, y: 400, width: 640, height: 200)
        let layout = makeLayout(
            caret: caret, inputFrame: inputFrame, isCaretLineVerticallyUncalibrated: true,
            reason: .caretLayoutEstimated
        )

        XCTAssertEqual(layout.panelFrame.maxY, 399)
        XCTAssertEqual(layout.panelFrame.minX, 710)
    }

    /// A calibrated estimate keeps tracking its caret line, and the flag only governs layout
    /// estimates: trusted carets already measured their line.
    func test_make_uncalibratedFlagLeavesCalibratedAndTrustedCaretsUnderTheirLine() {
        let caret = CGRect(x: 720, y: 584, width: 2, height: 16)
        let calibrated = makeLayout(caret: caret, reason: .caretLayoutEstimated)
        let trusted = makeLayout(caret: caret, isCaretLineVerticallyUncalibrated: true, reason: .caretMidLine)

        XCTAssertEqual(calibrated.panelFrame.maxY, 583)
        XCTAssertEqual(trusted.panelFrame.maxY, 583)
    }

    /// Without a field frame there is nothing safer to sit under than the caret line itself.
    func test_make_uncalibratedEstimateWithoutAFieldKeepsTheCaretLine() {
        let caret = CGRect(x: 720, y: 584, width: 2, height: 16)
        let layout = makeLayout(
            caret: caret, inputFrame: nil, isCaretLineVerticallyUncalibrated: true, reason: .caretLayoutEstimated
        )

        XCTAssertEqual(layout.panelFrame.maxY, 583)
    }

    /// The popup reason says why the card is up, not how good the caret is: "Always Popup" (and a
    /// per-app override, or an inline layout that did not fit) shows the card for a layout-estimated
    /// caret too. A guessed line covers the typed text whichever reason surfaced the card.
    func test_make_uncalibratedLayoutEstimateSitsBelowTheFieldForEveryReason() {
        let caret = CGRect(x: 720, y: 584, width: 2, height: 16)
        let reasons = Self.allReasons + [.inlineLayoutUnavailable]
        for reason in reasons {
            let layout = makeLayout(
                caret: caret, caretQuality: .layoutEstimated, isCaretLineVerticallyUncalibrated: true, reason: reason
            )

            XCTAssertEqual(layout.panelFrame.maxY, 399, "reason: \(reason)")
            XCTAssertEqual(layout.panelFrame.minX, 710, "reason: \(reason)")
        }
    }

    /// A field whose bottom sits on the screen's margin leaves no room below it, and clamping the
    /// card back onto the screen would lift it into the field over the text it was moved off. The
    /// card goes above the field instead.
    func test_make_uncalibratedEstimateGoesAboveTheFieldWhenBelowIsOffScreen() {
        let inputFrame = CGRect(x: 400, y: 30, width: 640, height: 200)
        let layout = makeLayout(
            caret: CGRect(x: 720, y: 214, width: 2, height: 16), inputFrame: inputFrame,
            caretQuality: .layoutEstimated, isCaretLineVerticallyUncalibrated: true, reason: .caretLayoutEstimated
        )

        XCTAssertEqual(layout.panelFrame.minY, 231)
        XCTAssertFalse(layout.panelFrame.intersects(inputFrame))
    }

    /// A field nearly as tall as the screen fits the card on neither side, so some overlap is
    /// unavoidable; the card takes the side that covers less of the field. Here 21pt below vs 16pt
    /// above (859 is the top clamp, 900 - 12 - 29).
    func test_make_uncalibratedEstimateTakesTheSideThatCoversLessWhenNeitherFits() {
        let caret = CGRect(x: 720, y: 859, width: 2, height: 16)
        let above = makeLayout(
            caret: caret, inputFrame: CGRect(x: 400, y: 20, width: 640, height: 855),
            caretQuality: .layoutEstimated, isCaretLineVerticallyUncalibrated: true, reason: .caretLayoutEstimated
        )
        XCTAssertEqual(above.panelFrame.minY, 859)

        let below = makeLayout(
            caret: caret, inputFrame: CGRect(x: 400, y: 25, width: 640, height: 860),
            caretQuality: .layoutEstimated, isCaretLineVerticallyUncalibrated: true, reason: .caretLayoutEstimated
        )
        XCTAssertEqual(below.panelFrame.minY, 12)
    }

    /// Trusted carets keep the plain clamp: their line is real, so near the screen's bottom they
    /// stay pinned to the margin under it rather than jumping above the field.
    func test_make_trustedCaretNearTheScreenBottomKeepsThePlainClamp() {
        let layout = makeLayout(
            caret: CGRect(x: 720, y: 32, width: 2, height: 16),
            inputFrame: CGRect(x: 400, y: 30, width: 640, height: 200),
            reason: .userPreference
        )

        XCTAssertEqual(layout.panelFrame.minY, 12)
    }

    func test_make_emptyCaretAnchorsBelowAndCentersOnTheInputFrameForEveryReason() {
        // A zero caret rect is the degenerate shape some hosts publish right after focus: the
        // safety-net anchor is just below the field's bottom edge, centered on the field, in either
        // writing direction.
        let inputFrame = CGRect(x: 100, y: 100, width: 200, height: 40)
        for reason in Self.allReasons {
            for isRightToLeft in [false, true] {
                let layout = makeLayout(
                    "hi", caret: .zero, inputFrame: inputFrame, isRightToLeft: isRightToLeft, reason: reason
                )
                let label = "reason: \(reason), rtl: \(isRightToLeft)"

                XCTAssertEqual(layout.panelFrame.minY, 70, label)
                XCTAssertEqual(layout.panelFrame.midX, inputFrame.midX, label)
            }
        }
    }


    // MARK: - Horizontal anchor

    func test_make_alignsLeftCardEdgeToLTRCaret() {
        let layout = makeLayout(showsHint: false)

        // The card's padding (10pt) reaches back past the insertion point, so the suggestion's first
        // letter sits under the caret's leading edge.
        XCTAssertEqual(layout.panelFrame.minX, 710, "LTR card text begins under the insertion point")
        XCTAssertFalse(layout.isRightToLeft)
    }

    func test_make_alignsRightCardEdgeToRTLCaret() {
        let layout = makeLayout(isRightToLeft: true, showsHint: false)

        XCTAssertEqual(layout.panelFrame.maxX, 730, accuracy: 0.001, "RTL card text ends at the insertion point")
        XCTAssertTrue(layout.isRightToLeft)
    }

    // MARK: - Screen-edge clamping

    func test_make_clampsCardToVisibleFrameEdges() {
        // Right: the card would start at 1437; it is pulled back so it ends at the 12pt margin.
        let right = makeLayout(
            "this is a fairly long completion that would overflow",
            caret: CGRect(x: 1435, y: 500, width: 2, height: 18),
            reason: .caretGeometryEstimated
        )
        XCTAssertEqual(right.panelFrame.maxX, 1428, accuracy: 1)

        // Left: a card starting at x 4 moves out to the margin.
        let left = makeLayout("left edge test", caret: CGRect(x: 2, y: 500, width: 2, height: 18))
        XCTAssertEqual(left.panelFrame.minX, 12)

        // Bottom: 11 - 29 = -18 is pushed up to the margin.
        let bottom = makeLayout("near bottom edge", caret: CGRect(x: 500, y: 12, width: 2, height: 18))
        XCTAssertEqual(bottom.panelFrame.minY, 12)

        // Top: 949 - 29 = 920 is pulled down to 900 - 12 - 29 = 859.
        let top = makeLayout("near top edge", caret: CGRect(x: 500, y: 950, width: 2, height: 18))
        XCTAssertEqual(top.panelFrame.minY, 859)
    }

    func test_make_clampsWithinAVisibleFrameWithNegativeOrigin() {
        // A display left of the primary has negative X; clamping must use its own bounds.
        let secondary = CGRect(x: -1440, y: 0, width: 1440, height: 900)
        let inside = makeLayout(caret: CGRect(x: -800, y: 500, width: 2, height: 18), visibleFrame: secondary)
        XCTAssertEqual(inside.panelFrame.minX, -810)

        let pastLeftEdge = makeLayout(caret: CGRect(x: -1439, y: 500, width: 2, height: 18), visibleFrame: secondary)
        XCTAssertEqual(pastLeftEdge.panelFrame.minX, -1428)
    }

    func test_make_emptyCaretRectAndMissingInputFrame_clampsToScreenMargin() {
        // With no usable anchor at all, the caret fallback (0, -1) lands off-screen and the clamp
        // must pull the card back to the visible frame's margin.
        let layout = makeLayout("hi", caret: .zero, inputFrame: nil)

        XCTAssertEqual(layout.panelFrame.origin, CGPoint(x: 12, y: 12))
        XCTAssertEqual(layout.panelFrame.height, 29)
    }

    func test_make_pinsCardToMarginWhenVisibleFrameIsSmallerThanCard() {
        // When the visible frame cannot contain the card at all (tiny screen or extreme zoom), the
        // min/max clamp inverts; the layout pins to the leading margin on both axes.
        let layout = makeLayout(
            "hi",
            caret: CGRect(x: 60, y: 200, width: 2, height: 18),
            inputFrame: nil,
            visibleFrame: CGRect(x: 0, y: 0, width: 80, height: 28)
        )

        XCTAssertEqual(layout.panelFrame.origin, CGPoint(x: 12, y: 12))
        XCTAssertEqual(layout.panelFrame.height, 29)
    }

    // MARK: - Keeping clear of an input method's candidate list

    /// Nothing in the card's spot leaves the card alone: no windows, a list on another display, an
    /// input method's status bar at the screen's edge, or a list that opened above the line.
    func test_panelFrameClearOf_staysPutUnlessAWindowIsInItsSpot() {
        let layout = makeLayout()
        let elsewhere = [
            CGRect(x: -900, y: 440, width: 400, height: 60),
            CGRect(x: 1200, y: 0, width: 240, height: 40),
            CGRect(x: 718, y: 520, width: 400, height: 60)
        ]

        XCTAssertEqual(layout.panelFrame(clearOf: []), layout.panelFrame)
        XCTAssertEqual(layout.panelFrame(clearOf: elsewhere), layout.panelFrame)
    }

    /// The reported bug: the list opens under the line, where the card is. The card goes above the
    /// line (caret top 518, 1pt gap) and keeps its size and x.
    func test_panelFrameClearOf_goesAboveTheLineWhenTheListOpensUnderIt() {
        let layout = makeLayout()
        let list = CGRect(x: 718, y: 434, width: 400, height: 60)

        XCTAssertTrue(layout.panelFrame.intersects(list), "the case under test")
        XCTAssertEqual(
            layout.panelFrame(clearOf: [list]),
            CGRect(x: layout.panelFrame.minX, y: 519, width: layout.panelFrame.width, height: 29)
        )
    }

    /// On the screen's top line there is no room above, so the card goes under the list. A display
    /// above the primary has its own top edge.
    func test_panelFrameClearOf_goesUnderTheListAtTheTopOfTheScreen() {
        for screenBottom in [CGFloat(0), 900] {
            let layout = makeLayout(
                caret: CGRect(x: 720, y: screenBottom + 870, width: 2, height: 18), inputFrame: nil,
                visibleFrame: CGRect(x: 0, y: screenBottom, width: 1440, height: 900)
            )
            let list = CGRect(x: 718, y: screenBottom + 804, width: 400, height: 60)

            XCTAssertEqual(layout.panelFrame(clearOf: [list]).maxY, screenBottom + 803)
        }
    }

    /// At the screen's bottom the list opens above the line and the card is clamped up over it. Above
    /// the line is taken and below is off screen, so the card goes over the list.
    func test_panelFrameClearOf_goesOverAListThatOpenedAboveTheLine() {
        let layout = makeLayout(caret: CGRect(x: 720, y: 20, width: 2, height: 18))
        let list = CGRect(x: 718, y: 39, width: 400, height: 60)

        XCTAssertEqual(layout.panelFrame.minY, 12)
        XCTAssertTrue(layout.panelFrame.intersects(list), "the case under test")
        XCTAssertEqual(layout.panelFrame(clearOf: [list]).minY, 100)
    }

    /// An input method's toolbar elsewhere on the screen is one of its windows too. Whichever window
    /// comes first in the list, the card goes next to the one in its way, not next to the toolbar.
    func test_panelFrameClearOf_staysNearTheLineWhenTheInputMethodAlsoShowsAToolbar() {
        let layout = makeLayout(caret: CGRect(x: 720, y: 870, width: 2, height: 18), inputFrame: nil)
        let list = CGRect(x: 718, y: 804, width: 400, height: 60)
        let toolbar = CGRect(x: 1200, y: 60, width: 200, height: 40)

        XCTAssertEqual(layout.panelFrame(clearOf: [toolbar, list]).maxY, 803)
        XCTAssertEqual(layout.panelFrame(clearOf: [list, toolbar]).maxY, 803)
    }

    /// A card placed under the field, because the caret's line is only a guess, never moves back
    /// over the field's text.
    func test_panelFrameClearOf_keepsOutsideAFieldWhoseLineIsAGuess() {
        let field = CGRect(x: 400, y: 400, width: 640, height: 200)
        let layout = makeLayout(
            caret: CGRect(x: 720, y: 584, width: 2, height: 16), inputFrame: field,
            caretQuality: .layoutEstimated, isCaretLineVerticallyUncalibrated: true, reason: .caretLayoutEstimated
        )

        XCTAssertEqual(layout.panelFrame(clearOf: [CGRect(x: 700, y: 340, width: 400, height: 50)]).minY, 601)
    }

    /// Above a document-tall field is clear of the list but most of a screen away from the caret, so
    /// the card stays put rather than jump there.
    func test_panelFrameClearOf_neverJumpsAcrossTheScreen() {
        let layout = makeLayout(
            caret: CGRect(x: 720, y: 84, width: 2, height: 16), inputFrame: CGRect(x: 400, y: 60, width: 640, height: 760),
            caretQuality: .layoutEstimated, isCaretLineVerticallyUncalibrated: true, reason: .caretLayoutEstimated
        )
        let list = CGRect(x: 718, y: 20, width: 400, height: 60)

        XCTAssertTrue(layout.panelFrame.intersects(list), "the case under test")
        XCTAssertEqual(layout.panelFrame(clearOf: [list]), layout.panelFrame)
    }

    /// A list can fill the screen where no spot is clear of it, so the card stays where it would have
    /// been.
    func test_panelFrameClearOf_staysPutWhenNothingFits() {
        let layout = makeLayout()

        XCTAssertEqual(layout.panelFrame(clearOf: [screen]), layout.panelFrame)
    }

    // MARK: - Card sizing

    func test_make_acceptanceHintAddsExactlyTheKeycapReservation() {
        // The card hugs the measured text; the hint adds the fixed 36pt keycap on top of it.
        let withHint = makeLayout("abc", showsHint: true)
        let withoutHint = makeLayout("abc", showsHint: false)

        XCTAssertEqual(withHint.panelFrame.width - withoutHint.panelFrame.width, 36)
        XCTAssertLessThan(withHint.panelFrame.width, 176, "no minimum text width is imposed")
    }

    func test_make_longSuggestionCapsTheCardAtTheMaximumWidth() {
        // Text is clamped so text + keycap never exceeds 520, plus 2 * 10 padding: 540 either way.
        let long = String(repeating: "completion ", count: 40)

        XCTAssertEqual(makeLayout(long, showsHint: true).panelFrame.width, 540)
        XCTAssertEqual(makeLayout(long, showsHint: false).panelFrame.width, 540)
    }

    func test_make_sizeMultiplierScalesTheFixedFontWithALegibilityFloor() {
        // 13 * 2 = 26pt -> height ceil(41.6) + 8 = 50.
        let doubled = makeLayout(sizeMultiplier: 2)
        XCTAssertEqual(doubled.fontSize, 26, accuracy: 0.0001)
        XCTAssertEqual(doubled.panelFrame.height, 50)

        // 13 * 0.5 = 6.5pt is below the shared 9pt floor -> height ceil(14.4) + 8 = 23.
        let halved = makeLayout(sizeMultiplier: 0.5)
        XCTAssertEqual(halved.fontSize, GhostFontSizeLimits.absoluteMinimumPointSize)
        XCTAssertEqual(halved.panelFrame.height, 23)

        XCTAssertEqual(makeLayout().fontSize, 13)
    }

    func test_make_hostFontSizeReplacesTheFixedFont() {
        // Match Original Text Size passes the host's stated size, which replaces the fixed 13pt.
        XCTAssertEqual(makeLayout(hostFontSize: 17).fontSize, 17, accuracy: 0.0001)
        // An unusable host size keeps the fixed one; the legibility floor still holds.
        XCTAssertEqual(makeLayout(hostFontSize: 0).fontSize, 13)
        XCTAssertEqual(makeLayout(hostFontSize: .nan).fontSize, 13)
        XCTAssertEqual(makeLayout(hostFontSize: 6).fontSize, GhostFontSizeLimits.absoluteMinimumPointSize)
    }

    func test_make_keepsTheFontInsideTheUsersLimits() {
        let raised = makeLayout(smallestFontSize: 20, largestFontSize: 48)
        XCTAssertEqual(raised.fontSize, 20)
        // The card grows with its text: ceil(20 * 1.6) + 8.
        XCTAssertEqual(raised.panelFrame.height, 40)
        XCTAssertEqual(makeLayout(sizeMultiplier: 2, smallestFontSize: 11, largestFontSize: 16).fontSize, 16)
    }

    // MARK: - Text normalization and highlight

    func test_make_collapsesWhitespaceInSuggestion() {
        // Mirror mode is single-line by design: explicit newlines and runs of whitespace collapse
        // to single spaces, and the edges are trimmed.
        XCTAssertEqual(makeLayout("  hello\n\nworld   foo  ").suggestionText, "hello world foo")
    }

    func test_make_whitespaceOnlySuggestionHasNoTextAndNoHighlight() {
        let layout = makeLayout(" \n\t ")

        XCTAssertEqual(layout.suggestionText, "")
        XCTAssertEqual(layout.highlightedPrefix, "")
    }

    func test_make_highlightsFirstWordAsAcceptancePrefix() {
        // The highlighted run is the first accept-word and is always a prefix of the displayed text,
        // so the renderer can split it off by length safely.
        let layout = makeLayout("tomorrow afternoon at noon")

        XCTAssertEqual(layout.highlightedPrefix, "tomorrow")
        XCTAssertTrue(layout.suggestionText.hasPrefix(layout.highlightedPrefix))
    }

    func test_make_highlightFollowsTheTrailingPunctuationSetting() {
        // Matches the accept-word chunk: with the setting off, trailing punctuation is its own part,
        // so the highlight stops before it.
        XCTAssertEqual(makeLayout("you? me").highlightedPrefix, "you?")
        XCTAssertEqual(makeLayout("you? me", autoAcceptTrailingPunctuation: false).highlightedPrefix, "you")
    }

    /// Chromium's text-marker carets (and many AppKit insertion points) are zero points wide, which
    /// `CGRect.isEmpty` calls empty. Measured 2026-09-11 in Gmail's compose body: every mid-line card
    /// was anchored under the whole body, 440pt below the caret. A caret with height is a line.
    func test_make_zeroWidthCaretStillAnchorsUnderItsLine() {
        let geometry = CotabbyTestFixtures.overlayGeometry(
            caretRect: CGRect(x: 1117, y: 469, width: 0, height: 15),
            inputFrameRect: CGRect(x: 1000, y: 70, width: 500, height: 420)
        )

        let layout = MirrorOverlayLayout.make(
            suggestion: "hello there",
            geometry: geometry,
            visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 949),
            showsAcceptanceHint: true,
            reason: .caretMidLine
        )

        XCTAssertEqual(layout.panelFrame.maxY, 469 - 1, accuracy: 0.5, "the card sits just under the caret line")
        XCTAssertEqual(layout.panelFrame.minX, 1117 - 10, accuracy: 0.5, "and its text starts under the caret")
    }
}
