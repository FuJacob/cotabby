import SwiftUI
import XCTest
@testable import Cotabby

/// Proves the redesign loses nothing: each setting that should be on screen has a row on its page,
/// whatever engine is chosen and with everything that reveals more rows turned on.
@MainActor
final class SettingsPagesCoverageTests: XCTestCase {
    func test_everySettingHasARowOnItsPage() throws {
        for engine in SuggestionEngineKind.allCases {
            for showsMore in [true, false] {
                let services = try SettingsServicesFixture.make(directory: makeTemporaryDirectory())
                let settings = services.settings
                settings.selectEngine(engine)
                settings.setPowerBasedModelSwitchingEnabled(showsMore)
                settings.setAppleLanguageFallbackEnabled(showsMore)
                settings.setEmojiPickerEnabled(showsMore)
                settings.setMenuBarWordCountVisible(showsMore)
                settings.setMatchesHostTextSize(!showsMore)
                let visibility = SettingsRowVisibility(settings)
                for page in SettingsPage.allCases {
                    let expected = Set(SettingsItem.allCases.filter(\.isOffered).map { $0.visibleRow(visibility) })
                        .filter { $0.row.page == page }
                    let missing = expected.subtracting(try shownItems(on: page, services: services))
                    XCTAssertTrue(missing.isEmpty, "\(page) with \(engine) is missing \(missing)")
                }
            }
        }
    }

    private func shownItems(on page: SettingsPage, services: SettingsServices) throws -> Set<SettingsItem> {
        let navigation = TestLifetime.retain(SettingsNavigationModel())
        var shown: Set<SettingsItem> = []
        let view = SettingsWindowView(services: services, navigation: navigation)
            .frame(width: 860, height: 640)
            .onAppear { navigation.show(page) }
            .onPreferenceChange(SettingsShownItemsKey.self) { shown = $0 }
            .defaultAppStorage(IsolatedUserDefaults.make())
        _ = try ViewSnapshot.capture(view, dark: false, name: "coverage-\(page.rawValue)")
        return shown
    }
}
