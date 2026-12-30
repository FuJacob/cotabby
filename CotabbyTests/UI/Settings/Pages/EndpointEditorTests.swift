import XCTest
@testable import Cotabby

/// The rules of editing an endpoint: looking at another server changes nothing until Connect, a key shows
/// only beside the server it was saved for, and the status names the one thing that helps. What Connect
/// itself sends is covered by `OpenAICompatibleEndpointConnectorTests`; nothing here reaches a network.
@MainActor
final class EndpointEditorTests: XCTestCase {
    private var settings: SuggestionSettingsModel!
    private var connection: OpenAICompatibleConnectionModel!
    private var editor: EndpointEditor!

    override func setUp() async throws {
        let services = try SettingsServicesFixture.make(directory: makeTemporaryDirectory())
        settings = services.settings
        connection = services.connection
        try settings.approveOpenAICompatibleEndpoint(baseURLString: "http://127.0.0.1:11434/v1", provider: .ollama)
        settings.setOpenAICompatibleModelName("gemma3:4b")
        editor = TestLifetime.retain(EndpointEditor(settings: settings, connection: connection))
    }

    // MARK: - Drafts

    func test_lookingAtAnotherProviderChangesNothingSaved() {
        editor.selectProvider(.openAI)
        XCTAssertEqual(editor.address, "https://api.openai.com/v1")
        XCTAssertEqual(editor.modelName, "", "The saved model belongs to the other server")
        editor.pickModel("gpt-6-luna")
        editor.setAPIMode(.chatCompletions)

        XCTAssertEqual(editor.modelName, "gpt-6-luna")
        XCTAssertEqual(settings.openAICompatibleProvider, .ollama)
        XCTAssertEqual(settings.openAICompatibleBaseURL, "http://127.0.0.1:11434/v1")
        XCTAssertEqual(settings.openAICompatibleModelName, "gemma3:4b")
        XCTAssertEqual(editor.summary.action, .connect)
        XCTAssertEqual(editor.summary.note, "Still using your saved endpoint")

        editor.selectProvider(.ollama)
        XCTAssertFalse(editor.isDrafting)
    }

    func test_aModelForTheServerInUseIsSavedAtOnce() {
        editor.pickModel("qwen3.5:2b")
        XCTAssertEqual(settings.openAICompatibleModelName, "qwen3.5:2b")
    }

    func test_typingTheSavedAddressAgainIsNoChange() {
        editor.setAddress("http://localhost:9999/v1")
        XCTAssertTrue(editor.isDrafting)
        XCTAssertEqual(editor.usualAddress, "http://127.0.0.1:11434/v1")
        editor.setAddress("http://127.0.0.1:11434/v1")
        XCTAssertFalse(editor.isDrafting)
        XCTAssertNil(editor.usualAddress)
    }

    func test_onlyARefusedAddressIsReportedWhileTyping() {
        editor.setAddress("htt")
        XCTAssertNil(editor.addressProblem)
        editor.setAddress("http://models.example.com/v1")
        XCTAssertNotNil(editor.addressProblem)
        editor.setAddress("https://models.example.com/v1")
        XCTAssertNil(editor.addressProblem)
    }

    // MARK: - Keys

    func test_nothingIsReadUntilTheUserActs() throws {
        try settings.saveOpenAICompatibleAPIKey("secret", for: editor.owner)
        XCTAssertFalse(editor.hasReadKey)
        XCTAssertEqual(editor.key, "")
        editor.readSavedKeyIfNeeded()
        XCTAssertEqual(editor.key, "secret")
    }

    func test_aKeyNeverFollowsTheAddressToAnotherServer() throws {
        try settings.saveOpenAICompatibleAPIKey("secret", for: editor.owner)
        editor.readSavedKeyIfNeeded()
        editor.setAddress("https://elsewhere.example.com/v1")
        XCTAssertEqual(editor.key, "")
        editor.setKey("typed for elsewhere")
        editor.selectProvider(.openAI)
        XCTAssertEqual(editor.key, "")
        editor.selectProvider(.ollama)
        XCTAssertEqual(editor.key, "secret")
    }

    func test_removingAKeyDeletesOnlyThatServersKey() throws {
        try settings.saveOpenAICompatibleAPIKey("secret", for: editor.owner)
        editor.setAddress("https://elsewhere.example.com/v1")
        editor.removeKey()
        editor.setAddress("http://127.0.0.1:11434/v1")
        XCTAssertEqual(editor.key, "secret")
    }

    func test_anEditedKeyWaitsForConnect() {
        editor.setKey("new")
        XCTAssertEqual(editor.summary.action, .connect)
        XCTAssertNil(try settings.openAICompatibleAPIKey())
    }

    func test_aHostedServiceIsNotAskedWithoutAKey() {
        editor.selectProvider(.openAI)
        editor.connect()
        XCTAssertNotNil(editor.keyError)
        XCTAssertEqual(connection.state, .idle)
        XCTAssertEqual(settings.openAICompatibleProvider, .ollama)
    }

    func test_aRefusedAddressKeepsTheSavedEndpoint() async {
        editor.setAddress("http://models.example.com/v1")
        editor.connect()
        for _ in 0..<200 where editor.keyError == nil { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNotNil(editor.keyError)
        XCTAssertTrue(editor.isDrafting)
        XCTAssertEqual(settings.openAICompatibleBaseURL, "http://127.0.0.1:11434/v1")
        XCTAssertEqual(connection.state, .idle)
    }

    // MARK: - Extra parameters

    func test_extraParametersAreSavedOnlyWhenValid() {
        editor.setParameters("{not json")
        editor.saveParameters()
        XCTAssertNotNil(editor.parametersError)
        XCTAssertEqual(settings.openAICompatibleExtraParameters(for: editor.owner), "")

        editor.setParameters(#"{"think": false}"#)
        XCTAssertNil(editor.parametersError)
        editor.saveParameters()
        XCTAssertFalse(editor.hasUnsavedParameters)
        XCTAssertEqual(settings.openAICompatibleExtraParameters(for: editor.owner), #"{"think": false}"#)
    }

    func test_whatWasTypedForOneServerIsDroppedWithIt() {
        editor.setParameters(#"{"think": false}"#)
        editor.pickModel("other")
        editor.serverChanged()
        XCTAssertFalse(editor.hasUnsavedParameters)
    }

    // MARK: - Status

    func test_theStatusNamesTheOneThingThatHelps() {
        func summary(_ change: (inout EndpointConnectionSummary.Input) -> Void) -> EndpointConnectionSummary {
            var input = EndpointConnectionSummary.Input()
            change(&input)
            return .resolve(input)
        }
        XCTAssertEqual(summary { _ in }.action, .test)
        XCTAssertNil(summary { $0.state = .connecting }.action)
        XCTAssertNil(summary { $0.health = .testing }.action)

        let unapproved = summary {
            $0.isApproved = false
            $0.configurationError = "Press Connect."
            $0.state = .failed("Press Connect.")
        }
        XCTAssertEqual(unapproved.action, .connect)
        XCTAssertEqual(unapproved.problem, "Press Connect.")

        let failed = summary { $0.state = .failed("The whole error.") }
        XCTAssertEqual(failed.action, .retry)
        XCTAssertEqual(failed.problem, "The whole error.")
        XCTAssertEqual(failed.tone, .attention)

        let refused = summary {
            $0.state = .ready(modelCount: 2)
            $0.health = .failing(.init(kind: .rejected, message: "No."))
        }
        XCTAssertEqual(refused.problem, "No.")

        // Suggestions can work although nobody has asked for the list of models since launch.
        XCTAssertEqual(summary { $0.health = .working(model: "m", latencyMilliseconds: 240) }.word, "Working, 240 ms")
        XCTAssertEqual(summary { $0.configurationError = "Choose a model." }.word, "Choose a model")
    }

    func test_aServerWithoutAModelListIsNotAProblem() {
        var input = EndpointConnectionSummary.Input()
        input.state = .failed("HTTP 404")
        input.lacksModelList = true
        let summary = EndpointConnectionSummary.resolve(input)
        XCTAssertNil(summary.problem)
        XCTAssertEqual(summary.word, "Connected")
    }
}
