import AppKit
import SwiftUI
import XCTest
@testable import Cotabby

@MainActor
final class DesignSystemTests: XCTestCase {
    func test_bundledDisplayFontLoads() {
        XCTAssertTrue(DesignFont.isDisplayFontAvailable)
        XCTAssertEqual(
            NSFont(name: DesignFont.displayPostScriptName, size: 15)?.familyName, "Gabarito",
            "the semibold instance's PostScript name changed"
        )
    }

    func test_cursorHoldsFullyOnAndFullyOffDuringOneBlink() {
        XCTAssertEqual(StatusSentence.cursorOpacity(at: 0), 1)
        XCTAssertEqual(StatusSentence.cursorOpacity(at: 0.55), 0)
        XCTAssertEqual(StatusSentence.cursorOpacity(at: 1.1), 1)
    }

    func test_completeSentenceHasNoCursorUnlessItIsAProblem() {
        XCTAssertFalse(StatusSentence(tone: .resting, lead: "Cotabby is off").showsCursor)
        XCTAssertTrue(StatusSentence(tone: .resting, lead: "Paused", completion: "until tomorrow").showsCursor)
        XCTAssertTrue(StatusSentence(tone: .attention, lead: "No model yet").showsCursor)
    }

    // The gallery is compiled only in Debug, and the phrase evaluations build these tests in Release.
    #if DEBUG
    func test_galleryDrawsInLightAndDark() throws {
        for dark in [false, true] {
            let image = try ViewSnapshot.capture(DesignSystemGallery(), dark: dark, name: "gallery")
            XCTAssertGreaterThan(ViewSnapshot.distinctColorCount(image), 20)
        }
    }
    #endif
}
