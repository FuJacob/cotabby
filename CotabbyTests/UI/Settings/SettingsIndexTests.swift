import XCTest
@testable import Cotabby

/// Pins the words Settings search knows each setting by. They drift silently when a new setting ships without
/// any (it simply never appears in search), so these tests make the cheap invariants loud, and pin the
/// queries users actually type.
@MainActor
final class SettingsIndexTests: XCTestCase {
    /// The setting each result names, best match first, with every setting that can be switched on shown.
    private func results(
        for query: String, engine: SuggestionEngineKind = .openAICompatible
    ) -> [SettingsItem] {
        let visibility = SettingsRowVisibility(
            engine: engine, hasKeptSpellings: true, usesLanguageFallback: true, switchesOnBattery: true
        )
        return SettingsRowSearch.results(for: query, visibility: visibility).map(\.id)
    }

    func test_everyItemHasTitleKeywordsAndSummary() {
        for item in SettingsItem.allCases {
            XCTAssertFalse(item.title.isEmpty, "\(item) needs a title")
            XCTAssertFalse(item.keywords.isEmpty, "\(item) needs search keywords")
            XCTAssertFalse(item.summary.isEmpty, "\(item) needs a one-line summary for search")
        }
    }

    func test_typingARowsExactNameRanksThatRowFirst() {
        // The ranker's exact-title bonus exists so a row's own name always wins. Running it over the
        // real catalog catches a new name that collides with (or is shadowed by) another.
        for item in SettingsItem.allCases where item.isOffered {
            let shown = results(for: item.row.title)
            XCTAssertEqual(
                shown.first.map(\.row.title), SettingsSearchResult(match: item, visibility: .init(
                    engine: .openAICompatible, hasKeptSpellings: true, usesLanguageFallback: true, switchesOnBattery: true
                )).title,
                "searching \"\(item.row.title)\" should rank \(item) first"
            )
        }
    }

    func test_searchFindsSettingsByWhatPeopleCallThem() {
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
            // Fixing words by itself is one of the choices on this row.
            ("typo", .offerTypoCorrections),
            ("custom dictionary", .keptSpellings),
            ("model status", .modelStatus),
            ("battery", .batteryModel),
            ("plugged", .pluggedInModel),
            ("unsupported language", .appleLanguageFallback),
            ("fallback model", .appleLanguageFallbackModel),
            ("keep loaded", .keepFallbackModelLoaded),
            ("preload", .keepFallbackModelLoaded)
        ]
        for expectation in expectations {
            XCTAssertTrue(
                results(for: expectation.query).contains(expectation.item),
                "query \"\(expectation.query)\" should surface \(expectation.item)"
            )
        }
    }

    func test_theRowNamedByTheWholeQueryComesFirst() {
        for (query, item) in [("languages", SettingsItem.languages), ("ghost size", .ghostTextSize), ("emoji history", .emojiHistory)] {
            XCTAssertEqual(results(for: query).first, item, query)
        }
    }

    func test_typosAndAccentsStillFindTheSetting() {
        XCTAssertTrue(results(for: "batery").contains(.batteryModel))
        XCTAssertTrue(results(for: "émoji").contains(.emojiPicker))
        XCTAssertEqual(results(for: "ghost spaceship"), [], "Every word has to match")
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
            XCTAssertTrue(results(for: name).contains(item), "\"\(name)\" should surface \(item)")
        }
    }

    /// The engine used to be called "Server or API". Return opens the first result, so the provider
    /// has to come first, and the engine choice that carried the name has to be listed.
    func test_oldEngineNameOpensTheProviderAndListsTheEngine() {
        let found = results(for: "Server or API")
        XCTAssertEqual(found.first, .endpointProvider)
        XCTAssertTrue(found.contains(.engine))
    }

    /// A phrase keyword outranks rows matching its words separately, so it belongs on the row the
    /// phrase names: the picker, not the switch that reveals it.
    func test_powerSourceModelSearchesOpenTheirPickers() {
        for (query, item) in [("battery model", SettingsItem.batteryModel), ("plugged in model", .pluggedInModel)] {
            let found = results(for: query)
            XCTAssertEqual(found.first, item, query)
            XCTAssertTrue(found.contains(.powerBasedModelSwitching), query)
        }
    }

    func test_blankQueryReturnsNothing() {
        for query in ["", "   ", "\n\t"] {
            XCTAssertEqual(results(for: query), [], "query \(query.debugDescription)")
        }
    }

    #if DEBUG
    func test_debugOverlaySettingIsSearchableInDevelopmentBuilds() {
        XCTAssertTrue(results(for: "debug overlays").contains(.developmentDebugOverlays))
    }
    #endif

    // MARK: - Search query

    func test_searchQuery_isTrimmed_andWhitespaceAloneIsBlank() {
        XCTAssertTrue(SettingsSearchQuery(text: "  \n ").isBlank)
        let query = SettingsSearchQuery(text: "  ghost text  ")
        XCTAssertFalse(query.isBlank)
        XCTAssertEqual(query.trimmed, "ghost text")
    }
}
