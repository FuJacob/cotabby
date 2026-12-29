import XCTest
@testable import Cotabby

/// `TerminalScreenTextMapper`: from a cursor's cell to the one line of the terminal's text it stands
/// on, or to a refusal when any step would be a guess.
final class TerminalScreenTextMapperTests: XCTestCase {
    private typealias Refusal = TerminalScreenTextMapper.Refusal

    private func map(
        _ text: String, columns: Int = 40, column: Int, rowsAboveLastInk: Int = 0, typed: String, isCompleteText: Bool = true
    ) -> Result<TerminalCaretLine, Refusal> {
        TerminalScreenTextMapper.caretLine(
            in: text, isCompleteText: isCompleteText,
            cursor: TerminalCursorCell(column: column, columns: columns, rowsAboveLastInk: rowsAboveLastInk),
            typedRun: typed
        ).map(\.line)
    }

    private func line(_ before: String, _ after: String = "") -> Result<TerminalCaretLine, Refusal> {
        .success(TerminalCaretLine(before: before, after: after))
    }

    // MARK: - Only the caret's own line

    func test_onlyTheLineAtTheCursorIsGivenBack() {
        let text = "export TOKEN=abc123\n$ make\nerror: secret.txt\n$ git che\n"
        XCTAssertEqual(map(text, column: 9, typed: "git che"), line("$ git che"))
    }

    func test_statusLinesBelowTheCursorAreCountedAndLeftOut() {
        let text = "● Answer\n────\n> git che\n────\n  status line\n  permissions\n\n"
        XCTAssertEqual(map(text, column: 9, rowsAboveLastInk: 3, typed: "git che"), line("> git che"))
    }

    func test_theStartOfTheLineIsReported() throws {
        let text = "🚀 old\n$ git che"
        let found = try TerminalScreenTextMapper.caretLine(
            in: text, isCompleteText: true, cursor: TerminalCursorCell(column: 9, columns: 40, rowsAboveLastInk: 0),
            typedRun: "git che"
        ).get()
        XCTAssertEqual((text as NSString).substring(from: found.start), "$ git che")
    }

    // MARK: - Stale text

    /// The terminal still answers with the text from before the last key.
    func test_gitSReadAsGitIsRefused() {
        XCTAssertEqual(map("$ git ", column: 7, typed: "git s"), .failure(.notWhatWasTyped))
        XCTAssertEqual(map("$ git ", column: 6, typed: "git s"), .failure(.notWhatWasTyped))
        XCTAssertEqual(map("$ git s", column: 7, typed: "git s"), line("$ git s"))
    }

    // MARK: - Wrapped lines

    func test_aWrappedLineIsOneLineOverSeveralRows() {
        // 10 columns: "$ echo one" / " two three" / " fo".
        let text = "old\n$ echo one two three fo"
        XCTAssertEqual(map(text, columns: 10, column: 3, typed: "three fo"), line("$ echo one two three fo"))
    }

    func test_wrappedLinesBelowTheCursorTakeAllTheirRows() {
        // Three rows of output under the prompt, not one.
        let text = "old\n$ git che\n" + String(repeating: "y", count: 25)
        XCTAssertEqual(map(text, columns: 10, column: 9, rowsAboveLastInk: 3, typed: "git che"), line("$ git che"))
        XCTAssertEqual(
            map(text, columns: 10, column: 9, rowsAboveLastInk: 1, typed: "git che"), .failure(.occupiedCell),
            "a row of the wrapped output"
        )
    }

    func test_aLineThatExactlyFillsItsRowsIsRefused() {
        XCTAssertEqual(
            map("$ git che\n" + String(repeating: "y", count: 20), columns: 10, column: 9, rowsAboveLastInk: 2, typed: "git che"),
            .failure(.fullRows)
        )
    }

    // MARK: - Uncertain widths

    func test_wideCombiningAndEmojiCharactersOnTheRowsThatMatterAreRefused() {
        for typed in ["中ab", "🚀 ab", "✅ ab", "e\u{301}ab", "a\u{200D}ab", "한ab", "ｆab"] {
            XCTAssertEqual(map("old\n$ \(typed)", column: 6, typed: "ab"), .failure(.uncertainWidth), typed)
            XCTAssertEqual(
                map("$ git che\n\(typed)", column: 9, rowsAboveLastInk: 1, typed: "git che"), .failure(.uncertainWidth),
                "\(typed) below the cursor"
            )
        }
    }

    func test_emojiAboveTheCursorsLineChangeNothing() {
        let text = String(repeating: "🚀 中文 done\n", count: 50) + "$ git che"
        XCTAssertEqual(map(text, column: 9, typed: "git che"), line("$ git che"))
    }

    func test_promptSymbolsAndAccentsTakeOneCell() {
        XCTAssertEqual(map("➜ ~/\u{E9} \u{E0B0} abc", column: 11, typed: "abc"), line("➜ ~/\u{E9} \u{E0B0} abc"))
    }

    // MARK: - Not enough to know

    func test_aLineThatMayBeCutIsRefused() {
        XCTAssertEqual(map("$ git che", column: 9, typed: "git che", isCompleteText: false), .failure(.cutLine))
        XCTAssertEqual(map("it che\n$ git che", column: 9, typed: "git che", isCompleteText: false), line("$ git che"))
    }

    func test_aBlankScreenAndACursorAboveTheTextAreRefused() {
        XCTAssertEqual(map("\n  \n", column: 0, typed: "abc"), .failure(.noText))
        XCTAssertEqual(map("$ git che", column: 9, rowsAboveLastInk: 4, typed: "git che"), .failure(.noText))
    }

    func test_aCursorOnACharacterIsRefused() {
        // zsh-autosuggestions paints the rest of the command after the cursor; a glyph taken for a
        // cursor stands on itself.
        XCTAssertEqual(map("$ git checkout", column: 9, typed: "git che"), .failure(.occupiedCell))
    }

    func test_spacesTheTextDroppedAreFilledIn() {
        XCTAssertEqual(map("$ git", column: 7, typed: "git  "), line("$ git  "))
    }

    // MARK: - Other text on the same row

    func test_otherPanesAndTheRightPromptAreLeftOut() {
        XCTAssertEqual(
            map("api key: 42 │ $ git che    │ log line", columns: 60, column: 23, typed: "git che"), line(" $ git che", "    ")
        )
        XCTAssertEqual(
            map("$ git che                     12:30:05", columns: 60, column: 9, typed: "git che"), line("$ git che")
        )
        XCTAssertEqual(
            map("left pane output          $ git che", columns: 60, column: 35, typed: "git che"), line("$ git che")
        )
    }

    // MARK: - Passwords

    func test_passwordPromptsAreRefused() {
        for prompt in [
            "root@host's password:", "[sudo] password for me:", "Enter passphrase for key '/x':", "PASSWORD:",
            "New Password: ", "Passwd:"
        ] {
            let text = "$ ssh host\n\(prompt)abc"
            XCTAssertEqual(
                map(text, columns: 80, column: prompt.count + 3, typed: "abc"), .failure(.passwordPrompt), prompt
            )
        }
        XCTAssertEqual(map("$ cat password", column: 14, typed: "password"), line("$ cat password"), "a word, not a prompt")
        XCTAssertEqual(map("Password:          abc", column: 22, typed: "abc"), .failure(.passwordPrompt), "across a gap")
    }
}
