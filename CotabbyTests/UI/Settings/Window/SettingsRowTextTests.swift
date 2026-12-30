import XCTest
@testable import Cotabby

/// Every setting has to stay findable in the redesigned window, by its new name and its old one.
final class SettingsRowTextTests: XCTestCase {
    private let visibility = SettingsRowVisibility(engine: .appleIntelligence)

    func test_everyOfferedSettingIsFoundByItsNewAndOldName() {
        for item in SettingsItem.allCases where item.isOffered {
            let row = item.visibleRow(visibility)
            for name in [item.row.title, item.title] {
                XCTAssertTrue(
                    SettingsRowSearch.results(for: name, visibility: visibility).contains(row),
                    "\(item) is not found by “\(name)”"
                )
            }
        }
    }

    func test_aHiddenSettingLeadsToTheOneThatShowsIt() {
        var state = visibility
        XCTAssertEqual(SettingsItem.endpointAPIKey.visibleRow(state), .engine)
        XCTAssertEqual(SettingsItem.batteryModel.visibleRow(state), .powerBasedModelSwitching)
        XCTAssertEqual(SettingsItem.keepFallbackModelLoaded.visibleRow(state), .appleLanguageFallback)
        state.engine = .openAICompatible
        state.switchesOnBattery = true
        XCTAssertEqual(SettingsItem.endpointAPIKey.visibleRow(state), .endpointAPIKey)
        XCTAssertEqual(SettingsItem.batteryModel.visibleRow(state), .batteryModel)
        // Its switch is hidden as well, so this one leads two steps up.
        XCTAssertEqual(SettingsItem.keepFallbackModelLoaded.visibleRow(state), .engine)
    }

    func test_theWordCountPeriodLeadsToWhicheverSwitchHidesIt() {
        var state = visibility
        XCTAssertEqual(SettingsItem.wordCountPeriod.visibleRow(state), .wordCountPeriod)
        state.showsWordCount = false
        XCTAssertEqual(SettingsItem.wordCountPeriod.visibleRow(state), .showWordCount)
        state.showsMenuBarIcon = false
        XCTAssertEqual(SettingsItem.wordCountPeriod.visibleRow(state), .showMenuBarIcon)
    }

    func test_aVisibleRowIsAlwaysOnThePageItsSettingSaysItIsOn() {
        for engine in SuggestionEngineKind.allCases {
            let state = SettingsRowVisibility(engine: engine)
            for item in SettingsItem.allCases {
                XCTAssertEqual(item.visibleRow(state).row.page, item.row.page, "\(item)")
            }
        }
    }

    func test_searchShowsEachRowOnce() {
        let results = SettingsRowSearch.results(for: "misspelled", visibility: visibility)
        XCTAssertEqual(results.count, Set(results).count)
        XCTAssertTrue(results.contains(.offerTypoCorrections))
        XCTAssertTrue(SettingsRowSearch.results(for: "zzzz", visibility: visibility).isEmpty)
    }
}
