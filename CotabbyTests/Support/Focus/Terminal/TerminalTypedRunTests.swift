import CoreGraphics
import XCTest
@testable import Cotabby

/// `TerminalTypedRun`: what is known to be on the line, from the keys alone.
final class TerminalTypedRunTests: XCTestCase {
    private func run(_ edits: [TerminalTypedRun.Edit]) -> TerminalTypedRun {
        var run = TerminalTypedRun()
        edits.forEach { run.apply($0) }
        return run
    }

    private func edit(_ characters: String, keyCode: CGKeyCode = 0, flags: CGEventFlags = [], isTextMutation: Bool = true) -> TerminalTypedRun.Edit {
        TerminalTypedRun.edit(isTextMutation: isTextMutation, keyCode: keyCode, characters: characters, flags: flags)
    }

    func test_typingAndBackspaceFollowTheLine() {
        XCTAssertEqual(run([edit("g"), edit("i"), edit("r"), edit("\u{7F}", keyCode: 51), edit("t"), edit(" ")]).text, "git ")
        XCTAssertEqual(run([edit("a"), edit("\u{7F}", keyCode: 51), edit("\u{7F}", keyCode: 51)]).text, "")
        XCTAssertEqual(edit("É", flags: .maskShift), .append("É"))
    }

    func test_onlyTheEndOfALongLineIsKept() {
        XCTAssertEqual(run([.append(String(repeating: "x", count: 1200) + "end")]).text.count, TerminalTypedRun.maximumLength)
    }

    /// What these do to the line depends on the shell, so nothing typed before them counts any more.
    func test_keysWithAnUnknownEffectEmptyTheRun() {
        let unknown = [
            edit("\u{F702}", keyCode: 123, isTextMutation: false),      // left arrow
            edit("\t", keyCode: 48), edit("\r", keyCode: 36),
            edit("c", flags: .maskControl), edit("v", flags: .maskCommand),
            edit("\u{7F}", keyCode: 51, flags: .maskAlternate),          // Option-Backspace: a whole word
            edit("\u{F728}", keyCode: 117),                               // forward delete
            edit("")                                                      // a dead key
        ]
        for (index, edit) in unknown.enumerated() {
            XCTAssertEqual(edit, .unknown, "key \(index)")
            XCTAssertEqual(run([.append("git status"), edit]).text, "")
        }
    }

    func test_aFewLettersProveNothing() {
        XCTAssertFalse(run([.append("gi")]).identifiesLine)
        XCTAssertFalse(run([.append("y  ")]).identifiesLine, "an answer to a prompt, and blanks")
        XCTAssertTrue(run([.append("git")]).identifiesLine)
        XCTAssertTrue(run([.append("ls ")]).identifiesLine)
    }

    func test_insertedTextIsFollowedLikeTyping() {
        XCTAssertEqual(run([.append("git "), TerminalTypedRun.edit(inserting: "status")]).text, "git status")
        XCTAssertEqual(TerminalTypedRun.edit(inserting: "a\nb"), .unknown)
    }
}
