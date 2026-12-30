import XCTest
@testable import Cotabby

/// `TerminalScreenTextMapper`: from a cursor's cell to what the user typed in front of it, or to a
/// refusal when any step would be a guess.
final class TerminalScreenTextMapperTests: XCTestCase {
    private typealias Refusal = TerminalScreenTextMapper.Refusal

    private func map(
        _ text: String, columns: Int = 40, column: Int, rowsAboveLastInk: Int = 0, typed: String, isCompleteText: Bool = true
    ) -> Result<String, Refusal> {
        TerminalScreenTextMapper.typedText(
            in: text, isCompleteText: isCompleteText,
            cursor: TerminalCursorCell(column: column, columns: columns, rowsAboveLastInk: rowsAboveLastInk),
            typedRun: typed
        ).map(\.text)
    }

    // MARK: - Only what was typed

    func test_onlyTheTypedTextIsGivenBack() {
        let text = "export TOKEN=abc123\n$ make\nerror: secret.txt\n$ git che\n"
        XCTAssertEqual(map(text, column: 9, typed: "git che"), .success("git che"))
    }

    func test_statusLinesBelowTheCursorAreCountedAndLeftOut() {
        let text = "● Answer\n────\n> git che\n────\n  status line\n  permissions\n\n"
        XCTAssertEqual(map(text, column: 9, rowsAboveLastInk: 3, typed: "git che"), .success("git che"))
    }

    func test_theStartOfTheLineIsReported() throws {
        let text = "🚀 old\n$ git che"
        let found = try TerminalScreenTextMapper.typedText(
            in: text, isCompleteText: true, cursor: TerminalCursorCell(column: 9, columns: 40, rowsAboveLastInk: 0),
            typedRun: "git che"
        ).get()
        XCTAssertEqual((text as NSString).substring(from: found.lineStart), "$ git che")
    }

    // MARK: - Stale text

    /// The terminal still answers with the text from before the last key.
    func test_gitSReadAsGitIsRefused() {
        XCTAssertEqual(map("$ git ", column: 7, typed: "git s"), .failure(.notWhatWasTyped))
        XCTAssertEqual(map("$ git ", column: 6, typed: "git s"), .failure(.notWhatWasTyped))
        XCTAssertEqual(map("$ git s", column: 7, typed: "git s"), .success("git s"))
    }

    // MARK: - Wrapped lines

    func test_aWrappedLineIsOneLineOverSeveralRows() {
        // 10 columns: "$ echo one" / " two three" / " fo".
        let text = "old\n$ echo one two three fo"
        XCTAssertEqual(map(text, columns: 10, column: 3, typed: "echo one two three fo"), .success("echo one two three fo"))
    }

    func test_wrappedLinesBelowTheCursorTakeAllTheirRows() {
        // Three rows of output under the prompt, not one.
        let text = "old\n$ git che\n" + String(repeating: "y", count: 25)
        XCTAssertEqual(map(text, columns: 10, column: 9, rowsAboveLastInk: 3, typed: "git che"), .success("git che"))
        XCTAssertEqual(
            map(text, columns: 10, column: 9, rowsAboveLastInk: 1, typed: "git che"), .failure(.textAfterCursor),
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
        XCTAssertEqual(map(text, column: 9, typed: "git che"), .success("git che"))
    }

    func test_promptSymbolsAndAccentsTakeOneCell() {
        XCTAssertEqual(map("➜ ~/\u{E9} \u{E0B0} abc", column: 11, typed: "abc"), .success("abc"))
    }

    // MARK: - Not enough to know

    func test_aLineThatMayBeCutIsRefused() {
        XCTAssertEqual(map("$ git che", column: 9, typed: "git che", isCompleteText: false), .failure(.cutLine))
        XCTAssertEqual(map("it che\n$ git che", column: 9, typed: "git che", isCompleteText: false), .success("git che"))
    }

    func test_aBlankScreenAndACursorAboveTheTextAreRefused() {
        XCTAssertEqual(map("\n  \n", column: 0, typed: "abc"), .failure(.noText))
        XCTAssertEqual(map("$ git che", column: 9, rowsAboveLastInk: 4, typed: "git che"), .failure(.noText))
    }

    func test_aCursorOnACharacterIsRefused() {
        // zsh-autosuggestions paints the rest of the command after the cursor; a glyph taken for a
        // cursor stands on itself.
        XCTAssertEqual(map("$ git checkout", column: 9, typed: "git che"), .failure(.textAfterCursor))
    }

    func test_spacesTheTextDroppedAreFilledIn() {
        XCTAssertEqual(map("$ git", column: 7, typed: "git  "), .success("git  "))
    }

    /// Tab completion and a recalled command put text on the line that no key spelled out.
    func test_typedTextThatContinuesAnUntypedWordIsRefused() {
        XCTAssertEqual(map("$ cd Documents/pro", column: 18, typed: "pro"), .failure(.startsInsideWord))
        XCTAssertEqual(map("$ cd Documents pro", column: 18, typed: "pro"), .success("pro"))
        XCTAssertEqual(map("$ cd Documents pro", column: 18, typed: " pro"), .success(" pro"))
    }

    /// A program that breaks its input into rows by itself keeps only the end of the text on this one.
    func test_aLongTextNeedsOnlyItsEndOnTheRow() {
        let typed = "please look at the failing test and tell me why it fails"
        XCTAssertEqual(
            map("> please look at the failing test\n  and tell me why it fails", column: 26, typed: typed),
            .success(" and tell me why it fails")
        )
        XCTAssertEqual(map("> why it fails", column: 14, typed: typed), .failure(.notWhatWasTyped), "too little to be sure")
    }

    // MARK: - Other windows on the same row

    /// A screen as /usr/bin/vim painted it in 60 columns, with the cursor's row and column.
    private struct VimScreen {
        let name: String
        let row: Int
        let column: Int
        let typed: String
        let expected: Result<String, Refusal>
        let screen: String
    }

    /// Two or three files side by side, the user typing in one. The other's text is on the same row, and
    /// it must not come along on either side, whatever divides the windows. No caret is fine.
    func test_vimWindowsBesideTheTypedTextStayOutOfIt() {
        for vim in Self.vimScreens {
            let rowsBelow = vim.screen.components(separatedBy: "\n").count - 1 - vim.row
            XCTAssertEqual(
                map(vim.screen, columns: 60, column: vim.column, rowsAboveLastInk: rowsBelow, typed: vim.typed), vim.expected, vim.name
            )
        }
    }

    func test_textCloseToTheRightOfTheCursorIsRefused() {
        let typed = "the meeting is about wor"
        XCTAssertEqual(map("\(typed)      |AWS_SECRET=abcd1234", columns: 60, column: 24, typed: typed), .failure(.textAfterCursor))
        XCTAssertEqual(map("\(typed)       AWS_SECRET=abcd1234", columns: 60, column: 24, typed: typed), .failure(.textAfterCursor))
        // Farther away it is another window or a clock. It is left out like everything else.
        XCTAssertEqual(map("\(typed)                12:30:05", columns: 60, column: 24, typed: typed), .success(typed))
    }

    func test_shellPipesAreText() {
        XCTAssertEqual(map("$ cat a | grep b", column: 16, typed: "cat a | grep b"), .success("cat a | grep b"))
        XCTAssertEqual(map("$ cat a | wc -l\n12\n$ cat b | wc", column: 12, typed: "cat b | wc"), .success("cat b | wc"))
        XCTAssertEqual(map("$ cat a | wc -l\n$ cat b | wc", column: 12, typed: "cat b | wc"), .success("cat b | wc"), "the same column twice")
        XCTAssertEqual(map("$ cat a |grep", column: 13, typed: "grep"), .success("grep"))
    }

    // MARK: - Secrets

    func test_aSecretPromptInFrontIsRefusedAndTypedWordsAreNot() {
        XCTAssertEqual(map("$ aws configure\nAWS Secret Access Key [None]: abc", column: 33, typed: "abc"), .failure(.secretPrompt))
        XCTAssertEqual(map("Enter your token:\n> abc", column: 5, typed: "abc"), .failure(.secretPrompt), "asked one line above")
        for typed in ["git commit -m \"add token parser\"", "code .", "cat password"] {
            XCTAssertEqual(map("$ \(typed)", columns: 80, column: typed.count + 2, typed: typed), .success(typed))
        }
    }
}

extension TerminalScreenTextMapperTests {
    private static let vimScreens = [
            VimScreen(
                name: "right window", row: 1, column: 40, typed: "hello wor",
                expected: .success("hello wor"), screen: """
            Ann Smith 555-0142 private    |first line
            Bob Miller 555-0117 private no|hello wor
            te                            |last line
            MODE=dev                      |~
            ~                             |~
            ~                             |~
            ~                             |~
            ~                             |~
            people.txt                     notes.txt [+]
            -- INSERT --
            """
            ),
            VimScreen(
                name: "a blank for a rule", row: 1, column: 40, typed: "hello wor",
                expected: .success("hello wor"), screen: """
            Ann Smith 555-0142 private     first line
            Bob Miller 555-0117 private no hello wor
            te                             last line
            MODE=dev                       ~
            ~                              ~
            ~                              ~
            ~                              ~
            ~                              ~
            people.txt                     notes.txt [+]
            -- INSERT --
            """
            ),
            VimScreen(
                name: "first row of a window", row: 0, column: 40, typed: "hello wor",
                expected: .success("hello wor"), screen: """
            Ann Smith 555-0142 private    |hello wor
            Bob Miller 555-0117 private no|first line
            te                            |
            MODE=dev                      |last line
            ~                             |~
            ~                             |~
            ~                             |~
            ~                             |~
            people.txt                     notes.txt [+]
            -- INSERT --
            """
            ),
            VimScreen(
                name: "middle of three", row: 1, column: 30, typed: "hello wor",
                expected: .failure(.fullRows), screen: """
            Ann Smith 555-0142 p|first line          |GET /a?token=LEAK1
            rivate              |hello wor           |GET /b?token=LEAK2
            Bob Miller 555-0117 |last line           |GET /c
            private note        |~                   |~
            MODE=dev            |~                   |~
            ~                   |~                   |~
            ~                   |~                   |~
            ~                   |~                   |~
            people.txt           notes.txt [+]        log.txt
            -- INSERT --
            """
            ),
            VimScreen(
                name: "wrapped inside the window", row: 2, column: 41, typed: "a rather long sentence that wraps in it",
                expected: .failure(.notWhatWasTyped), screen: """
            Ann Smith 555-0142 private    |first line
            Bob Miller 555-0117 private no|a rather long sentence that w
            te                            |raps in it
            MODE=dev                      |last line
            ~                             |~
            ~                             |~
            ~                             |~
            ~                             |~
            people.txt                     notes.txt [+]
            -- INSERT --
            """
            ),
            VimScreen(
                name: "left window", row: 1, column: 24, typed: "the meeting is about wor",
                expected: .failure(.fullRows), screen: """
            first line                    |Ann Smith 555-0142 private
            the meeting is about wor      |Bob Miller 555-0117 private n
            last line                     |ote
            ~                             |MODE=dev
            ~                             |~
            ~                             |~
            ~                             |~
            ~                             |~
            notes.txt [+]                  people.txt
            -- INSERT --
            """
            ),
            VimScreen(
                name: "beside a secret", row: 1, column: 40, typed: "hello wor",
                expected: .failure(.secretPrompt), screen: """
            DB_PASS=hunter2-super-secret  |first line
            AWS_SECRET=abcd1234efgh5678ijk|hello wor
            l90                           |last line
            MODE=dev                      |~
            ~                             |~
            ~                             |~
            ~                             |~
            ~                             |~
            .env                           notes.txt [+]
            -- INSERT --
            """
            )
    ]
}
