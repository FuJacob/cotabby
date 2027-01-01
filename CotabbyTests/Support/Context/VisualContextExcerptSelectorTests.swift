import XCTest
@testable import Cotabby

/// Tests for OCR excerpt selection: the composer (caret line, field, chrome band) is dropped while
/// content beneath it survives, lines near the focused field (same column first) win the
/// character budget, geometry-free OCR favors the most recent lines, and survivors are returned in
/// reading order with numbers and names intact.
final class VisualContextExcerptSelectorTests: XCTestCase {
    func test_preservesNamesDeadlinesAndAmountsAfterConfidenceFiltering() {
        let text = "Casey asks for 12 copies by September 25 for 450 dollars"
        XCTAssertEqual(select([.init(text: text, confidence: 0.95)], budget: 4000), text)
    }

    func test_keepsNearbyConversationBeforeDistantSidebarAndRestoresReadingOrder() {
        let lines = [
            line("The earlier message explains the project", x: 0.4, y: 0.5),
            line("The newest message asks about the deadline", x: 0.4, y: 0.3),
            line("The unrelated sidebar lists another project", x: 0, y: 0.25)
        ]
        let result = select(lines, budget: 90)
        XCTAssertEqual(result, lines.prefix(2).map(\.text).joined(separator: "\n"))
    }

    func test_dropsFieldEchoesDuplicatesAndLowConfidence() {
        let lines = [
            line("My current draft", x: 0.4, y: 0.2),
            line("Please send the project agenda", x: 0.4, y: 0.3),
            line("Please send the project agenda", x: 0.4, y: 0.4),
            OCRTextHygiene.OCRLine(text: "unreliable recognition", confidence: 0.1)
        ]
        let result = VisualContextExcerptSelector.select(
            lines: lines, fieldText: "My current draft", focusBounds: nil, maxCharacters: 4000
        )
        XCTAssertEqual(result, "Please send the project agenda")
    }

    func test_withoutGeometryPrefersRecentLinesAndHonorsBudget() {
        let lines = ["Old conversation", "New conversation"]
            .map { OCRTextHygiene.OCRLine(text: $0, confidence: 1) }
        XCTAssertEqual(VisualContextExcerptSelector.select(
            lines: lines, fieldText: "", focusBounds: nil, maxCharacters: 16
        ), "New conversation")
        XCTAssertEqual(select(lines, budget: 0), "")
    }

    func test_retainsMoreThanOldFortyLineLimitWhenBudgetAllows() {
        let lines = (0..<80).map { OCRTextHygiene.OCRLine(text: "Project agenda item \($0)", confidence: 1) }
        let result = select(lines, budget: 4000)
        XCTAssertEqual(result.components(separatedBy: "\n").count, 80)
        XCTAssertLessThanOrEqual(result.count, 4000)
    }

    /// Lines are ranked, not taken greedily in order: a newer line that does not fit is skipped
    /// and an older, shorter line may still use the remaining budget.
    func test_skipsCandidateThatDoesNotFitAndKeepsFillingWithSmallerOnes() {
        let lines = ["short a", "a much longer line of text here", "newest"]
            .map { OCRTextHygiene.OCRLine(text: $0, confidence: 1) }
        XCTAssertEqual(
            VisualContextExcerptSelector.select(lines: lines, fieldText: "", focusBounds: nil, maxCharacters: 15),
            "short a\nnewest"
        )
    }

    /// Duplicates are detected case-insensitively after sanitization; the earliest copy is kept.
    func test_dedupesCaseInsensitivelyKeepingEarliest() {
        let lines = ["Hello There friend", "hello there friend", "Other line here"]
            .map { OCRTextHygiene.OCRLine(text: $0, confidence: 1) }
        XCTAssertEqual(
            VisualContextExcerptSelector.select(lines: lines, fieldText: "", focusBounds: nil, maxCharacters: 4000),
            "Hello There friend\nOther line here"
        )
    }

    /// Free-standing punctuation is replaced by spaces and collapsed; values keep their own marks.
    func test_sanitizesPunctuationButKeepsValues() {
        XCTAssertEqual(
            select([.init(text: "Invoice #42: $450!", confidence: 1)], budget: 4000),
            "Invoice #42 $450"
        )
    }

    func test_nonPositiveBudgetReturnsEmpty() {
        let lines = [OCRTextHygiene.OCRLine(text: "Project agenda", confidence: 1)]
        XCTAssertEqual(select(lines, budget: -1), "")
    }

    func test_dropsTheComposerAndItsChromeButKeepsTheConversationAbove() {
        // Measured in ChatGPT: OCR read the draft before its last keystrokes, and the composer's
        // toolbar (attachment icon + model picker) under it; the model copied both.
        let lines = [
            line("For 2027 Metallica has announced shows", x: 0.4, y: 0.5),
            line("what is in", x: 0.4, y: 0.12),
            line("4 5.6 Sol", x: 0.4, y: 0.05),
            line("Sidebar item below the caret", x: 0, y: 0.05)
        ]
        XCTAssertEqual(
            select(lines, budget: 4000),
            "For 2027 Metallica has announced shows\nSidebar item below the caret"
        )
    }

    func test_composerLineIsLimitedToTheFieldsColumnAndChromeBand() {
        let focus = CGRect(x: 0.4, y: 0.1, width: 0.4, height: 0.1)
        let composer = CGRect(x: 0.4, y: 0.0, width: 0.4, height: 0.2)
        func isComposer(x: Double, y: Double) -> Bool {
            VisualContextExcerptSelector.isComposerLine(
                CGRect(x: x, y: y, width: 0.2, height: 0.03), focus: focus, composer: composer
            )
        }
        XCTAssertTrue(isComposer(x: 0.45, y: 0.12), "the caret line itself")
        XCTAssertTrue(isComposer(x: 0.45, y: 0.02), "chrome under the field")
        XCTAssertFalse(isComposer(x: 0.45, y: 0.3), "a message above the field")
        XCTAssertFalse(isComposer(x: 0, y: 0.02), "another column")
        XCTAssertFalse(VisualContextExcerptSelector.isComposerLine(
            CGRect(x: 0.45, y: 0.02, width: 0.2, height: 0.03), focus: focus, composer: nil
        ), "without composer geometry only the caret line is the composer")
    }

    func test_keepsTheConversationBelowAReplyFieldNearTheTop() {
        // YouTube comments and top-posted reply boxes sit above the thread they answer: the
        // composer's buttons go, but the conversation further down the field's column must survive.
        let lines = [
            line("Video title and channel name", x: 0.4, y: 0.95),
            line("Cancel Comment", x: 0.4, y: 0.8),
            line("Great breakdown of the 2027 tour dates", x: 0.4, y: 0.6),
            line("Does anyone know if Toronto is included", x: 0.4, y: 0.5)
        ]
        XCTAssertEqual(
            VisualContextExcerptSelector.select(
                lines: lines, fieldText: "",
                focusBounds: CGRect(x: 0.4, y: 0.85, width: 0.4, height: 0.04),
                composerBounds: CGRect(x: 0.4, y: 0.77, width: 0.4, height: 0.12),
                maxCharacters: 4000
            ),
            [lines[0], lines[2], lines[3]].map(\.text).joined(separator: "\n")
        )
    }

    private func line(_ text: String, x: Double, y: Double) -> OCRTextHygiene.OCRLine {
        .init(text: text, confidence: 1, boundingBox: CGRect(x: x, y: y, width: 0.25, height: 0.03))
    }

    private func select(_ lines: [OCRTextHygiene.OCRLine], budget: Int) -> String {
        VisualContextExcerptSelector.select(
            lines: lines, fieldText: "", focusBounds: CGRect(x: 0.4, y: 0.1, width: 0.4, height: 0.1),
            composerBounds: CGRect(x: 0.4, y: 0.0, width: 0.4, height: 0.2), maxCharacters: budget
        )
    }
}
