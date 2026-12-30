import XCTest
@testable import Cotabby

/// What the endpoint's model menu lists for short, long and incomplete lists of models.
@MainActor
final class EndpointModelMenuTests: XCTestCase {
    private func menu(_ models: [String], chosen: String = "", provider: OpenAICompatibleProvider = .custom) -> EndpointModelMenu {
        EndpointModelMenu(choices: .init(catalog: models, profile: provider.profile), chosen: chosen)
    }

    func test_modelsThatSuitSuggestionsComeFirst() {
        let sections = menu(["gpt-6.3-astra", "gpt-5-nano", "gpt-6-luna", "whisper-1"], provider: .openAI).sections
        XCTAssertEqual(sections.map(\.title), ["Recommended", "Also on this endpoint", "Won't work well"])
        XCTAssertEqual(sections.map(\.models), [["gpt-6-luna"], ["gpt-5-nano"], ["gpt-6.3-astra"]])
    }

    func test_theChosenModelIsInTheMenuEvenIfTheServerNoLongerListsIt() {
        XCTAssertEqual(menu(["a", "b"], chosen: "gone").unlisted, "gone")
        XCTAssertNil(menu(["a", "b"], chosen: "a").unlisted)
        XCTAssertNil(menu(["a", "b"]).unlisted)
        XCTAssertTrue(menu([], chosen: "typed").sections.isEmpty, "One typed name is not a list to choose from")
    }

    func test_aLongListIsSortedByMaker() throws {
        let short = (1...EndpointModelMenu.longestFlatList).map { "lab-a/model-\($0)" }
        XCTAssertEqual(menu(short).sections.first?.models, short)

        let section = try XCTUnwrap(menu(short + ["lab-b/one", "plain", "/odd"]).sections.first)
        XCTAssertEqual(section.models, ["plain", "/odd"])
        XCTAssertEqual(section.makers.map(\.name), ["lab-a", "lab-b"])
        XCTAssertEqual(section.makers.map(\.models), [short, ["lab-b/one"]])
    }
}
