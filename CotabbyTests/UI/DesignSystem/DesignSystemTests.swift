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
