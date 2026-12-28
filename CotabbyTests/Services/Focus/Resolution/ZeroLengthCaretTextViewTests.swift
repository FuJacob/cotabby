import AppKit
import ApplicationServices
import XCTest
@testable import Cotabby

/// The zero-length caret repair against real `NSTextView`s: the resolved caret must stand where the
/// view's own layout manager puts it.
///
/// Two routes to the same view. Most tests call the view's accessibility methods in process, which
/// needs neither a visible window nor any permission, so they run everywhere. The `throughAccessibility`
/// tests go through the system's Accessibility service and `resolveCaretRect`; a process may read
/// itself without permission, but the service answers nothing on a locked or headless Mac, where
/// they skip.
///
/// No test asserts that AppKit *has* the fault. A macOS that repairs it must pass too.
@MainActor
final class ZeroLengthCaretTextViewTests: XCTestCase {
    /// A text view that answers zero-length ranges correctly, as an app that worked around the fault
    /// does. Its answer comes from its layout, so it stays correct if AppKit changes.
    private final class HonestTextView: NSTextView {
        override func accessibilityFrame(for range: NSRange) -> NSRect {
            guard range.length == 0 else { return super.accessibilityFrame(for: range) }
            return ZeroLengthCaretTextViewTests.layoutCaret(in: self, at: range.location) ?? .zero
        }
    }

    private enum Engine: CaseIterable {
        case textKit1, textKit2
    }

    private static let paragraph = "The quick brown fox jumps over the lazy dog while seven wizards box."

    /// Windows stay alive for the test's duration; `NSTextView` does not retain its window.
    private var windows: [NSWindow] = []

    override func tearDown() async throws {
        for window in windows { window.orderOut(nil) }
        windows = []
    }

    // MARK: - Views

    private func makeTextView<View: NSTextView>(
        _ type: View.Type,
        _ engine: Engine,
        text: String,
        style: (NSMutableParagraphStyle) -> Void = { _ in }
    ) -> View {
        let view: View
        switch engine {
        case .textKit1:
            // Reading `layoutManager` moves a view to TextKit 1 for good.
            view = View(frame: .zero)
            _ = view.layoutManager
        case .textKit2:
            view = View(usingTextLayoutManager: true)
        }
        // Narrow enough to wrap `paragraph` several times, inset so that no line is at the view's edge.
        view.frame = NSRect(x: 0, y: 0, width: 220, height: 300)
        view.textContainerInset = NSSize(width: 10, height: 24)
        view.isVerticallyResizable = false
        // One per view: a test can have several on screen, and the service finds them by this name.
        view.setAccessibilityIdentifier("cotabby-zero-length-caret-test-\(windows.count)")

        let paragraphStyle = NSMutableParagraphStyle()
        style(paragraphStyle)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14), .paragraphStyle: paragraphStyle
        ]
        view.typingAttributes = attributes
        view.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: attributes))

        let window = NSWindow(
            contentRect: NSRect(x: 120, y: 120, width: 240, height: 320), styleMask: [.borderless],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(view)
        windows.append(window)
        return view
    }

    /// Where the layout manager puts the caret, in screen coordinates.
    private static func layoutCaret(
        in view: NSTextView, at offset: Int, upstream: Bool = false
    ) -> NSRect? {
        let caret = view.textLayoutManager.map { textKit2Caret(in: $0, at: offset, upstream: upstream) }
            ?? view.layoutManager.flatMap { textKit1Caret(in: $0, view: view, at: offset, upstream: upstream) }
        guard let caret, let window = view.window else { return nil }
        let origin = view.textContainerOrigin
        return window.convertToScreen(view.convert(caret.offsetBy(dx: origin.x, dy: origin.y), to: nil))
    }

    private static func textKit2Caret(in manager: NSTextLayoutManager, at offset: Int, upstream: Bool) -> NSRect? {
        manager.ensureLayout(for: manager.documentRange)
        guard let location = manager.location(manager.documentRange.location, offsetBy: offset) else { return nil }
        var caret: NSRect?
        manager.enumerateTextSegments(
            in: NSTextRange(location: location), type: .standard,
            options: upstream ? [.upstreamAffinity, .rangeNotRequired] : [.rangeNotRequired]
        ) { _, frame, _, _ in
            caret = frame
            return false
        }
        return caret
    }

    /// The line fragment gives the line, the glyph location the x. The caret is as tall as the fragment
    /// without the line spacing below it.
    private static func textKit1Caret(
        in manager: NSLayoutManager, view: NSTextView, at offset: Int, upstream: Bool
    ) -> NSRect? {
        guard let container = view.textContainer else { return nil }
        manager.ensureLayout(for: container)
        let length = (view.string as NSString).length
        if offset == length, manager.extraLineFragmentTextContainer != nil {
            let line = manager.extraLineFragmentRect
            return NSRect(x: line.minX + container.lineFragmentPadding, y: line.minY, width: 0, height: line.height)
        }
        let glyph = manager.glyphIndexForCharacter(at: upstream || offset == length ? offset - 1 : offset)
        let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let x = upstream || offset == length
            ? manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).maxX
            : line.minX + manager.location(forGlyphAt: glyph).x
        return NSRect(x: x, y: line.minY, width: 0, height: line.height)
    }

    /// First offset of the second visual line: a soft wrap, with a space before it.
    private func firstWrap(in view: NSTextView) throws -> Int {
        let first = try XCTUnwrap(Self.layoutCaret(in: view, at: 0))
        let length = (view.string as NSString).length
        return try XCTUnwrap((1..<length).first { offset in
            (Self.layoutCaret(in: view, at: offset)?.maxY ?? first.maxY) < first.maxY - 1
        })
    }

    // MARK: - In process

    /// Screen coordinates are flipped about y 0: only differences matter to the rules.
    private static func accessibilityRect(_ cocoaRect: NSRect) -> CGRect {
        CGRect(x: cocoaRect.minX, y: -cocoaRect.maxY, width: cocoaRect.width, height: cocoaRect.height)
    }

    /// The corrected caret, or nil when the view is not proven to be shifted.
    private func inProcessCaret(in view: NSTextView, at offset: Int, store: ZeroLengthCaretVerdictStore) -> CGRect? {
        let probe = ZeroLengthCaretProbe(
            text: view.string as NSString, caret: offset, documentOffset: 0,
            boundsForRange: { Self.accessibilityRect(view.accessibilityFrame(for: $0)) }
        )
        return store.correctedCaretBox(
            Self.accessibilityRect(view.accessibilityFrame(for: NSRange(location: offset, length: 0))),
            probe: probe, elementKey: "view", focusChangeSequence: 1
        ).map { Self.accessibilityRect($0) }
    }

    /// Resolves the caret from a cold start and compares it with the layout manager's. Where nothing is
    /// corrected the view's own answer stands, which is only right if this macOS has no fault to undo.
    private func assertCaretMatchesLayout(
        _ view: NSTextView, at offset: Int, _ message: String, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        view.setSelectedRange(NSRange(location: offset, length: 0))
        let expected = try XCTUnwrap(Self.layoutCaret(in: view, at: offset), message, file: file, line: line)
        let caret = inProcessCaret(in: view, at: offset, store: ZeroLengthCaretVerdictStore())
            ?? view.accessibilityFrame(for: NSRange(location: offset, length: 0))
        XCTAssertEqual(caret.maxY, expected.maxY, accuracy: 0.5, "\(message): top", file: file, line: line)
        XCTAssertEqual(caret.minX, expected.minX, accuracy: 0.5, "\(message): x", file: file, line: line)
        XCTAssertEqual(caret.height, expected.height, accuracy: 0.5, "\(message): height", file: file, line: line)
    }

    func test_inProcess_everyLineStartInBothTextKits() throws {
        for engine in Engine.allCases {
            let text = "First line.\nSecond line.\n\nAfter an empty one.\n"
            let view = makeTextView(NSTextView.self, engine, text: text)

            for (offset, place) in [(0, "start of field"), (12, "after Return"), (25, "after two Returns"),
                                    (26, "after an empty line"), (46, "trailing empty line")] {
                try assertCaretMatchesLayout(view, at: offset, "\(engine), \(place)")
            }
        }
    }

    func test_inProcess_trailingReturnsTypedOneAfterAnother() throws {
        for engine in Engine.allCases {
            let view = makeTextView(NSTextView.self, engine, text: "")
            view.insertText("Dear reader,", replacementRange: NSRange(location: NSNotFound, length: 0))
            for returns in 1...3 {
                view.insertNewline(nil)
                try assertCaretMatchesLayout(view, at: 12 + returns, "\(engine), Return \(returns)")
            }
        }
    }

    func test_inProcess_looseLines() throws {
        for engine in Engine.allCases {
            let text = "First line.\nSecond line.\n"
            let multiple = makeTextView(NSTextView.self, engine, text: text) { $0.lineHeightMultiple = 1.6 }
            let spaced = makeTextView(NSTextView.self, engine, text: text) { $0.lineSpacing = 9 }

            for offset in [0, 12, 25] {
                try assertCaretMatchesLayout(multiple, at: offset, "\(engine), line height 1.6, offset \(offset)")
            }
            // The empty last line is another height here (spacing counts for one and not the other), so
            // no character speaks for it and the line queries keep it.
            for offset in [0, 12] {
                try assertCaretMatchesLayout(spaced, at: offset, "\(engine), 9pt spacing, offset \(offset)")
            }
        }
    }

    /// Zoom moves the reported box but does not scale its height, which the characters have to supply.
    func test_inProcess_magnifiedView() throws {
        for engine in Engine.allCases {
            let view = makeTextView(NSTextView.self, engine, text: "First line.\nSecond line.\n")
            let window = try XCTUnwrap(view.window)
            let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 240, height: 320))
            scrollView.allowsMagnification = true
            scrollView.documentView = view
            window.contentView?.addSubview(scrollView)
            scrollView.magnification = 1.5

            for offset in [0, 12, 25] {
                try assertCaretMatchesLayout(view, at: offset, "\(engine) at 150%, offset \(offset)")
            }
        }
    }

    func test_inProcess_tightLinesInTextKit2() throws {
        let text = "First line.\nSecond line.\n"
        let view = makeTextView(NSTextView.self, .textKit2, text: text) { $0.lineHeightMultiple = 0.75 }

        for offset in [0, 12, 25] {
            try assertCaretMatchesLayout(view, at: offset, "offset \(offset)")
        }
    }

    /// TextKit 1 answers characters on lines tighter than the font with their ink, which is taller than
    /// the caret. Undoing the shift there finds the line but puts the ghost points below the text, so
    /// none of these characters may testify.
    func test_inProcess_tightLinesInTextKit1AreLeftAlone() {
        // Ideographs alone are drawn too low on the line queries' box as well, so they appear only here.
        for (text, multiple) in Self.tightTexts + [("今日天気良好\n本日休業\n", 0.9)] {
            let view = makeTextView(NSTextView.self, .textKit1, text: text) { $0.lineHeightMultiple = multiple }

            for offset in [0, (text as NSString).length] {
                XCTAssertNil(
                    inProcessCaret(in: view, at: offset, store: ZeroLengthCaretVerdictStore()),
                    "\(text.debugDescription) at \(multiple), offset \(offset)"
                )
            }
        }
    }

    /// The same below a paragraph at the usual height, whose characters could testify for it: at the tight
    /// paragraph's start, on the empty line after it, and with what the first line proved remembered.
    func test_inProcess_aTightParagraphIsNotVouchedForByTheOneAbove() {
        let text = "First line.\nSecond line.\n"
        let view = makeTextView(NSTextView.self, .textKit1, text: text)
        let tight = NSMutableParagraphStyle()
        tight.lineHeightMultiple = 0.8
        view.textStorage?.addAttribute(.paragraphStyle, value: tight, range: NSRange(location: 12, length: 13))
        view.typingAttributes[.paragraphStyle] = tight

        let store = ZeroLengthCaretVerdictStore()
        _ = inProcessCaret(in: view, at: 0, store: store)

        for offset in [12, 25] {
            XCTAssertNil(inProcessCaret(in: view, at: offset, store: store), "offset \(offset), after the first line")
            XCTAssertNil(inProcessCaret(in: view, at: offset, store: ZeroLengthCaretVerdictStore()), "offset \(offset), cold")
        }
    }

    /// Emoji answer a box of their own rather than one shared with their neighbours, and ideographs one
    /// that can start exactly at the line's top edge.
    private static let tightTexts: [(String, CGFloat)] = [
        ("Sounds good \u{1F44D}\nSee you then \u{1F389}\n", 0.8),
        ("今日は良い天気\nそうですね\n", 0.8),
        ("今日は良い天気\nそうですね\n", 0.9)
    ]

    /// The host without the fault: nothing is corrected, wrapped lines included.
    func test_inProcess_aViewWithoutTheFaultIsLeftAlone() {
        for engine in Engine.allCases {
            let view = makeTextView(HonestTextView.self, engine, text: Self.paragraph + "\nSecond line.\n")

            for offset in 0...(view.string as NSString).length {
                view.setSelectedRange(NSRange(location: offset, length: 0))
                XCTAssertNil(
                    inProcessCaret(in: view, at: offset, store: ZeroLengthCaretVerdictStore()), "\(engine), offset \(offset)"
                )
            }
        }
    }

    /// Nothing visible to ask about and nothing learned before: no answer, rather than a guess.
    func test_inProcess_anEmptyViewIsNotGuessedAt() {
        for engine in Engine.allCases {
            let view = makeTextView(NSTextView.self, engine, text: "")

            XCTAssertNil(inProcessCaret(in: view, at: 0, store: ZeroLengthCaretVerdictStore()), "\(engine)")
        }
    }

    // MARK: - Through the Accessibility service

    /// The view's element, found through this process's own Accessibility tree.
    private func element(for view: NSTextView) throws -> AXUIElement {
        let window = try XCTUnwrap(view.window)
        let identifier = view.accessibilityIdentifier()
        // Invisible and click-through; the service only lists windows that are ordered in.
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        window.makeFirstResponder(view)

        func find(under element: AXUIElement, depth: Int) -> AXUIElement? {
            if AXHelper.accessibilityIdentifier(of: element) == identifier { return element }
            guard depth < 6 else { return nil }
            return AXHelper.childElements(of: element).lazy.compactMap { find(under: $0, depth: depth + 1) }.first
        }
        let application = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            if let element = find(under: application, depth: 0) { return element }
        }
        throw XCTSkip("Self-process Accessibility is unavailable in this environment")
    }

    private func resolvedCaret(
        _ element: AXUIElement, in view: NSTextView, at offset: Int, verdicts: ZeroLengthCaretVerdictStore?
    ) throws -> CaretGeometryResult {
        try XCTUnwrap(
            AXTextGeometryResolver().resolveCaretRect(
                for: element, selection: NSRange(location: offset, length: 0),
                supportsBoundsForRange: true, supportsFrame: true,
                cocoaAnchorFrame: AXTextGeometryResolver().resolveInputFrameRect(for: element),
                textValue: view.string, supportsLineQueries: true, zeroLengthVerdicts: verdicts
            )
        )
    }

    func test_throughAccessibility_caretStandsOnItsLineAndIsExact() throws {
        for engine in Engine.allCases {
            let view = makeTextView(NSTextView.self, engine, text: "First line.\nSecond line.\n\n")
            let element = try element(for: view)
            let store = ZeroLengthCaretVerdictStore()

            for offset in [0, 12, 25, 26] {
                view.setSelectedRange(NSRange(location: offset, length: 0))
                let expected = try XCTUnwrap(Self.layoutCaret(in: view, at: offset))
                let caret = try resolvedCaret(element, in: view, at: offset, verdicts: store)

                XCTAssertEqual(caret.rect.maxY, expected.maxY, accuracy: 0.5, "\(engine), offset \(offset)")
                XCTAssertEqual(caret.rect.minX, expected.minX, accuracy: 0.5, "\(engine), offset \(offset)")
                XCTAssertEqual(caret.quality, .exact, "\(engine), offset \(offset)")
                XCTAssertEqual(caret.rect.height, expected.height, accuracy: 0.5, "\(engine), offset \(offset)")
            }
        }
    }

    /// At a soft wrap one offset has two carets, and only the selection's affinity says which one is
    /// painted. Spaces typed past a full line have no width, so the previous character cannot place
    /// this caret and the zero-length answer has to.
    func test_throughAccessibility_spacesPastTheEndOfAWrappedLine() throws {
        for engine in Engine.allCases {
            let view = makeTextView(NSTextView.self, engine, text: Self.paragraph)
            let wrap = try firstWrap(in: view)
            view.insertText("     ", replacementRange: NSRange(location: wrap, length: 0))
            let element = try element(for: view)
            let offset = wrap + 5
            view.setSelectedRange(NSRange(location: offset, length: 0), affinity: .upstream, stillSelecting: false)

            let expected = try XCTUnwrap(Self.layoutCaret(in: view, at: 0))
            let caret = try resolvedCaret(element, in: view, at: offset, verdicts: ZeroLengthCaretVerdictStore())

            XCTAssertEqual(caret.rect.maxY, expected.maxY, accuracy: 0.5, "\(engine)")
        }
    }

    /// The whole focus path, for the caret Return leaves at the end of a TextKit 1 view. The host names
    /// no line for it, so without a witness it is only `.estimated` and the ghost becomes a card. That is
    /// also what the first refresh answers, which only takes note of the field.
    func test_throughAccessibility_snapshotAfterReturnHasAnExactCaret() throws {
        let view = makeTextView(NSTextView.self, .textKit1, text: "Dear reader,\n")
        let element = try element(for: view)
        view.setSelectedRange(NSRange(location: 13, length: 0))

        let resolver = FocusSnapshotResolver()
        let snapshots = (0..<2).map { _ in
            resolver.resolveSnapshot(
                focusedElement: element, application: NSRunningApplication.current, focusChangeSequence: 7
            )
        }

        let context = try XCTUnwrap(snapshots[1].context)
        let expected = try XCTUnwrap(Self.layoutCaret(in: view, at: 13))
        XCTAssertEqual(context.caretQuality, .exact)
        XCTAssertEqual(context.caretRect.maxY, expected.maxY, accuracy: 0.5)
    }

    /// The ghost sits on a baseline measured from the caret box, so a box on the right line can still
    /// put it too low. On tight TextKit 1 lines the line queries give the taller box the text is drawn in.
    /// Only the first line is checked: for the last one before a trailing newline they answer two lines.
    func test_throughAccessibility_tightTextKit1LineKeepsTheGhostOnItsBaseline() throws {
        for (text, multiple) in Self.tightTexts {
            let view = makeTextView(NSTextView.self, .textKit1, text: text) { $0.lineHeightMultiple = multiple }
            let element = try element(for: view)
            view.setSelectedRange(NSRange(location: 0, length: 0))

            let caret = try resolvedCaret(element, in: view, at: 0, verdicts: ZeroLengthCaretVerdictStore())
            let ghostBaseline = caret.rect.maxY - GhostBaselinePolicy.baselineOffsetFromTop(
                font: .systemFont(ofSize: 14), boxHeight: caret.rect.height, renderer: .textKit
            )

            let manager = try XCTUnwrap(view.layoutManager)
            let line = manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
            let baseline = NSRect(
                x: 0, y: view.textContainerOrigin.y + line.minY + manager.location(forGlyphAt: 0).y, width: 0, height: 0
            )
            let expected = try XCTUnwrap(view.window).convertToScreen(view.convert(baseline, to: nil)).minY
            XCTAssertEqual(ghostBaseline, expected, accuracy: 1, "\(text.debugDescription) at \(multiple)")
        }
    }

    /// Ordinary typing keeps its single query: the character before the caret answers first.
    func test_throughAccessibility_ordinaryCaretStillUsesThePreviousCharacter() throws {
        let view = makeTextView(NSTextView.self, .textKit2, text: "First line.")
        let element = try element(for: view)

        let caret = try resolvedCaret(element, in: view, at: 5, verdicts: ZeroLengthCaretVerdictStore())

        XCTAssertEqual(caret.sourceDetail, .previousCharacter)
    }

    /// A view that already corrects itself keeps the line queries, which own its line box.
    func test_throughAccessibility_aViewWithoutTheFaultKeepsTheLineQueries() throws {
        let view = makeTextView(HonestTextView.self, .textKit2, text: "First line.\nSecond line.")
        let element = try element(for: view)

        let caret = try resolvedCaret(element, in: view, at: 12, verdicts: ZeroLengthCaretVerdictStore())

        XCTAssertEqual(caret.sourceDetail, .zeroLengthWithLine)
    }

    /// Without a store (a web field, a geometry-only descendant) the line queries answer as before.
    func test_throughAccessibility_withoutAStoreTheLineQueriesAnswer() throws {
        let view = makeTextView(NSTextView.self, .textKit2, text: "First line.\nSecond line.")
        let element = try element(for: view)

        let caret = try resolvedCaret(element, in: view, at: 12, verdicts: nil)

        XCTAssertEqual(caret.sourceDetail, .zeroLengthWithLine)
    }
}
