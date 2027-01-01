import SwiftUI
import XCTest
@testable import Cotabby

@MainActor
final class HomePageTests: XCTestCase {
    func test_theSentenceDescribesTheSetupWhileCotabbyWorks() throws {
        let services = try SettingsServicesFixture.make(directory: makeTemporaryDirectory())
        services.settings.selectEngine(.appleIntelligence)
        let text = sentence(services)
        XCTAssertTrue(text.hasPrefix("Suggesting "), text)
        XCTAssertTrue(text.contains("with Apple Intelligence"), text)
        XCTAssertTrue(text.hasSuffix("."), text)
    }

    func test_theSentenceSaysWhatIsWrongInstead() throws {
        let services = try SettingsServicesFixture.make(directory: makeTemporaryDirectory(), accessibility: .notGranted)
        XCTAssertFalse(sentence(services).hasPrefix("Suggesting"))
        services.settings.setGloballyEnabled(false)
        XCTAssertEqual(sentence(services), "No suggestions anywhere until you turn it on.")
    }

    func test_theSentenceDoesNotClaimToSuggestWithoutAModel() throws {
        let services = try SettingsServicesFixture.make(directory: makeTemporaryDirectory())
        services.settings.selectEngine(.llamaOpenSource)
        XCTAssertEqual(sentence(services), "Download a model to start, or choose another engine.")
    }

    func test_theSentenceDoesNotClaimToSuggestWhilePaused() throws {
        let services = try SettingsServicesFixture.make(directory: makeTemporaryDirectory())
        services.settings.selectEngine(.appleIntelligence)
        services.settings.pauseSuggestions(for: .indefinitely)
        XCTAssertTrue(sentence(services).hasPrefix("Normally suggests "), sentence(services))
    }

    func test_theSentenceUsesTheContextPagesWords() throws {
        let services = try SettingsServicesFixture.make(directory: makeTemporaryDirectory())
        let settings = services.settings
        settings.selectEngine(.appleIntelligence)
        settings.setFastModeEnabled(true)
        settings.setClipboardContextEnabled(true)
        XCTAssertTrue(sentence(services).hasSuffix(", from what you type, what you copied and more."), sentence(services))
        settings.setClipboardContextEnabled(false)
        XCTAssertTrue(sentence(services).hasSuffix(", from what you type and where you're typing."), sentence(services))
    }

    func test_aLongEndpointErrorIsShortened() {
        XCTAssertEqual(HomeSentence.shortened("Short"), "Short")
        XCTAssertEqual(HomeSentence.shortened("one two three", limit: 8), "one two…")
    }

    func test_homeAndAboutDraw() throws {
        for (name, accessibility) in [("ready", AccessibilityGrant.full), ("attention", .notGranted)] {
            let services = try SettingsServicesFixture.make(directory: makeTemporaryDirectory(), accessibility: accessibility)
            services.settings.selectEngine(.appleIntelligence)
            let navigation = TestLifetime.retain(SettingsNavigationModel())
            for page in [SettingsPage.home, .about] {
                for dark in [true, false] {
                    let view = SettingsWindowView(services: services, navigation: navigation)
                        .frame(width: 860, height: 640)
                        // The window restores the last page when it appears, so choose one after that.
                        .onAppear { navigation.show(page) }
                        // It remembers the open page, which must not land in the developer's own settings.
                        .defaultAppStorage(IsolatedUserDefaults.make())
                    let image = try ViewSnapshot.capture(view, dark: dark, name: "settings-\(page.rawValue)-\(name)")
                    XCTAssertGreaterThan(ViewSnapshot.distinctColorCount(image), 5)
                }
            }
        }
    }

    private func sentence(_ services: SettingsServices) -> String {
        let status = MenuBarStatusResolver.resolve(services.status.everywhereInput)
        return HomeSentence.parts(for: status, services: services).map(\.text).joined()
    }
}
