import SwiftUI
import XCTest
@testable import Cotabby

@MainActor
final class LookPageTests: XCTestCase {
    func test_theSentenceDescribesTheLook() throws {
        let settings = try makeServices().settings
        settings.setCustomSuggestionTextColorHex(nil)
        settings.setMirrorPreference(.auto)
        settings.setGhostTextOpacity(1)
        settings.setMatchesHostTextSize(false)
        settings.setGhostTextSizeMultiplier(1.1)
        XCTAssertEqual(sentence(settings), "Gray text, 100% strength, 110% size.")
        settings.setCustomSuggestionTextColorHex("3B82F6")
        settings.setMirrorPreference(.alwaysMirror)
        settings.setGhostTextOpacity(0.7)
        settings.setMatchesHostTextSize(true)
        XCTAssertEqual(sentence(settings), "Blue popups, 70% strength, same size as yours.")
    }

    func test_theExampleIsSizedLikeARealSuggestion() {
        func inline(_ matches: Bool, _ multiplier: Double, _ smallest: Double, _ largest: Double) -> CGFloat {
            LookExampleSize.inline(matchesText: matches, multiplier: multiplier, smallest: smallest, largest: largest)
        }
        XCTAssertEqual(inline(false, 1, 11, 48), LookExampleSize.typed)
        XCTAssertEqual(inline(false, 0.7, 14, 48), 14)
        XCTAssertEqual(inline(false, 1.3, 11, 16), 16)
        // Matching the text sets the size and both limits aside.
        XCTAssertEqual(inline(true, 1.3, 20, 48), LookExampleSize.typed)
        XCTAssertEqual(LookExampleSize.popup(matchesText: false, multiplier: 1), LookExampleSize.popupBase)
        XCTAssertEqual(LookExampleSize.popup(matchesText: true, multiplier: 0.7), LookExampleSize.typed)
    }

    func test_thePageDraws() throws {
        let services = try makeServices()
        let settings = services.settings
        settings.setMatchesHostTextSize(false)
        settings.setMirrorPreference(.auto)
        try assertDraws(services, "settings-look-inline")

        settings.setMatchesHostTextSize(true)
        settings.setMirrorPreference(.alwaysMirror)
        settings.setCustomSuggestionTextColorHex("EC4899")
        settings.setGhostTextBold(true)
        settings.setGhostTextItalic(true)
        try assertDraws(services, "settings-look-popup")

        settings.setMatchesHostTextSize(false)
        settings.setMirrorPreference(.alwaysInline)
        settings.setCustomSuggestionTextColorHex("FFFFFF")
        settings.setGhostFontSizeFloor(24)
        settings.setShowAcceptanceHint(false)
        settings.setShowIndicator(false)
        settings.setFadeInSuggestions(false)
        try assertDraws(services, "settings-look-large-white")
    }

    private func makeServices() throws -> SettingsServices {
        try SettingsServicesFixture.make(directory: makeTemporaryDirectory())
    }

    private func sentence(_ settings: SuggestionSettingsModel) -> String {
        LookSentence.parts(for: settings).map(\.text).joined()
    }

    private func assertDraws(_ services: SettingsServices, _ name: String) throws {
        let page = LookPage(services: services).frame(width: 674, height: 860).background(DesignColor.background)
        for dark in [true, false] {
            let image = try ViewSnapshot.capture(page, dark: dark, name: name)
            XCTAssertGreaterThan(ViewSnapshot.distinctColorCount(image), 5, name)
        }
    }
}
