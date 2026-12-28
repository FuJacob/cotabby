import XCTest
@testable import Cotabby

/// `TerminalScreenTextMapper`: a cursor row counted from the lowest inked row, and its column, to an
/// offset in the tail of a terminal's text.
final class TerminalScreenTextMapperTests: XCTestCase {
    // Shaped like the measured Claude Code screen in Ghostty: the prompt, then a rule and two
    // status lines, then blank rows the screen shows but the text may or may not end with.
    private let tail = "…older output\n⏺ Answer\n────\n❯ git che\n────\n  status line\n  permissions\n\n"

    func testCursorLineIsCountedUpFromTheLastInkedLine() throws {
        let offset = try XCTUnwrap(TerminalScreenTextMapper.caretOffset(in: tail, isCompleteText: false, rowsAboveLastInk: 3, column: 9))
        XCTAssertEqual((tail as NSString).substring(to: offset).components(separatedBy: "\n").last, "❯ git che")
    }

    func testColumnPastTheLineEndClampsToIt() throws {
        let offset = try XCTUnwrap(TerminalScreenTextMapper.caretOffset(in: tail, isCompleteText: false, rowsAboveLastInk: 3, column: 40))
        XCTAssertEqual((tail as NSString).substring(to: offset).components(separatedBy: "\n").last, "❯ git che")
    }

    func testTheCutFirstLineAndBlankTailsAreNoAnswer() {
        XCTAssertNil(TerminalScreenTextMapper.caretOffset(in: tail, isCompleteText: false, rowsAboveLastInk: 6, column: 0), "first line may be cut")
        XCTAssertNil(TerminalScreenTextMapper.caretOffset(in: "\n  \n", isCompleteText: true, rowsAboveLastInk: 0, column: 0))
    }

    func testAPromptOnTheVeryFirstLineNeedsTheWholeText() {
        let fresh = "$ ab\n"
        XCTAssertEqual(
            TerminalScreenTextMapper.caretOffset(in: fresh, isCompleteText: true, rowsAboveLastInk: 0, column: 4), 4
        )
        XCTAssertNil(TerminalScreenTextMapper.caretOffset(in: fresh, isCompleteText: false, rowsAboveLastInk: 0, column: 4))
    }

    /// Two-cell and zero-width characters make a screen column stop counting characters.
    func testAWideOrCombiningCharacterBeforeTheCursorIsNoAnswer() {
        func offset(_ line: String, column: Int) -> Int? {
            TerminalScreenTextMapper.caretOffset(in: "old\n" + line, isCompleteText: false, rowsAboveLastInk: 0, column: column)
        }
        XCTAssertNil(offset("❯ 中ab", column: 5), "between a and b on screen, after b in the text")
        XCTAssertNil(offset("❯ 🚀 ab", column: 5))
        XCTAssertNil(offset("❯ ✅ ab", column: 5), "an emoji inside the Basic Multilingual Plane")
        XCTAssertNil(offset("❯ e\u{301}ab", column: 4), "a combining accent takes no cell")
        XCTAssertEqual(offset("❯ ab 中", column: 4), 8, "a wide character after the cursor moves nothing")
        XCTAssertEqual(offset("➜ ~/\u{E9} \u{E0B0} ab", column: 10), 14, "prompt symbols take one cell")
    }
}
