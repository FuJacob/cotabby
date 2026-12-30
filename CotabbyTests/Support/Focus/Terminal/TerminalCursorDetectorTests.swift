import XCTest
@testable import Cotabby

/// `TerminalCursorDetector` on synthetic terminal screens: a grid of glyph-like ink at a known pitch
/// and a cursor in the configured colour at a known cell.
final class TerminalCursorDetectorTests: XCTestCase {
    private let background = TerminalRGBColor(red: 29, green: 31, blue: 36)
    private let glyph = TerminalRGBColor(red: 150, green: 150, blue: 150)
    private let cursorColor = TerminalRGBColor(hex: "#e6edf3")!
    private let padding = 4, rowPitch = 20, columnPitch = 10

    private func measure(_ buffer: TerminalPixelBuffer, cursorColor: TerminalRGBColor? = nil) -> TerminalCursorDetector.Measurement? {
        TerminalCursorDetector.measure(buffer, cursorColor: cursorColor ?? self.cursorColor, maximumCellHeight: 80)
    }

    /// A 40 x 15 cell screen, text on rows 0...8, every cell inked like a glyph.
    private func screen(cursors: [(row: Int, column: Int)], hollow: Bool = true) -> TerminalPixelBuffer {
        let width = padding * 2 + 40 * columnPitch, height = padding * 2 + 15 * rowPitch
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        func paint(_ pixelX: Int, _ pixelY: Int, _ color: TerminalRGBColor) {
            let offset = (pixelY * width + pixelX) * 4
            rgba[offset] = color.red; rgba[offset + 1] = color.green; rgba[offset + 2] = color.blue
        }
        for pixelY in 0..<height { for pixelX in 0..<width { paint(pixelX, pixelY, background) } }
        for row in 0...8 {
            for column in 0..<40 {
                let left = padding + column * columnPitch, top = padding + row * rowPitch + 4
                for pixelY in top..<(top + 12) {
                    for pixelX in (left + 2)..<(left + 8) { paint(pixelX, pixelY, glyph) }
                }
            }
        }
        for cursor in cursors {
            let left = padding + cursor.column * columnPitch, top = padding + cursor.row * rowPitch
            let edges = hollow ? [left, left + columnPitch - 1] : [left]
            for pixelX in edges { for pixelY in top..<(top + 18) { paint(pixelX, pixelY, cursorColor) } }
        }
        return TerminalPixelBuffer(width: width, height: height, rgba: rgba)!
    }

    func testFindsAHollowCursorAndTheGrid() throws {
        let measurement = try XCTUnwrap(measure(screen(cursors: [(6, 3)])))
        XCTAssertEqual(measurement.cursorX, padding + 3 * columnPitch)
        XCTAssertEqual(measurement.cursorTop, padding + 6 * rowPitch)
        XCTAssertEqual(measurement.cursorHeight, 18)
        XCTAssertEqual(measurement.rowPitch, rowPitch)
        XCTAssertEqual(measurement.columnPitch, columnPitch)
        // Text on rows 0...8 and the cursor on row 6: two rows down to the last inked row.
        XCTAssertEqual(measurement.rowsFromCursorToLastInk, 2)
    }

    func testFindsABarCursor() throws {
        let measurement = try XCTUnwrap(
            measure(screen(cursors: [(8, 12)], hollow: false))
        )
        XCTAssertEqual(measurement.cursorX, padding + 12 * columnPitch)
        XCTAssertEqual(measurement.rowsFromCursorToLastInk, 0)
    }

    func testNoCursorOrTwoCursorsIsNoAnswer() {
        XCTAssertNil(measure(screen(cursors: [])), "a blinked-off cursor")
        XCTAssertNil(
            measure(screen(cursors: [(2, 3), (6, 20)])),
            "two cursor-shaped strokes are ambiguous; a guess would put the ghost on the wrong line"
        )
    }

    func testPitchIsTheBestRepeatWithinTheCursorsRange() throws {
        // Ink every 17 px, stronger every other cell: the 34 px lag scores as high as 17 px (measured
        // live within 1%). Searching near the cursor's cell keeps the fundamental.
        let profile = (0..<400).map { index -> Double in
            index % 17 < 8 ? (index % 34 < 17 ? 10 : 6) : 0
        }
        let pitch = try XCTUnwrap(TerminalCursorDetector.pitch(of: profile, within: 14.5...20.4))
        XCTAssertEqual(pitch, 17)
        XCTAssertNil(TerminalCursorDetector.pitch(of: [Double](repeating: 1, count: 400), within: 10...20), "flat: no repeat")
    }

    func testShorterGlyphStrokesInTheCursorColourAreIgnored() throws {
        var buffer = screen(cursors: [(6, 3)])
        // A same-coloured glyph stroke, shorter than the cursor, elsewhere on screen.
        var rgba = buffer.rgba
        for pixelY in 30..<42 { paintCursorColor(&rgba, at: pixelY * buffer.width + 300) }
        buffer = TerminalPixelBuffer(width: buffer.width, height: buffer.height, rgba: rgba)!
        let measurement = try XCTUnwrap(measure(buffer))
        XCTAssertEqual(measurement.cursorX, padding + 3 * columnPitch)
    }

    func testBlinkedOffCursorDoesNotPassAGlyphStrokeAsTheCursor() {
        // No cursor; a same-coloured glyph stroke at 70% of a cell is the tallest stroke on screen.
        let base = screen(cursors: [])
        var rgba = base.rgba
        for pixelY in 128..<142 { paintCursorColor(&rgba, at: pixelY * base.width + 200) }
        let buffer = TerminalPixelBuffer(width: base.width, height: base.height, rgba: rgba)!
        XCTAssertNil(measure(buffer))
    }

    func testFindsAFocusedBarBlendedBetweenPixels() throws {
        // Measured live: a one-pixel bar at 79% coverage, (188, 192, 199) for #e6edf3.
        let base = screen(cursors: [])
        var rgba = base.rgba
        let left = padding + 5 * columnPitch, top = padding + 7 * rowPitch
        for pixelY in top..<(top + 18) {
            let offset = (pixelY * base.width + left) * 4
            for (channel, cursor) in [(0, 0xE6), (1, 0xED), (2, 0xF3)] {
                let ground = Double([background.red, background.green, background.blue][channel])
                rgba[offset + channel] = UInt8(ground + 0.79 * (Double(cursor) - ground))
            }
        }
        let buffer = TerminalPixelBuffer(width: base.width, height: base.height, rgba: rgba)!
        let measurement = try XCTUnwrap(measure(buffer))
        XCTAssertEqual(measurement.cursorX, left)
        XCTAssertEqual(measurement.rowsFromCursorToLastInk, 1)
    }

    func testACursorOnABlankRowBelowTheTextIsNoAnswer() {
        // Text ends on row 8. The cursor's own pixels must not make row 11 the last text row, which
        // would map it onto row 8's text.
        XCTAssertNil(measure(screen(cursors: [(11, 3)])))
        XCTAssertNil(measure(screen(cursors: [(9, 0)], hollow: false)))
    }

    /// A cursor colour that differs from the background in red alone: green and blue then say nothing
    /// about coverage, yet still tell another colour from a blend.
    func testAStrokeInAnotherColourIsNotABlendOfTheCursor() throws {
        let redCursor = TerminalRGBColor(red: 230, green: background.green, blue: background.blue)
        let base = screen(cursors: [])
        func stroke(_ color: TerminalRGBColor) -> TerminalPixelBuffer {
            var rgba = base.rgba
            let left = padding + 5 * columnPitch, top = padding + 7 * rowPitch
            for pixelY in top..<(top + 18) {
                let offset = (pixelY * base.width + left) * 4
                rgba[offset] = color.red; rgba[offset + 1] = color.green; rgba[offset + 2] = color.blue
            }
            return TerminalPixelBuffer(width: base.width, height: base.height, rgba: rgba)!
        }
        XCTAssertNil(measure(stroke(TerminalRGBColor(red: 188, green: 255, blue: 255)), cursorColor: redCursor))
        let blend = stroke(TerminalRGBColor(red: 188, green: background.green, blue: background.blue))
        XCTAssertNotNil(measure(blend, cursorColor: redCursor))
    }

    /// Paints one pixel in the cursor colour, for strokes the screen builder does not draw.
    private func paintCursorColor(_ rgba: inout [UInt8], at pixel: Int) {
        rgba[pixel * 4] = cursorColor.red
        rgba[pixel * 4 + 1] = cursorColor.green
        rgba[pixel * 4 + 2] = cursorColor.blue
    }

    // MARK: - Lines that are not the cursor

    /// A copy of `base` with one cursor-coloured vertical line in it.
    private func drawing(line pixelX: Int, rows: Range<Int>, on base: TerminalPixelBuffer) -> TerminalPixelBuffer {
        var rgba = base.rgba
        for pixelY in rows { paintCursorColor(&rgba, at: pixelY * base.width + pixelX) }
        return TerminalPixelBuffer(width: base.width, height: base.height, rgba: rgba)!
    }

    private func rowTop(_ row: Int) -> Int { padding + row * rowPitch }

    /// The cell a measurement ends up in, which is what the tracker acts on.
    private func cell(_ buffer: TerminalPixelBuffer) -> TerminalCursorCell? {
        measure(buffer)?.cell(paddingLeft: padding, paddingRight: padding)
    }

    func testADividerOverSeveralRowsIsNotTheCursorWhileTheCursorIsBlinkedOff() {
        // On a cell's left edge, where the place alone would not give it away.
        for rowCount in 2...15 {
            let divider = drawing(line: padding + 20 * columnPitch, rows: rowTop(0)..<rowTop(rowCount), on: screen(cursors: []))
            XCTAssertNil(cell(divider), "a divider over \(rowCount) rows")
        }
    }

    func testABoxDrawingBarInOneRowIsNotTheCursorWhileTheCursorIsBlinkedOff() {
        // `│` is one cell tall like a cursor, and stands in the middle of its cell.
        let bar = drawing(line: padding + 20 * columnPitch + columnPitch / 2, rows: rowTop(6)..<rowTop(7), on: screen(cursors: []))
        XCTAssertNil(cell(bar))
    }

    func testALongDividerDoesNotHideTheCursor() throws {
        let divider = drawing(
            line: padding + 20 * columnPitch + columnPitch / 2, rows: 0..<(rowTop(15) + padding), on: screen(cursors: [(6, 3)])
        )
        XCTAssertEqual(try XCTUnwrap(cell(divider)).column, 3)
    }

    // MARK: - The grid

    func testTheCellCountsTheColumnsThatFitBetweenThePaddings() {
        XCTAssertEqual(cell(screen(cursors: [(6, 3)])), TerminalCursorCell(column: 3, columns: 40, rowsAboveLastInk: 2))
    }

    func testACursorOffTheGridIsNoAnswer() throws {
        // The padding is not what the config file says, so no column can be trusted.
        let measurement = try XCTUnwrap(measure(screen(cursors: [(6, 3)])))
        XCTAssertNil(measurement.cell(paddingLeft: padding + 5, paddingRight: padding))
        XCTAssertNil(measurement.cell(paddingLeft: padding + 40, paddingRight: padding), "left of the first column")
    }

    func testHexColours() {
        XCTAssertEqual(TerminalRGBColor(hex: "#e6edf3"), TerminalRGBColor(red: 0xE6, green: 0xED, blue: 0xF3))
        XCTAssertEqual(TerminalRGBColor(hex: "ffffff"), TerminalRGBColor(red: 255, green: 255, blue: 255))
        XCTAssertNil(TerminalRGBColor(hex: "#fff"))
    }
}
