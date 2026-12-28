import XCTest
@testable import Cotabby

/// Tests the caret-windowed text assembly behind `FocusSnapshotResolver.nativeTextWindow`, with the
/// host's `AXStringForRange` replaced by a closure over a plain string.
///
/// The regression guarded here is an empty Catalyst field (WhatsApp's composer): it answers every
/// string read with `kAXErrorNoValue`, so asking it for the empty range before the caret failed the
/// window and left the field unsupported, with no ghost and no field icon until the first keystroke.
@MainActor
final class NativeTextWindowTests: XCTestCase {
    /// A host that reads `text`, or a Catalyst-style host that has no value at all when `text` is nil.
    private func reader(_ text: String?, log: @escaping (NSRange) -> Void = { _ in }) -> (NSRange) -> String? {
        { range in
            log(range)
            guard let text else { return nil }
            return (text as NSString).substring(with: range)
        }
    }

    func testEmptyFieldWhoseHostHasNoValueIsAnEmptyWindowWithoutAskingTheHost() throws {
        var reads: [NSRange] = []
        let window = try XCTUnwrap(FocusSnapshotResolver.windowedTextSelection(
            selection: NSRange(location: 0, length: 0),
            documentLength: 0,
            contextWindow: 2_000,
            readRange: reader(nil) { reads.append($0) }
        ))

        XCTAssertEqual(window.text, "")
        XCTAssertEqual(window.selection, NSRange(location: 0, length: 0))
        XCTAssertEqual(reads, [], "a zero-length range is the empty string and is never asked of the host")
    }

    func testCaretAtTheStartOfTextReadsOnlyTheTextAfterIt() throws {
        var reads: [NSRange] = []
        let window = try XCTUnwrap(FocusSnapshotResolver.windowedTextSelection(
            selection: NSRange(location: 0, length: 0),
            documentLength: 5,
            contextWindow: 2_000,
            readRange: reader("hello") { reads.append($0) }
        ))

        XCTAssertEqual(window.text, "hello")
        XCTAssertEqual(window.selection, NSRange(location: 0, length: 0))
        XCTAssertEqual(reads, [NSRange(location: 0, length: 5)])
    }

    func testWindowIsBoundedAroundTheSelection() throws {
        let window = try XCTUnwrap(FocusSnapshotResolver.windowedTextSelection(
            selection: NSRange(location: 6, length: 2),
            documentLength: 12,
            contextWindow: 3,
            readRange: reader("abcdefghijkl")
        ))

        XCTAssertEqual(window.text, "defghijk")
        XCTAssertEqual(window.selection, NSRange(location: 3, length: 2))
    }

    func testWindowFrontHoldsWhileTypingInALongDocument() throws {
        // Distinct words, so two different fronts cannot render the same text.
        let document = (0..<2_000).map { "w\($0)" }.joined(separator: " ") as NSString
        var fronts = Set<String>()
        for caret in 1_000..<1_040 {
            let window = try XCTUnwrap(FocusSnapshotResolver.windowedTextSelection(
                selection: NSRange(location: caret, length: 0),
                documentLength: document.length,
                contextWindow: 400,
                readRange: { document.substring(with: $0) }
            ))
            XCTAssertGreaterThanOrEqual(window.selection.location, 400)
            XCTAssertLessThan(window.selection.location, 450)
            fronts.insert(String(window.text.prefix(32)))
        }
        XCTAssertEqual(fronts.count, 1, "typing at the caret must not move the captured window's front")
    }

    func testDeletingBackOverAStepRestoresTheEarlierFront() throws {
        let document = (0..<400).map { "w\($0)" }.joined(separator: " ") as NSString
        func front(caret: Int) throws -> Int {
            let window = try XCTUnwrap(FocusSnapshotResolver.windowedTextSelection(
                selection: NSRange(location: caret, length: 0),
                documentLength: document.length,
                contextWindow: 400,
                readRange: { document.substring(with: $0) }
            ))
            let start = caret - window.selection.location
            // The text and the caret must describe the same place in the document on both sides.
            XCTAssertEqual(
                (window.text as NSString).substring(to: window.selection.location),
                document.substring(with: NSRange(location: start, length: caret - start))
            )
            return start
        }
        // A 400-unit window steps by 50, so its front first moves when the caret reaches 450.
        for (caret, expected) in [(448, 0), (449, 0), (450, 50), (451, 50), (450, 50), (449, 0), (448, 0)] {
            XCTAssertEqual(try front(caret: caret), expected, "caret \(caret)")
        }
    }

    func testFrontInsideAnEmojiKeepsTheCaretOnTheSameText() throws {
        // The front lands on the emoji's second UTF-16 unit. Hosts answer such a range with half a
        // character; what matters is that the caret still sits right after the text typed before it.
        let document = (String(repeating: "a", count: 49) + "😀" + String(repeating: "b", count: 399) + "typed|rest") as NSString
        let caret = document.range(of: "|").location
        let window = try XCTUnwrap(FocusSnapshotResolver.windowedTextSelection(
            selection: NSRange(location: caret, length: 0),
            documentLength: document.length,
            contextWindow: 400,
            readRange: { document.substring(with: $0) }
        ))

        XCTAssertEqual(window.selection.location, caret - 50)
        let text = window.text as NSString
        XCTAssertTrue(text.substring(to: window.selection.location).hasSuffix("btyped"))
        XCTAssertEqual(text.substring(from: window.selection.location), "|rest")
    }

    func testFailedReadBeforeTheCaretFallsBackToTheFullValue() {
        XCTAssertNil(FocusSnapshotResolver.windowedTextSelection(
            selection: NSRange(location: 3, length: 0),
            documentLength: 5,
            contextWindow: 2_000,
            readRange: reader(nil)
        ))
    }

    func testFailedReadAfterTheCaretKeepsTheWindowWithoutTrailingText() throws {
        let window = try XCTUnwrap(FocusSnapshotResolver.windowedTextSelection(
            selection: NSRange(location: 3, length: 0),
            documentLength: 5,
            contextWindow: 2_000,
            readRange: { range in range.location == 0 ? "hel" : nil }
        ))

        XCTAssertEqual(window.text, "hel")
        XCTAssertEqual(window.selection, NSRange(location: 3, length: 0))
    }
}
