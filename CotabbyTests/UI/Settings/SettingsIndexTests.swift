import SwiftUI
import XCTest
@testable import Cotabby

/// Pins the hygiene rules of the Settings search index. The index drifts silently when a new
/// setting ships without an entry (it simply never appears in search), so these tests make the
/// cheap invariants loud: every item must carry a non-empty title, symbol, and keyword set, and
/// the queries users actually type for recently shipped settings must land on them.
final class SettingsIndexTests: XCTestCase {
    func test_everyItemHasTitleSymbolKeywordsAndSummary() {
        for item in SettingsItem.allCases {
            XCTAssertFalse(item.title.isEmpty, "\(item) needs a title")
            XCTAssertFalse(item.systemImage.isEmpty, "\(item) needs an SF Symbol")
            XCTAssertFalse(item.keywords.isEmpty, "\(item) needs search keywords")
            XCTAssertFalse(item.summary.isEmpty, "\(item) needs a one-line summary for search results")
        }
    }

    func test_sidebarGroupsCoverEveryCategoryExactlyOnce() {
        // The sidebar renders from `sidebarGroups`, not `allCases`, so a category missing from the
        // groups would silently disappear from the window. Order is pinned too: the flattened
        // groups must read in the same top-down sequence the enum declares.
        let flattened = SettingsCategory.sidebarGroups.flatMap { $0 }
        XCTAssertEqual(flattened, SettingsCategory.allCases,
                       "sidebar groups must list every category exactly once, in declaration order")
    }

    func test_everyPaneExceptHomeIsReachableFromSearch() {
        // Home is the search surface itself; every other pane must own at least one indexed row,
        // or search can never land on it.
        let searchableCategories = Set(SettingsItem.allCases.map(\.category))
        for category in SettingsCategory.allCases where category != .home {
            XCTAssertTrue(searchableCategories.contains(category), "\(category) has no SettingsItem entries")
        }
        XCTAssertFalse(searchableCategories.contains(.home), "Home hosts search and should not index rows")
    }

    func test_aPermissionNameTooLongForTheSidebarWrapsInsteadOfBeingCutOff() {
        // "Accessibility" fits everywhere, so the row is squeezed until it does not. That exercises the
        // same layout as the longer names of macOS 27 on any Mac.
        runOnMainActor {
            func height(atWidth width: CGFloat) -> CGFloat {
                NSHostingView(
                    rootView: SettingsSearchResultRow(item: .accessibility, style: .compact).frame(width: width)
                ).fittingSize.height
            }

            XCTAssertGreaterThan(height(atWidth: 150), height(atWidth: 600))
        }
    }

    func test_typingAnItemsExactTitleRanksThatItemFirst() {
        // The ranker's exact-title bonus exists so a row's own name always wins. Running it over the
        // real catalog catches a new title that collides with (or is shadowed by) another item.
        for item in SettingsItem.allCases {
            XCTAssertEqual(
                SettingsItem.results(for: item.title).first,
                item,
                "searching \"\(item.title)\" should rank \(item) first"
            )
        }
    }

    func test_searchFindsRecentlyShippedSettings() {
        // Each pair pins one real query for a setting that previously shipped without an index
        // entry. If one of these fails, a rename or removal broke search for that setting.
        let expectations: [(query: String, item: SettingsItem)] = [
            ("ghost text size", .ghostTextSize),
            ("predict ahead", .predictAheadWhileTyping),
            ("background", .predictAheadWhileTyping),
            ("mid word", .suggestWithinWords),
            ("word boundary", .suggestWithinWords),
            ("next words", .showFollowingWords),
            ("one word", .showFollowingWords),
            ("smallest ghost text", .ghostTextSizeFloor),
            ("largest ghost text", .ghostTextSizeCeiling),
            ("terminal", .suggestInIntegratedTerminals),
            ("vscode", .suggestInIntegratedTerminals),
            ("terminal", .suggestInGhostty),
            ("ghostty", .suggestInGhostty),
            ("typo", .automaticallyFixTypos),
            ("custom dictionary", .keptSpellings),
            ("model status", .modelStatus),
            ("battery", .batteryModel),
            ("plugged", .pluggedInModel),
            ("unsupported language", .appleLanguageFallback),
            ("fallback model", .appleLanguageFallbackModel),
            ("keep loaded", .keepFallbackModelLoaded),
            ("preload", .keepFallbackModelLoaded),
            ("mention", .suppressedTriggerPrefixes),
            ("slack", .suppressedTriggerPrefixes),
            ("trigger", .suppressedTriggerPrefixes)
        ]
        for expectation in expectations {
            XCTAssertTrue(
                SettingsItem.results(for: expectation.query).contains(expectation.item),
                "query \"\(expectation.query)\" should surface \(expectation.item)"
            )
        }
    }

    func test_searchStillFindsEndpointSettingsByTheirOldNames() {
        let oldNames: [(String, SettingsItem)] = [
            ("Endpoint Server URL", .endpointBaseURL), ("Endpoint API Format", .endpointAPIMode),
            ("Endpoint API Key", .endpointAPIKey), ("Endpoint Status", .endpointStatus),
            ("Endpoint Model", .endpointModel),
            ("Server or API", .endpointProvider), ("Server Address", .endpointBaseURL),
            ("Server API Format", .endpointAPIMode), ("Provider API Key", .endpointAPIKey),
            ("Server Status", .endpointStatus), ("Server Model", .endpointModel)
        ]
        for (name, item) in oldNames {
            XCTAssertTrue(SettingsItem.results(for: name).contains(item), "\"\(name)\" should surface \(item)")
        }
    }

    /// The engine used to be called "Server or API". Return opens the first result, so the provider
    /// picker has to come first, and the engine picker that carried the name has to be listed.
    func test_oldEngineNameOpensTheProviderPickerAndListsTheEnginePicker() {
        let results = SettingsItem.results(for: "Server or API")
        XCTAssertEqual(results.first, .endpointProvider)
        XCTAssertTrue(results.contains(.engine))
    }

    /// A phrase keyword outranks rows matching its words separately, so it belongs on the row the
    /// phrase names: the picker, not the toggle that reveals it.
    func test_powerSourceModelSearchesOpenTheirPickers() {
        for (query, item) in [("battery model", SettingsItem.batteryModel), ("plugged in model", .pluggedInModel)] {
            let results = SettingsItem.results(for: query)
            XCTAssertEqual(results.first, item, query)
            XCTAssertTrue(results.contains(.powerBasedModelSwitching), query)
        }
    }

    /// The endpoint rows exist only while their engine is selected; otherwise search must land on
    /// something that is on screen and say why.
    func test_endpointRowsLandOnTheEnginePickerUnderAnotherEngine() throws {
        let endpointItems = SettingsItem.allCases.filter { $0.rawValue.hasPrefix("endpoint") }
        XCTAssertEqual(endpointItems.count, 7)
        for item in endpointItems {
            for engine in [SuggestionEngineKind.appleIntelligence, .llamaOpenSource] {
                XCTAssertEqual(item.visibleItem(selectedEngine: engine, isPowerSwitchingEnabled: false), .engine)
                let explanation = try XCTUnwrap(item.hiddenExplanation(selectedEngine: engine, isPowerSwitchingEnabled: false))
                XCTAssertTrue(explanation.contains(item.title), explanation)
            }
            XCTAssertEqual(item.visibleItem(selectedEngine: .openAICompatible, isPowerSwitchingEnabled: false), item)
            XCTAssertNil(item.hiddenExplanation(selectedEngine: .openAICompatible, isPowerSwitchingEnabled: false))
        }
        XCTAssertEqual(SettingsItem.ghostTextSize.visibleItem(selectedEngine: .llamaOpenSource, isPowerSwitchingEnabled: false), .ghostTextSize)
    }

    /// The two pickers exist only while switching is on, and it is off by default.
    func test_powerPickersLandOnTheirToggleWhileSwitchingIsOff() throws {
        for item in [SettingsItem.batteryModel, .pluggedInModel] {
            for engine in SuggestionEngineKind.allCases {
                XCTAssertEqual(
                    item.visibleItem(selectedEngine: engine, isPowerSwitchingEnabled: false), .powerBasedModelSwitching
                )
                let explanation = try XCTUnwrap(
                    item.hiddenExplanation(selectedEngine: engine, isPowerSwitchingEnabled: false)
                )
                XCTAssertTrue(explanation.contains(item.title), explanation)
                XCTAssertEqual(item.visibleItem(selectedEngine: engine, isPowerSwitchingEnabled: true), item)
                XCTAssertNil(item.hiddenExplanation(selectedEngine: engine, isPowerSwitchingEnabled: true))
            }
        }
    }

    func test_blankQueryReturnsNothing() {
        for query in ["", "   ", "\n\t"] {
            XCTAssertEqual(SettingsItem.results(for: query), [], "query \(query.debugDescription)")
        }
    }

    #if DEBUG
    func test_debugOverlaySettingIsSearchableInDevelopmentBuilds() {
        XCTAssertTrue(SettingsItem.results(for: "debug overlays").contains(.developmentDebugOverlays))
        XCTAssertEqual(SettingsItem.developmentDebugOverlays.category, .general)
    }
    #endif

    // MARK: - Search query

    func test_searchQuery_whitespaceOnlyTextIsBlankAndMatchesNothing() {
        let query = SettingsSearchQuery(text: "  \n ")

        XCTAssertTrue(query.isBlank)
        XCTAssertTrue(query.results().isEmpty)
    }

    func test_searchQuery_matchesOnTheTrimmedTextAndHonorsTheLimit() {
        let query = SettingsSearchQuery(text: "  ghost text  ")

        XCTAssertFalse(query.isBlank)
        XCTAssertEqual(query.trimmed, "ghost text")
        XCTAssertEqual(query.results(), SettingsItem.results(for: "ghost text"))
        XCTAssertGreaterThan(query.results().count, 2)
        XCTAssertEqual(query.results(limit: 2), Array(SettingsItem.results(for: "ghost text").prefix(2)))
    }
}
