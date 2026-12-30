import XCTest
@testable import Cotabby

/// Rules of the list of words the user took back from an automatic fix.
final class KeptSpellingsTests: XCTestCase {
    func test_matchesWithoutRegardToCaseOrApostropheStyle() {
        let words = ["Cottaby", "o'reely"]
        for word in ["cottaby", "COTTABY", "Cottaby", "O\u{2019}Reely", "o\u{02BC}reely"] {
            XCTAssertTrue(KeptSpellings.contains(word, in: words), word)
        }
        for word in ["cottab", "cottabys", "cotta", ""] {
            XCTAssertFalse(KeptSpellings.contains(word, in: words), word)
        }
        XCTAssertFalse(KeptSpellings.contains("cottaby", in: []))
    }

    func test_addingAWordAgainMovesItToTheEndInItsNewestSpelling() {
        XCTAssertEqual(KeptSpellings.adding("Cottaby", to: ["cottaby", "nmae"]), ["nmae", "Cottaby"])
    }

    func test_aFullListDropsItsOldestWord() {
        let full = (0..<KeptSpellings.maximumCount).map { "word\($0)" }
        let words = KeptSpellings.adding("cottaby", to: full)
        XCTAssertEqual(words.count, KeptSpellings.maximumCount)
        XCTAssertEqual(words.first, "word1")
        XCTAssertEqual(words.last, "cottaby")
    }

    func test_blankAndOverlongEntriesAreDropped() {
        let overlong = String(repeating: "a", count: KeptSpellings.maximumLength + 1)
        XCTAssertEqual(KeptSpellings.normalize(["", " \n", overlong, " cottaby "]), ["cottaby"])
    }

    func test_removingAWordLeavesTheOthers() {
        XCTAssertEqual(KeptSpellings.removing("COTTABY", from: ["nmae", "cottaby", "teh"]), ["nmae", "teh"])
        XCTAssertEqual(KeptSpellings.removing("missing", from: ["nmae"]), ["nmae"])
    }
}
