import XCTest
@testable import Cotabby

/// Pins when a model or format picked in the endpoint pane is saved: at once for the server in use,
/// and only by Connect for a server the user is just looking at.
final class OpenAICompatibleModelDraftsTests: XCTestCase {
    func test_pickWhileDraftingWaitsForConnect() {
        var drafts = OpenAICompatibleModelDrafts()
        XCTAssertNil(drafts.pickModel("gpt-6-luna", isDrafting: true), "The server in use must not get it")
        XCTAssertNil(drafts.pickAPIMode(.completions, isDrafting: true))

        XCTAssertEqual(drafts.shownModel(saved: "qwen3.5:2b", isSavedProvider: false), "gpt-6-luna")
        XCTAssertEqual(drafts.shownAPIMode(automatic: .chatCompletions), .completions)
        XCTAssertEqual(
            drafts.choice(savedModel: "qwen3.5:2b", isDrafting: true, isConnected: false),
            OpenAICompatibleConnectChoice(modelName: "gpt-6-luna", apiMode: .completions)
        )

        drafts.finishConnect()
        XCTAssertEqual(drafts.shownModel(saved: "saved", isSavedProvider: true), "saved")
        XCTAssertEqual(drafts.shownAPIMode(automatic: .chatCompletions), .chatCompletions)
    }

    func test_pickForTheServerInUseIsSavedAtOnce() {
        var drafts = OpenAICompatibleModelDrafts()
        XCTAssertEqual(drafts.pickModel("llama3", isDrafting: false), "llama3")
        XCTAssertEqual(drafts.typeModel("llama4", isDrafting: false), "llama4")
        XCTAssertEqual(drafts.pickAPIMode(.completions, isDrafting: false), .completions)
        XCTAssertEqual(drafts.shownModel(saved: "saved", isSavedProvider: true), "saved")
    }

    func test_savedModelIsNotShownForAnotherProvider() {
        let drafts = OpenAICompatibleModelDrafts()
        XCTAssertEqual(drafts.shownModel(saved: "qwen3.5:2b", isSavedProvider: false), "")
        XCTAssertEqual(drafts.shownModel(saved: "qwen3.5:2b", isSavedProvider: true), "qwen3.5:2b")
    }

    func test_connectKeepsAModelTheUserChoseAndReplacesALeftover() {
        var drafts = OpenAICompatibleModelDrafts()
        XCTAssertEqual(drafts.choice(savedModel: "mine", isDrafting: false, isConnected: true).modelName, "mine")
        XCTAssertNil(drafts.choice(savedModel: "left-over", isDrafting: false, isConnected: false).modelName)
        XCTAssertNil(drafts.choice(savedModel: "left-over", isDrafting: true, isConnected: false).modelName)

        _ = drafts.typeModel("mine", isDrafting: false)
        XCTAssertEqual(drafts.choice(savedModel: "mine", isDrafting: false, isConnected: false).modelName, "mine")
        XCTAssertNil(drafts.choice(savedModel: "  ", isDrafting: false, isConnected: true).modelName)
    }

    func test_clearingTheModelKeepsItsFieldOpen() {
        var drafts = OpenAICompatibleModelDrafts()
        XCTAssertFalse(drafts.entersModelManually)
        XCTAssertEqual(drafts.typeModel("", isDrafting: false), "")
        XCTAssertTrue(drafts.entersModelManually)
        _ = drafts.pickModel("listed", isDrafting: false)
        XCTAssertFalse(drafts.entersModelManually)
    }
}
