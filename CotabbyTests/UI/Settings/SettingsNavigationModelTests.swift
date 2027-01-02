import XCTest
@testable import Cotabby

/// Pins the Settings window's navigation: search lands on the setting's own page with a transient highlight,
/// and opening a page by hand cancels that highlight so a stale pulse cannot replay. The timed auto-clear
/// of the highlight is deliberately not waited on here; only the synchronous transitions are asserted.
@MainActor
final class SettingsNavigationModelTests: XCTestCase {
    /// Models live as long as the test case instance rather than dying at the end of each test body:
    /// freeing a `@MainActor` model inside the body crashes the CI test host (macOS 15 runtime) with
    /// "pointer being freed was not allocated", the same reason other suites hold their subjects in
    /// stored properties.
    private var models: [SettingsNavigationModel] = []

    private func makeModel() -> SettingsNavigationModel {
        let model = SettingsNavigationModel()
        models.append(model)
        return model
    }

    func test_startsOnHomeWithNothingPending() {
        let model = makeModel()

        XCTAssertEqual(model.page, .home)
        XCTAssertNil(model.highlightedItem)
    }

    func test_closingTheWindow_forgetsWhatItWasPointingOut() {
        let model = makeModel()
        model.reveal(.lowPowerModeAutoDisable)
        model.windowDidClose()
        XCTAssertNil(model.highlightedItem)
    }

    func test_revealOpensTheItemsPageAndHighlightsIt() {
        let model = makeModel()

        model.reveal(.batteryModel)

        XCTAssertEqual(model.page, .engine)
        XCTAssertEqual(model.highlightedItem, .batteryModel)
    }

    func test_secondRevealReplacesTheHighlightAndPage() {
        let model = makeModel()
        model.reveal(.batteryModel)

        model.reveal(.ghostTextSize)

        XCTAssertEqual(model.page, .look)
        XCTAssertEqual(model.highlightedItem, .ghostTextSize)
    }

    func test_revealingTheSameItemAgain_clearsItThenHighlightsItAgain() async throws {
        let model = makeModel()
        model.reveal(.batteryModel)

        model.reveal(.batteryModel)

        XCTAssertNil(model.highlightedItem, "Views react only when the value changes")
        for _ in 0..<100 where model.highlightedItem == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(model.highlightedItem, .batteryModel)
    }

    func test_openingAPageCancelsAnActiveHighlight() {
        let model = makeModel()
        model.reveal(.batteryModel)

        model.show(.about)

        XCTAssertEqual(model.page, .about)
        XCTAssertNil(model.highlightedItem, "Opening a page by hand must drop the search pulse immediately")
    }
}
