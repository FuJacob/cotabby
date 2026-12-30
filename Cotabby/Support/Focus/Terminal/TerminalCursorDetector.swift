import CoreGraphics
import Foundation

/// File overview:
/// Finds a terminal's cursor in a capture of its text area, for terminals whose Accessibility
/// element reports neither the cursor's offset nor any character bounds (Ghostty: the insertion
/// point is always 0 of the whole scrollback and `AXBoundsForRange` is unsupported, measured
/// 2026-10-02). The terminal has painted the answer: its cursor is a bar, block or hollow box in the
/// configured cursor colour, one cell tall, a shape ordinary glyphs do not make.
///
/// Lines drawn on the screen do come close: a tmux or vim divider, the border of a box. They are told
/// apart by size and place. A cursor is exactly one row tall and starts at the left edge of a cell; a
/// divider runs over several rows, and a box-drawing line stands in the middle of its cell. What is
/// left (a full block character, say) is text, and `TerminalScreenTextMapper` refuses a cursor on it.
///
/// Also measures the grid from the same pixels: the row and column pitch (a monospace grid makes the
/// per-row and per-column ink profiles periodic) and the lowest inked row, which ties a screen row to
/// a line of the terminal's text (`TerminalScreenTextMapper`).
///
/// Pure and synchronous: `TerminalCursorTracker` owns capture and scheduling and runs this off the
/// main actor. Measured in a live Ghostty window (190 x 60 cells at 2x): row pitch 39 px, column pitch
/// 17 px, the cursor's two box edges the only cursor-coloured full-cell strokes on screen.

/// An RGBA8 image, row-major, four bytes per pixel, no row padding.
nonisolated struct TerminalPixelBuffer: Equatable, Sendable {
    let width: Int
    let height: Int
    let rgba: [UInt8]

    init?(width: Int, height: Int, rgba: [UInt8]) {
        guard width > 0, height > 0, rgba.count == width * height * 4 else { return nil }
        self.width = width
        self.height = height
        self.rgba = rgba
    }

    /// Draws `image` into an RGBA8 buffer. CGImage pixel formats vary by source (ScreenCaptureKit
    /// returns BGRA); drawing into a known context is the one portable way to read the bytes.
    init?(image: CGImage) {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            // sRGB like the capture and the configured colour, so no value is converted on the way.
            guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        self.init(width: width, height: height, rgba: bytes)
    }
}

/// An sRGB colour as configured for the terminal (`cursor-color = #e6edf3`).
nonisolated struct TerminalRGBColor: Equatable, Sendable {
    let red: UInt8
    let green: UInt8
    let blue: UInt8

    init(red: UInt8, green: UInt8, blue: UInt8) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// `#rrggbb` or `rrggbb`.
    init?(hex: String) {
        var digits = hex.trimmingCharacters(in: .whitespaces)
        if digits.hasPrefix("#") { digits.removeFirst() }
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        self.init(red: UInt8((value >> 16) & 0xFF), green: UInt8((value >> 8) & 0xFF), blue: UInt8(value & 0xFF))
    }
}

nonisolated enum TerminalCursorDetector {
    /// What one capture shows, in the capture's pixels (top-left origin).
    struct Measurement: Equatable, Sendable {
        /// Left edge of the cursor: the cell's left edge for a bar, block or hollow box.
        let cursorX: Int
        /// Top of the cursor's cell.
        let cursorTop: Int
        let cursorHeight: Int
        /// Ghostty lays its grid out in whole device pixels, so both pitches are exact.
        let rowPitch: Int
        let columnPitch: Int
        /// Lowest pixel row with any ink but the cursor's own, which lies in the last inked text row.
        let lastInkY: Int
        /// Width of the whole capture, which is the terminal's text area including its padding.
        let imageWidth: Int

        /// Text rows from the cursor's row down to the last inked row (0 when the cursor is on it).
        var rowsFromCursorToLastInk: Int {
            max(0, (lastInkY - cursorTop) / rowPitch)
        }

        /// The cursor on the grid, given the padding on each side in capture pixels. Nil when the
        /// cursor does not start at the left edge of a cell: then it is a line drawn inside one, or
        /// the padding is not what the config says, and the column would be a guess either way.
        func cell(paddingLeft: Int, paddingRight: Int) -> TerminalCursorCell? {
            let columns = (imageWidth - paddingLeft - paddingRight) / columnPitch
            let position: Double = Double(cursorX - paddingLeft) / Double(columnPitch)
            let column = Int(position.rounded())
            // Typed step by step: Xcode 26.3, which runs the tests, finds the one-line form ambiguous.
            let distanceFromEdge: Double = (position - Double(column)).magnitude
            let tolerance: Double = TerminalCursorDetector.cellEdgeTolerance
            guard distanceFromEdge <= tolerance, column >= 0, column < columns else { return nil }
            return TerminalCursorCell(column: column, columns: columns, rowsAboveLastInk: rowsFromCursorToLastInk)
        }
    }

    /// Per-channel distance under which a pixel counts as the cursor colour. Antialiasing never
    /// touches the stroke's interior, so the run stays unbroken at this tolerance.
    static let colorTolerance = 24
    /// Luminance distance from the background above which a pixel counts as ink.
    static let inkThreshold = 40
    /// How far from a cell's left edge a cursor may start, in cells. A bar cursor straddles the edge by
    /// a pixel or so; a box-drawing line starts at 0.35 of a cell or more.
    static let cellEdgeTolerance: Double = 0.2
    /// Width of a terminal cell as a share of its height (8.5 x 19.5 pt measured). The upper bound is
    /// less than twice the lower one, so two cells can never pass for one.
    static let cellProportions = 0.38...0.74

    /// `maximumCellHeight` is in capture pixels. Taller strokes are dividers: they are skipped, so one
    /// on screen neither passes for the cursor nor hides it.
    static func measure(
        _ buffer: TerminalPixelBuffer, cursorColor: TerminalRGBColor, maximumCellHeight: Int
    ) -> Measurement? {
        // The cursor comes first and calibrates the grid: autocorrelation alone cannot tell a pitch
        // from its multiples on a real screen (measured live: rows alternating with blank rows
        // scored 78 px far above the true 39 px, and columns scored 17 and 34 px within 1%).
        let backgroundColor = backgroundColor(buffer)
        guard let cursor = cursorBox(
            buffer, color: cursorColor, background: backgroundColor, maximumHeight: maximumCellHeight
        ) else { return nil }
        let background = backgroundLuminance(buffer)
        let rows = rowInkProfile(buffer, background: background)
        let height = Double(cursor.height)
        // A cursor is drawn inside its cell, so the cell is at least as tall and not much taller.
        guard let rowPitch = pitch(of: rows, within: (height * 0.95)...(height * 1.4)),
              // A cursor fills most of its cell. With the cursor blinked off, the tallest
              // cursor-coloured strokes are glyphs (measured 29 px in a 39 px row): not a cursor.
              height >= Double(rowPitch) * 0.85,
              !spansSeveralRows(top: cursor.top, height: rowPitch, rows: rows),
              let lastInkY = lastInkRow(buffer, rows: rows, background: background, besides: cursor),
              // A cursor below all text is on a blank row, and the text does not say how many blank
              // rows follow its last line: which line this is cannot be told.
              lastInkY >= cursor.top
        else { return nil }
        // A hollow box or block spans the cell's width, which narrows the search; a bar does not.
        let proportions = (Double(rowPitch) * cellProportions.lowerBound)...(Double(rowPitch) * cellProportions.upperBound)
        let span = Double(cursor.width)
        let isBar = span < proportions.lowerBound * 0.8
        let columnRange = isBar ? proportions : (span * 0.85)...(span * 1.2)
        guard let columnPitch = pitch(of: columnInkProfile(buffer, background: background), within: columnRange),
              proportions.contains(Double(columnPitch))
        else { return nil }
        return Measurement(
            cursorX: cursor.left, cursorTop: cursor.top, cursorHeight: cursor.height,
            rowPitch: rowPitch, columnPitch: columnPitch, lastInkY: lastInkY, imageWidth: buffer.width
        )
    }

    /// Whether a stroke of `height` starting at `top` covers two to four text rows rather than one: a
    /// short divider, which is as tall as a cursor in a font twice the size. The text beside it
    /// decides. Cut into strips of the stroke's height, a screen whose rows are that tall has glyphs
    /// across the middle of most strips; one whose rows are shorter has the blank space between two
    /// rows there. "Blank" is as little ink as the strip has anywhere, since other dividers cross
    /// every strip from top to bottom.
    static func spansSeveralRows(top: Int, height: Int, rows: [Double]) -> Bool {
        let strips = stride(from: top % height, through: rows.count - height, by: height)
            .map { rows[$0..<($0 + height)] }
            .filter { ($0.max() ?? 0) > ($0.min() ?? 0) }
        return (2...4).contains { parts in
            let split = strips.filter { strip in
                let least = strip.min() ?? 0, most = strip.max() ?? 0
                return (1..<parts).allSatisfy { part in
                    let boundary = strip.startIndex + height * part / parts
                    // One pixel either way: the parts need not divide the height evenly.
                    let ink = strip[(boundary - 1)...(boundary + 1)].min() ?? 0
                    return ink - least <= (most - least) * 0.1
                }
            }
            return split.count * 2 > strips.count
        }
    }

    // MARK: - Grid

    /// The per-channel median of a sparse sample: a terminal screen is mostly background.
    static func backgroundColor(_ buffer: TerminalPixelBuffer) -> TerminalRGBColor {
        var reds: [UInt8] = [], greens: [UInt8] = [], blues: [UInt8] = []
        let step = max(1, (buffer.width * buffer.height) / 4000)
        var index = 0
        while index < buffer.width * buffer.height {
            reds.append(buffer.rgba[index * 4])
            greens.append(buffer.rgba[index * 4 + 1])
            blues.append(buffer.rgba[index * 4 + 2])
            index += step
        }
        func median(_ values: [UInt8]) -> UInt8 { values.sorted()[values.count / 2] }
        return TerminalRGBColor(red: median(reds), green: median(greens), blue: median(blues))
    }

    /// The median luminance of a sparse sample: a terminal screen is mostly background.
    static func backgroundLuminance(_ buffer: TerminalPixelBuffer) -> Int {
        var samples: [Int] = []
        let step = max(1, (buffer.width * buffer.height) / 4000)
        var index = 0
        while index < buffer.width * buffer.height {
            samples.append(luminance(buffer, pixel: index))
            index += step
        }
        samples.sort()
        return samples[samples.count / 2]
    }

    static func rowInkProfile(_ buffer: TerminalPixelBuffer, background: Int) -> [Double] {
        (0..<buffer.height).map { pixelY in
            var count = 0
            var pixelX = 0
            while pixelX < buffer.width {
                if abs(luminance(buffer, pixel: pixelY * buffer.width + pixelX) - background) > inkThreshold { count += 1 }
                pixelX += 2
            }
            return Double(count)
        }
    }

    /// The lowest row with ink that is not the cursor's. The cursor is painted too: counted as text,
    /// it would make the blank row it stands on the last line of the text, and the caret would land
    /// in the line above. Only rows crossing the cursor need more than the profile.
    static func lastInkRow(
        _ buffer: TerminalPixelBuffer, rows: [Double], background: Int, besides cursor: CursorBox
    ) -> Int? {
        // One pixel wider than the strokes on each side, for the blended edge of a cursor that falls
        // between pixels.
        let cursorColumns = (cursor.left - 1)...(cursor.left + cursor.width)
        let cursorRows = (cursor.top - 1)...(cursor.top + cursor.height)
        return rows.indices.last { pixelY in
            guard rows[pixelY] > 0 else { return false }
            guard cursorRows.contains(pixelY) else { return true }
            return (0..<buffer.width).contains { pixelX in
                !cursorColumns.contains(pixelX)
                    && abs(luminance(buffer, pixel: pixelY * buffer.width + pixelX) - background) > inkThreshold
            }
        }
    }

    static func columnInkProfile(_ buffer: TerminalPixelBuffer, background: Int) -> [Double] {
        (0..<buffer.width).map { pixelX in
            var count = 0
            var pixelY = 0
            while pixelY < buffer.height {
                if abs(luminance(buffer, pixel: pixelY * buffer.width + pixelX) - background) > inkThreshold { count += 1 }
                pixelY += 2
            }
            return Double(count)
        }
    }

    /// The lag within `range` at which the ink profile best repeats, in whole pixels. Nil when the
    /// profile does not repeat there (no positive score) or is too short to tell.
    static func pitch(of profile: [Double], within range: ClosedRange<Double>) -> Int? {
        let lower = max(2, Int(range.lowerBound.rounded(.down)))
        let upper = Int(range.upperBound.rounded(.up))
        guard upper > lower, profile.count > upper * 2 else { return nil }
        let mean = profile.reduce(0, +) / Double(profile.count)
        let centered = profile.map { $0 - mean }
        func score(_ lag: Int) -> Double {
            var sum = 0.0
            for index in 0..<(centered.count - lag) { sum += centered[index] * centered[index + lag] }
            return sum / Double(centered.count - lag)
        }
        let best = (lower...upper).map { (lag: $0, score: score($0)) }.max { $0.score < $1.score }
        return best.flatMap { $0.score > 0 ? $0.lag : nil }
    }

    // MARK: - Cursor

    /// One unbroken vertical run of cursor-coloured pixels, in capture pixels.
    struct Stroke: Equatable, Sendable {
        let left: Int
        let top: Int
        let height: Int
    }

    /// The cursor's box in capture pixels: from its leftmost to its rightmost stroke.
    struct CursorBox: Equatable, Sendable {
        let left: Int
        let top: Int
        let width: Int
        let height: Int
    }

    /// The cursor: the tallest cursor-coloured vertical strokes on screen, which must form exactly
    /// one group (sharing a top, side by side within a few stroke heights). A bar is one stroke, a
    /// hollow box two, a block many. Glyphs drawn in the same colour make shorter strokes (measured
    /// 26 px against the cursor's 37 px) and are ignored; two equally tall groups are ambiguous, so
    /// the answer is none rather than a guess that would put the ghost on the wrong line.
    static func cursorBox(
        _ buffer: TerminalPixelBuffer,
        color: TerminalRGBColor,
        background: TerminalRGBColor,
        maximumHeight: Int
    ) -> CursorBox? {
        var strokes: [Stroke] = []
        for pixelX in 0..<buffer.width {
            var run = 0
            // One step past the bottom edge closes a run that reaches it.
            for pixelY in 0...buffer.height {
                if pixelY < buffer.height,
                   matches(buffer, pixel: pixelY * buffer.width + pixelX, color: color, background: background) {
                    run += 1
                    continue
                }
                if run >= minimumStrokeHeight, run <= maximumHeight {
                    strokes.append(Stroke(left: pixelX, top: pixelY - run, height: run))
                }
                run = 0
            }
        }
        guard let tallest = strokes.map(\.height).max() else { return nil }
        let tall = strokes.filter { Double($0.height) >= Double(tallest) * 0.9 }
        var groups: [[Stroke]] = []
        for stroke in tall.sorted(by: { ($0.top, $0.left) < ($1.top, $1.left) }) {
            if let index = groups.firstIndex(where: { group in
                abs(group[0].top - stroke.top) <= 2 && stroke.left - group[0].left <= tallest
            }) {
                groups[index].append(stroke)
            } else {
                groups.append([stroke])
            }
        }
        guard groups.count == 1, let group = groups.first else { return nil }
        let left = group.map(\.left).min() ?? 0
        let right = group.map(\.left).max() ?? left
        return CursorBox(
            left: left,
            top: group.map(\.top).min() ?? 0,
            width: right - left + 1,
            height: group.map(\.height).max() ?? 0
        )
    }

    /// Shortest stroke considered: well under any terminal cell at 1x.
    static let minimumStrokeHeight = 10

    // MARK: - Pixels

    private static func luminance(_ buffer: TerminalPixelBuffer, pixel: Int) -> Int {
        let offset = pixel * 4
        // Integer Rec. 601 weights; exact enough to separate ink from background.
        return (Int(buffer.rgba[offset]) * 299 + Int(buffer.rgba[offset + 1]) * 587 + Int(buffer.rgba[offset + 2]) * 114) / 1000
    }

    /// Whether a pixel is the cursor colour, or that colour partly covering the background. Ghostty's
    /// focused bar is one device pixel wide and lands between pixels, so it reads as a blend
    /// (measured (188, 192, 199) for #e6edf3 over the background: 79% in every channel). A blend has
    /// the same coverage in every channel; ink in another colour does not.
    private static func matches(
        _ buffer: TerminalPixelBuffer,
        pixel: Int,
        color: TerminalRGBColor,
        background: TerminalRGBColor
    ) -> Bool {
        // Plain scalars: this runs for every pixel of a 3272 x 2398 capture.
        let offset = pixel * 4
        let red = Int(buffer.rgba[offset]), green = Int(buffer.rgba[offset + 1]), blue = Int(buffer.rgba[offset + 2])
        let cursorRed = Int(color.red), cursorGreen = Int(color.green), cursorBlue = Int(color.blue)
        if abs(red - cursorRed) <= colorTolerance, abs(green - cursorGreen) <= colorTolerance,
           abs(blue - cursorBlue) <= colorTolerance {
            return true
        }
        var lowest = Double.infinity, highest = -Double.infinity
        var isBlend = true
        func include(_ value: Int, _ cursor: Int, _ ground: Int) {
            let span = cursor - ground
            // A channel where the cursor and background agree says nothing about coverage, but any
            // blend of the two still stays near both of them there.
            guard abs(span) >= 40 else {
                if value < min(cursor, ground) - colorTolerance || value > max(cursor, ground) + colorTolerance {
                    isBlend = false
                }
                return
            }
            let coverage = Double(value - ground) / Double(span)
            lowest = min(lowest, coverage)
            highest = max(highest, coverage)
        }
        include(red, cursorRed, Int(background.red))
        include(green, cursorGreen, Int(background.green))
        include(blue, cursorBlue, Int(background.blue))
        return isBlend && lowest.isFinite && lowest >= minimumCoverage && highest <= 1.1 && highest - lowest <= 0.12
    }

    /// Least share of the cursor colour a blended pixel must carry to count as cursor.
    static let minimumCoverage = 0.5
}
