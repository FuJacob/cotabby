import XCTest
@testable import Cotabby

/// Pins the refresh cadence rules: only edits keep a field's screen refresh alive, typed or not, and
/// failing captures back off up to a cap and recover after one success.
final class VisualContextRefreshPacingTests: XCTestCase {
    private let base: UInt64 = 3_000_000_000

    /// Longer than `keystrokeWindow`: nobody touched the keyboard.
    private let noKey: TimeInterval = 60

    private func field(
        _ precedingText: String,
        _ trailingText: String = "",
        trailingTextUnavailable: Bool = false,
        selectionLength: Int = 0,
        bundleIdentifier: String = "com.example.TestApp",
        isIntegratedTerminal: Bool = false
    ) -> FocusedInputSnapshot {
        CotabbyTestFixtures.focusedInputSnapshot(
            bundleIdentifier: bundleIdentifier,
            precedingText: precedingText,
            trailingText: trailingText,
            trailingTextUnavailable: trailingTextUnavailable,
            selection: NSRange(location: (precedingText as NSString).length, length: selectionLength),
            isIntegratedTerminal: isIntegratedTerminal
        )
    }

    func test_sessionStartCountsAsActivity() {
        let pacing = VisualContextRefreshPacing(startedAt: 100, field: field("Hello"))
        XCTAssertFalse(pacing.isIdle(at: 114.9, cutoff: 15))
        XCTAssertTrue(pacing.isIdle(at: 115, cutoff: 15))
    }

    func test_onlyChangedTextRenewsActivity() {
        var pacing = VisualContextRefreshPacing(startedAt: 100, field: field("Hello"))
        XCTAssertFalse(pacing.noteField(field("Hello"), at: 110, secondsSinceKeyDown: 0), "A repeated focus poll is not an edit")
        XCTAssertFalse(pacing.noteField(field("He", "llo"), at: 110, secondsSinceKeyDown: 0), "A caret move is not an edit")
        XCTAssertTrue(pacing.isIdle(at: 115, cutoff: 15))

        XCTAssertTrue(pacing.noteField(field("Hey", "llo"), at: 112, secondsSinceKeyDown: 0))
        XCTAssertFalse(pacing.isIdle(at: 126, cutoff: 15))
        XCTAssertTrue(pacing.isIdle(at: 127, cutoff: 15))
    }

    func test_pasteFromTheMenuAndDictationAreEditsWithoutAKeyPress() {
        var pacing = VisualContextRefreshPacing(startedAt: 100, field: field("Dear ", "\nBest"))
        XCTAssertTrue(pacing.noteField(field("Dear pasted name", "\nBest"), at: 130, secondsSinceKeyDown: noKey))
        XCTAssertFalse(pacing.isIdle(at: 144, cutoff: 15))

        // The window before the caret of a long document is full, so it slides instead of growing.
        let window = String(String(repeating: "word ", count: 820).suffix(FocusedInputSnapshot.textWindowUTF16))
        pacing = VisualContextRefreshPacing(startedAt: 100, field: field(window))
        let dictated = String((window + "and more").suffix(FocusedInputSnapshot.textWindowUTF16))
        XCTAssertTrue(pacing.noteField(field(dictated), at: 130, secondsSinceKeyDown: noKey))
    }

    func test_mouseSelectionsAreNotEdits() {
        var pacing = VisualContextRefreshPacing(startedAt: 100, field: field("One two", " three"))
        XCTAssertFalse(
            pacing.noteField(field("One ", " three", selectionLength: 3), at: 110, secondsSinceKeyDown: noKey),
            "Selecting backwards from the caret keeps the text after it"
        )
        XCTAssertFalse(
            pacing.noteField(field("One two", " three"), at: 111, secondsSinceKeyDown: noKey),
            "Dropping the selection brings the selected text back"
        )
        XCTAssertTrue(pacing.isIdle(at: 115, cutoff: 15))
    }

    func test_mouseCaretMovesInALongDocumentAreNotEdits() {
        // Both sides of the caret are cut to the window, so moving the caret changes both texts.
        var pacing = VisualContextRefreshPacing(startedAt: 100, field: field("chapter one", "chapter two"))
        XCTAssertFalse(pacing.noteField(field("chapter two", "chapter three"), at: 110, secondsSinceKeyDown: noKey))

        // With the text after the caret unreadable, a caret move cannot be told from an edit.
        pacing = VisualContextRefreshPacing(startedAt: 100, field: field("chapter one", trailingTextUnavailable: true))
        XCTAssertFalse(
            pacing.noteField(field("chapter one and two", trailingTextUnavailable: true), at: 110, secondsSinceKeyDown: noKey)
        )
        XCTAssertTrue(
            pacing.noteField(field("chapter one and two!", trailingTextUnavailable: true), at: 111, secondsSinceKeyDown: 0.1)
        )
    }

    func test_terminalOutputIsNotAnEditWithoutAKeyPress() {
        let terminals: [(String, Bool)] = [("com.mitchellh.ghostty", false), ("com.microsoft.VSCode", true)]
        for (bundle, integrated) in terminals {
            func screen(_ text: String) -> FocusedInputSnapshot {
                field(text, bundleIdentifier: bundle, isIntegratedTerminal: integrated)
            }
            var pacing = VisualContextRefreshPacing(startedAt: 100, field: screen("$ make"))
            XCTAssertFalse(
                pacing.noteField(screen("$ make\nCompiling"), at: 110, secondsSinceKeyDown: noKey),
                "A terminal printing output is not the user writing"
            )
            XCTAssertTrue(pacing.isIdle(at: 115, cutoff: 15))

            XCTAssertTrue(pacing.noteField(screen("$ make\nCompiling\n$ g"), at: 116, secondsSinceKeyDown: 0.1))
            XCTAssertFalse(pacing.isIdle(at: 130, cutoff: 15))
        }
    }

    func test_failuresDoubleTheDelayUpToTheCap() {
        var pacing = VisualContextRefreshPacing(startedAt: 0, field: field(""))
        XCTAssertEqual(pacing.refreshDelay(baseNanoseconds: base), base)
        var delays: [UInt64] = []
        for _ in 0..<6 {
            pacing.recordCaptureFailed()
            delays.append(pacing.refreshDelay(baseNanoseconds: base))
        }
        XCTAssertEqual(delays, [
            6_000_000_000, 12_000_000_000, 24_000_000_000,
            30_000_000_000, 30_000_000_000, 30_000_000_000
        ])
    }

    func test_oneSuccessResetsTheBackoff() {
        var pacing = VisualContextRefreshPacing(startedAt: 0, field: field(""))
        pacing.recordCaptureFailed()
        pacing.recordCaptureFailed()
        pacing.recordCaptureSucceeded()
        XCTAssertEqual(pacing.refreshDelay(baseNanoseconds: base), base)
    }

    func test_capNeverShortensASlowerBaseInterval() {
        var pacing = VisualContextRefreshPacing(startedAt: 0, field: field(""))
        let slowBase: UInt64 = 45_000_000_000
        pacing.recordCaptureFailed()
        XCTAssertEqual(pacing.refreshDelay(baseNanoseconds: slowBase), slowBase)
    }
}
