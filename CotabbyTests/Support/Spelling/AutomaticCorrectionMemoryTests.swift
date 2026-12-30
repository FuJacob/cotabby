import XCTest
@testable import Cotabby

/// An automatic typo fix happens once per place. If the same word is back where Cotabby replaced it,
/// the user undid the fix and keeps the word.
final class AutomaticCorrectionMemoryTests: XCTestCase {
    private let app = "com.apple.TextEdit"

    func testTheSameWordInTheSamePlaceIsRecognizedHoweverItCameBack() {
        var memory = AutomaticCorrectionMemory()
        XCTAssertFalse(memory.alreadyCorrected(precedingText: "I use cotabby ", bundleIdentifier: app))

        memory.recordCorrection(precedingText: "I use cotabby ", bundleIdentifier: app)

        XCTAssertTrue(memory.alreadyCorrected(precedingText: "I use cotabby ", bundleIdentifier: app))
        XCTAssertTrue(memory.alreadyCorrected(precedingText: "I use Cotabby ", bundleIdentifier: app), "retyped with a capital")

        memory.recordCorrection(precedingText: "I could'nt ", bundleIdentifier: app)
        XCTAssertTrue(memory.alreadyCorrected(precedingText: "I could\u{2019}nt ", bundleIdentifier: app), "retyped with a curly apostrophe")
    }

    func testOtherWordsPlacesAndAppsAreStillFixed() {
        var memory = AutomaticCorrectionMemory()
        memory.recordCorrection(precedingText: "I use cotabby ", bundleIdentifier: app)

        XCTAssertFalse(memory.alreadyCorrected(precedingText: "I use teh ", bundleIdentifier: app))
        XCTAssertFalse(memory.alreadyCorrected(precedingText: "I use cotabby and cotabby ", bundleIdentifier: app))
        XCTAssertFalse(memory.alreadyCorrected(precedingText: "I use cotabby ", bundleIdentifier: "com.apple.Notes"))
        XCTAssertFalse(memory.alreadyCorrected(precedingText: "I use cotabby", bundleIdentifier: app), "the word is unfinished")
    }

    /// Accessibility reports a window of a long document, whose start moves as the text grows.
    func testLongDocumentsCompareOnlyTheTextNearTheWord() {
        var memory = AutomaticCorrectionMemory()
        let paragraph = String(repeating: "lorem ipsum ", count: 40)
        memory.recordCorrection(precedingText: paragraph + "teh ", bundleIdentifier: app)

        XCTAssertTrue(memory.alreadyCorrected(precedingText: String(paragraph.dropFirst(30)) + "teh ", bundleIdentifier: app))
    }

    func testOnlyTheMostRecentPlacesAreKept() {
        var memory = AutomaticCorrectionMemory()
        for line in 1...9 {
            memory.recordCorrection(precedingText: "Line \(line): teh ", bundleIdentifier: app)
        }

        XCTAssertFalse(memory.alreadyCorrected(precedingText: "Line 1: teh ", bundleIdentifier: app))
        for line in 2...9 {
            XCTAssertTrue(memory.alreadyCorrected(precedingText: "Line \(line): teh ", bundleIdentifier: app), "line \(line)")
        }
    }
}
