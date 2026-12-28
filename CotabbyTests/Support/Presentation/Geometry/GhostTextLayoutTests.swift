import AppKit
import CoreText
import XCTest
@testable import Cotabby

final class GhostTextLayoutTests: XCTestCase {
    private let menlo = NSFont(name: "Menlo-Regular", size: 14)!

    private func input(
        text: String,
        consumed: Int = 0,
        anchor: CGPoint = CGPoint(x: 100, y: 200),
        pitch: CGFloat? = 16,
        band: ClosedRange<CGFloat>? = 100...400,
        allowsMultipleRows: Bool = true,
        keycapWidth: CGFloat = 0,
        rowFloor: CGFloat? = nil
    ) -> GhostTextLayout.Input {
        GhostTextLayout.Input(
            fullText: text,
            consumedUTF16: consumed,
            font: menlo,
            anchorTopLeft: anchor,
            boxHeight: 16,
            baselineOffsetFromTop: 13,
            linePitch: pitch,
            wrapBand: band,
            allowsMultipleRows: allowsMultipleRows,
            keycapWidth: keycapWidth,
            rowFloor: rowFloor
        )
    }

    private func width(_ text: String) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: menlo]).width
    }

    func testSingleRowStartsAtTheCaretWithNoGap() throws {
        let layout = try XCTUnwrap(GhostTextLayout.make(input(text: " world")))
        XCTAssertEqual(layout.rows.count, 1)
        let row = layout.rows[0]
        XCTAssertEqual(row.text, " world")
        XCTAssertEqual(row.penX, 100)
        XCTAssertEqual(row.baselineY, 200 - 13)
        XCTAssertEqual(row.width, width(" world"), accuracy: 0.01)
        XCTAssertNil(layout.keycapFrame)
    }

    /// A bold ghost is drawn in the bold face, but the accepted prefix lands in the host's plain
    /// face, so the remaining text starts where the plain prefix ends, not the wider bold one.
    func testStyledGhostMeasuresTheConsumedPrefixInTheHostFace() throws {
        // Proportional faces: Menlo's bold has the regular face's advances, which would hide the bug.
        let regular = try XCTUnwrap(NSFont(name: "Helvetica", size: 14))
        let bold = try XCTUnwrap(NSFont(name: "Helvetica-Bold", size: 14))
        let prefixWidth = (" world" as NSString).size(withAttributes: [.font: regular]).width
        let boldPrefixWidth = (" world" as NSString).size(withAttributes: [.font: bold]).width
        XCTAssertGreaterThan(boldPrefixWidth - prefixWidth, 0.5, "the faces must differ for this test to mean anything")
        let styled = GhostTextLayout.Input(
            fullText: " world and more", consumedUTF16: 6, font: bold, measuringFont: regular,
            anchorTopLeft: CGPoint(x: 100, y: 200), boxHeight: 16, baselineOffsetFromTop: 13,
            linePitch: 16, wrapBand: 100...400
        )

        let layout = try XCTUnwrap(GhostTextLayout.make(styled))

        XCTAssertEqual(layout.font, bold)
        XCTAssertEqual(layout.rows[0].text, " and more")
        XCTAssertEqual(layout.rows[0].penX, 100 + prefixWidth, accuracy: 0.01)
    }

    func testConsumedPrefixKeepsRemainingGlyphsOnTheSamePixels() throws {
        let full = try XCTUnwrap(GhostTextLayout.make(input(text: " world and more")))
        let advanced = try XCTUnwrap(GhostTextLayout.make(input(text: " world and more", consumed: 6)))
        XCTAssertEqual(advanced.rows[0].text, " and more")
        // The remaining text's pen is exactly where CoreText places index 6 in the full line.
        let expectedPen = full.rows[0].penX + width(" world")
        XCTAssertEqual(advanced.rows[0].penX, expectedPen, accuracy: 0.01)
        XCTAssertEqual(advanced.rows[0].baselineY, full.rows[0].baselineY)
    }

    func testWrapsOntoTheBandLeftEdgeOneLinePitchDown() throws {
        let text = " alpha bravo charlie delta echo foxtrot golf hotel"
        let layout = try XCTUnwrap(GhostTextLayout.make(input(text: text, anchor: CGPoint(x: 300, y: 200), band: 100...400)))
        XCTAssertGreaterThanOrEqual(layout.rows.count, 2)
        XCTAssertEqual(layout.rows[0].penX, 300)
        XCTAssertEqual(layout.rows[1].penX, 100)
        XCTAssertEqual(layout.rows[1].baselineY, layout.rows[0].baselineY - 16)
        XCTAssertEqual(layout.remainingText, text)
        XCTAssertFalse(layout.rows[1].text.hasPrefix(" "), "Wrapped rows start at a word, not a hanging space")
    }

    func testWithoutLinePitchTheHeadThatFitsIsShown() throws {
        // No second row can be placed, so the single row shows as many whole words as fit before the
        // band's right edge (110pt of Menlo 14: " alpha bravo" is 12 glyphs at 8.43pt = 101pt).
        let text = " alpha bravo charlie delta echo foxtrot golf hotel"
        let layout = try XCTUnwrap(GhostTextLayout.make(input(text: text, anchor: CGPoint(x: 290, y: 200), pitch: nil)))
        XCTAssertEqual(layout.rows.count, 1)
        XCTAssertEqual(layout.rows[0].text, " alpha bravo")
        XCTAssertTrue(layout.isTruncated)
        XCTAssertLessThanOrEqual(layout.rows[0].penX + layout.rows[0].width, 400)
    }

    func testTextBelowTheCaretKeepsTheGhostToOneRow() throws {
        // The host's own lines follow the caret's: a second row would paint over them, so only the
        // head that fits the caret row is shown and the rest is revealed as it is accepted.
        let text = " alpha bravo charlie delta echo foxtrot golf hotel"
        let layout = try XCTUnwrap(GhostTextLayout.make(input(text: text, anchor: CGPoint(x: 300, y: 200), allowsMultipleRows: false)))
        XCTAssertEqual(layout.rows.count, 1)
        XCTAssertTrue(layout.isTruncated)
    }

    func testNothingFittingOnTheOnlyRowDeclines() {
        XCTAssertNil(GhostTextLayout.make(input(text: " extraordinary", anchor: CGPoint(x: 380, y: 200), pitch: nil)))
    }

    func testTruncatedHeadDropsTheKeycapWhenThePillIsWhatCutsItShort() throws {
        // " alpha bravo" fits in 110pt only without the 30pt pill; the longer head wins over the hint.
        let text = " alpha bravo charlie delta echo foxtrot golf hotel"
        let layout = try XCTUnwrap(
            GhostTextLayout.make(input(text: text, anchor: CGPoint(x: 290, y: 200), pitch: nil, keycapWidth: 30))
        )
        XCTAssertEqual(layout.rows[0].text, " alpha bravo")
        XCTAssertNil(layout.keycapFrame)
    }

    func testFirstWordTooWideForFirstRowWrapsLikeTheHost() throws {
        // The host keeps the boundary space on the caret's line and wraps the word, so the ghost does too.
        let layout = try XCTUnwrap(GhostTextLayout.make(input(text: " extraordinary", anchor: CGPoint(x: 380, y: 200), band: 100...400)))
        XCTAssertEqual(layout.rows.count, 2)
        XCTAssertEqual(layout.rows[0].text, " ")
        XCTAssertEqual(layout.rows[0].penX, 380)
        XCTAssertEqual(layout.rows[1].text, "extraordinary")
        XCTAssertEqual(layout.rows[1].penX, 100)
        XCTAssertEqual(layout.rows[1].baselineY, 200 - 13 - 16)
    }

    func testKeycapSitsAfterTheLastRow() throws {
        let layout = try XCTUnwrap(GhostTextLayout.make(input(text: " world", keycapWidth: 30)))
        let keycap = try XCTUnwrap(layout.keycapFrame)
        let row = layout.rows[0]
        XCTAssertEqual(keycap.minX, row.penX + row.width + GhostTextLayout.keycapGap, accuracy: 0.01)
        XCTAssertEqual(keycap.width, 30)
        XCTAssertEqual(keycap.midY, 200 - 8, accuracy: 0.01)
        XCTAssertTrue(layout.contentBounds.contains(keycap))
    }

    // MARK: - The field's bottom edge

    /// Safari, 2026-10-10: the caret sat on the composer's last visible line and the ghost
    /// "?\nHi, I am interested in this bag." put its second row below the field. A row whose box
    /// would reach below the floor is not drawn; the caret row shows its head and the rest is
    /// revealed as the user accepts.
    func testRowsStopAtTheFieldBottom() throws {
        // The caret row's box spans y 184...200; the next row would span 168...184.
        let layout = try XCTUnwrap(GhostTextLayout.make(input(text: "?\nHi, I am interested in this bag.", rowFloor: 182)))
        XCTAssertEqual(layout.rows.count, 1)
        XCTAssertEqual(layout.rows[0].text, "?", "the hard line break is not drawn at the end of the last row")
        XCTAssertTrue(layout.isTruncated)
    }

    func testWrappedRowsStopAtTheFieldBottom() throws {
        let text = " alpha bravo charlie delta echo foxtrot golf hotel india juliet kilo lima mike"
        // Room for the caret row and one more (168...184), not a third (152...168).
        let layout = try XCTUnwrap(GhostTextLayout.make(input(text: text, anchor: CGPoint(x: 300, y: 200), rowFloor: 166)))
        XCTAssertEqual(layout.rows.count, 2)
        XCTAssertTrue(layout.isTruncated)
        XCTAssertFalse(layout.rows[1].text.hasSuffix(" "), "the head ends at a word, not a hanging space")
    }

    /// No word fits beside the caret, so the text would start on the next line (the empty caret
    /// row path). Below the floor there is no next line, and an empty caret row alone is no ghost.
    func testEmptyCaretRowDoesNotStepBelowTheFieldBottom() {
        // Caret row box 184...200 (baseline 187); the next row's would be 164...184.
        XCTAssertNil(GhostTextLayout.make(input(text: "alpha bravo", anchor: CGPoint(x: 395, y: 200), pitch: 20, rowFloor: 182)))
    }

    func testEmptyCaretRowStillWrapsWithRoomBelow() throws {
        let layout = try XCTUnwrap(GhostTextLayout.make(
            input(text: "alpha bravo", anchor: CGPoint(x: 395, y: 200), pitch: 20, rowFloor: 164)
        ))
        XCTAssertEqual(layout.rows.map(\.text), ["", "alpha bravo"])
        XCTAssertFalse(layout.isTruncated)
    }

    func testRowsWithRoomBelowStillWrap() throws {
        let layout = try XCTUnwrap(GhostTextLayout.make(input(text: "?\nHi, I am interested in this bag.", rowFloor: 100)))
        XCTAssertEqual(layout.rows.count, 2)
        XCTAssertFalse(layout.isTruncated)
    }

    /// A head cut at the field's bottom follows the rule every truncated head follows: the text
    /// matters more than its hint, so the accept-key pill is dropped rather than squeezed in.
    func testHeadCutAtTheFloorDropsTheKeycapLikeOtherTruncatedHeads() throws {
        let layout = try XCTUnwrap(GhostTextLayout.make(input(text: "?\nHi, I am interested in this bag.", keycapWidth: 30, rowFloor: 182)))
        XCTAssertEqual(layout.rows.map(\.text), ["?"])
        XCTAssertNil(layout.keycapFrame)
    }

    func testFullyConsumedTextHasNoLayout() {
        XCTAssertNil(GhostTextLayout.make(input(text: " world", consumed: 6)))
    }

    func testHardNewlineInSingleRowModeShowsTheFirstLineOnly() throws {
        let layout = try XCTUnwrap(GhostTextLayout.make(input(text: " one\ntwo", pitch: nil)))
        XCTAssertEqual(layout.rows.count, 1)
        XCTAssertEqual(layout.rows[0].text, " one")
        XCTAssertTrue(layout.isTruncated)
    }

    func testHardNewlineAtTheCaretInSingleRowModeDeclines() {
        XCTAssertNil(GhostTextLayout.make(input(text: "\ntwo", pitch: nil)))
    }

    /// Acceptance stops one press at a truncated layout's `remainingText` (the overlay reports it as
    /// `truncatedDisplayText`), so that head must be a strict prefix of the unconsumed text, after
    /// an advance as well as on the first present, or the cap would describe text never offered.
    func testTruncatedHeadIsAStrictPrefixOfTheUnconsumedText() throws {
        let text = " alpha bravo charlie delta echo foxtrot golf hotel"
        for consumed in [0, 6] {
            let layout = try XCTUnwrap(GhostTextLayout.make(
                input(text: text, consumed: consumed, anchor: CGPoint(x: 290, y: 200), pitch: nil)
            ))
            let unconsumed = (text as NSString).substring(from: consumed)
            XCTAssertTrue(layout.isTruncated)
            XCTAssertFalse(layout.remainingText.isEmpty)
            XCTAssertTrue(unconsumed.hasPrefix(layout.remainingText))
            XCTAssertLessThan(layout.remainingText.count, unconsumed.count)
        }

        let newlineCut = try XCTUnwrap(GhostTextLayout.make(input(text: " one\ntwo", pitch: nil)))
        XCTAssertEqual(newlineCut.remainingText, " one", "Nothing after a hard newline is painted on one row")
    }

    // MARK: - Wrapping at the caret

    func testACaretRowNothingFitsOnKeepsItsPlace() throws {
        // The caret sits 5pt from the band's right edge and the text has no leading space to hang
        // there, so it starts on the next line exactly where the host would wrap it; row 0 stays at
        // the caret (empty) so row indices stay one per visual line.
        let layout = try XCTUnwrap(GhostTextLayout.make(
            input(text: "alpha bravo", anchor: CGPoint(x: 395, y: 200), pitch: 20)
        ))
        XCTAssertEqual(layout.rows.count, 2)
        XCTAssertEqual(layout.rows[0].text, "")
        XCTAssertEqual(layout.rows[0].penX, 395)
        XCTAssertEqual(layout.rows[0].baselineY, 187)
        XCTAssertEqual(layout.rows[1].text, "alpha bravo")
        XCTAssertEqual(layout.rows[1].baselineY, 167)
        XCTAssertEqual(layout.remainingText, "alpha bravo")
    }

    func testRightToLeftRowEndsAtTheCaret() throws {
        var rtl = input(text: "שלום עולם")
        rtl = GhostTextLayout.Input(
            fullText: rtl.fullText, consumedUTF16: 0, font: menlo, anchorTopLeft: CGPoint(x: 300, y: 200),
            boxHeight: 16, baselineOffsetFromTop: 13, linePitch: nil, wrapBand: nil, isRightToLeft: true
        )
        let layout = try XCTUnwrap(GhostTextLayout.make(rtl))
        XCTAssertEqual(layout.rows.count, 1)
        XCTAssertEqual(layout.rows[0].penX + layout.rows[0].width, 300, accuracy: 0.01)
    }

    /// VS Code's Search field: 199pt wide, the text fits after the caret but the Tab pill does not, and
    /// a single-line field cannot wrap. The ghost is shown without its hint rather than declined.
    func testNarrowSingleRowFieldDropsTheKeycapInsteadOfDeclining() {
        let font = NSFont.systemFont(ofSize: 13)
        let layout = GhostTextLayout.make(
            GhostTextLayout.Input(
                fullText: " jumps",
                consumedUTF16: 0,
                font: font,
                anchorTopLeft: CGPoint(x: 198, y: 856),
                boxHeight: 15,
                baselineOffsetFromTop: 12,
                linePitch: nil,
                wrapBand: 73...264,
                isRightToLeft: false,
                allowsMultipleRows: true,
                keycapWidth: 30
            )
        )
        XCTAssertNotNil(layout)
        XCTAssertNil(layout?.keycapFrame)
        XCTAssertEqual(layout?.rows.count, 1)
        XCTAssertEqual(layout?.remainingText, " jumps")
    }
}
