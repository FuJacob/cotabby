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
                    SettingsRowSearch.results(for: name, visibility: visibility).contains { $0.item == row },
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
        XCTAssertEqual(results.count, Set(results.map(\.title)).count)
        XCTAssertTrue(results.contains { $0.item == .offerTypoCorrections })
        XCTAssertTrue(SettingsRowSearch.results(for: "zzzz", visibility: visibility).isEmpty)
    }

    func test_aSettingOfAnotherEngineSaysWhichEngineToChoose() throws {
        func first(_ query: String, _ engine: SuggestionEngineKind) throws -> SettingsSearchResult {
            let state = SettingsRowVisibility(engine: engine)
            return try XCTUnwrap(SettingsRowSearch.results(for: query, visibility: state).first)
        }
        let hidden = try first("API key", .appleIntelligence)
        XCTAssertEqual(hidden.item, .engine)
        XCTAssertEqual(hidden.title, "API key")
        XCTAssertEqual(hidden.place, "Engine, with Endpoint")

        let shown = try first("API key", .openAICompatible)
        XCTAssertEqual(shown.item, .endpointAPIKey)
        XCTAssertEqual(shown.place, "Engine")

        // Both lead to the choice of engine, and each says something the other does not.
        let models = SettingsRowSearch.results(for: "model", visibility: .init(engine: .appleIntelligence))
        XCTAssertTrue(models.contains { $0.id == .selectedModel && $0.place == "Engine, with Open Source" })
        XCTAssertTrue(models.contains { $0.id == .endpointModel && $0.place == "Engine, with Endpoint" })
        XCTAssertEqual(models.count, Set(models.map(\.id)).count)

        // Without the switch it belongs to, its row is not there even once that engine is chosen.
        let waiting = try first("Keep it loaded", .llamaOpenSource)
        XCTAssertEqual(waiting.item, .engine)
        XCTAssertEqual(waiting.title, SettingsItem.appleLanguageFallback.row.title)
        XCTAssertEqual(waiting.place, "Engine, with Apple Intelligence")
        let ready = SettingsRowVisibility(engine: .llamaOpenSource, usesLanguageFallback: true)
        XCTAssertEqual(
            SettingsRowSearch.results(for: "Keep it loaded", visibility: ready).first?.title, "Keep it loaded"
        )

        // Its row is there whichever engine is chosen, so it needs no more than the page.
        let engine = try first("engine", .appleIntelligence)
        XCTAssertEqual(engine.title, SettingsItem.engine.row.title)
        XCTAssertEqual(engine.place, "Engine")
    }
}
