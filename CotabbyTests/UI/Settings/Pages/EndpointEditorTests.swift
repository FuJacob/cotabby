import XCTest
@testable import Cotabby

/// The rules of editing an endpoint: looking at another server changes nothing until Connect, a key shows
/// only beside the server it was saved for, and the status names the one thing that helps. What Connect
/// itself sends is covered by `OpenAICompatibleEndpointConnectorTests`; nothing here reaches a network.
@MainActor
final class EndpointEditorTests: XCTestCase {
    private var settings: SuggestionSettingsModel!
    private var connection: OpenAICompatibleConnectionModel!
    private var powerSource: PowerSourceMonitor!
    private var editor: EndpointEditor!

    override func setUp() async throws {
        let services = try SettingsServicesFixture.make(directory: makeTemporaryDirectory())
        settings = services.settings
        connection = services.connection
        powerSource = services.powerSourceMonitor
        try settings.approveOpenAICompatibleEndpoint(baseURLString: "http://127.0.0.1:11434/v1", provider: .ollama)
        settings.setOpenAICompatibleModelName("gemma3:4b")
        editor = makeEditor()
    }

    private func makeEditor() -> EndpointEditor {
        TestLifetime.retain(EndpointEditor(settings: settings, connection: connection, powerSource: powerSource))
    }

    /// The approved server, chosen as the engine and answering as `listing` says.
    private func answer(_ listing: ScriptedEndpoint.Listing) {
        settings.selectEngine(.openAICompatible)
        connection = ScriptedEndpoint.makeConnection(listing: listing)
        editor = makeEditor()
    }

    private func waitForTheTest() async {
        for _ in 0..<400 where connection.health == .unknown || connection.health == .testing {
            try? await Task.sleep(for: .milliseconds(5))
        }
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
        editor.askToRemoveKey()
        editor.removeKey()
        editor.setAddress("http://127.0.0.1:11434/v1")
        XCTAssertEqual(editor.key, "secret")
    }

    /// The welcome guide can connect another server while the question is open.
    func test_theAnswerIsOnlyForTheServerTheQuestionWasAbout() throws {
        answer(.models(["gemma3:4b"]))
        for pageHasNoticed in [true, false] {
            try settings.approveOpenAICompatibleEndpoint(baseURLString: "http://127.0.0.1:11434/v1", provider: .ollama)
            try settings.saveOpenAICompatibleAPIKey("secret", for: editor.owner)
            editor.readSavedKeyIfNeeded()
            XCTAssertEqual(editor.key, "secret")
            editor.setKey("")
            editor.connect()
            XCTAssertTrue(editor.isConfirmingKeyRemoval)

            try settings.approveOpenAICompatibleEndpoint(baseURLString: "http://127.0.0.1:1234/v1", provider: .custom)
            try settings.saveOpenAICompatibleAPIKey("other", for: editor.owner)
            if pageHasNoticed {
                editor.serverChanged()
                XCTAssertFalse(editor.isConfirmingKeyRemoval)
            }
            editor.removeKey()

            XCTAssertEqual(try settings.openAICompatibleAPIKey(), "other")
            XCTAssertEqual(ScriptedEndpoint.requestedPaths, [])
            editor.isConfirmingKeyRemoval = false
        }
    }

    func test_anEditedKeyWaitsForConnect() {
        editor.setKey("new")
        XCTAssertEqual(editor.summary.action, .connect)
        XCTAssertNil(try settings.openAICompatibleAPIKey())
    }

    func test_anEmptiedKeyIsDeletedOnlyAfterTheQuestion() async throws {
        answer(.models(["gemma3:4b"]))
        try settings.saveOpenAICompatibleAPIKey("secret", for: editor.owner)
        // Typed and taken out again before the saved key was ever read, so the field looks as it did.
        editor.setKey("s")
        let model = settings.openAICompatibleModelName
        editor.typeModel("half-typed")
        for emptied in ["", "  "] {
            editor.setKey(emptied)
            editor.connect()
            XCTAssertTrue(editor.isConfirmingKeyRemoval)
            XCTAssertEqual(try settings.openAICompatibleAPIKey(), "secret")
            XCTAssertEqual(ScriptedEndpoint.requestedPaths, [], "Nothing is sent before the answer")
            editor.isConfirmingKeyRemoval = false
            editor.keepKey()
            XCTAssertEqual(editor.key, "secret")
            XCTAssertEqual(settings.openAICompatibleModelName, model, "Saying no changes nothing")
        }

        editor.setKey("")
        editor.connect()
        editor.removeKey()
        await waitForTheTest()
        XCTAssertNil(try settings.openAICompatibleAPIKey())
        XCTAssertEqual(ScriptedEndpoint.requestedPaths, ["/v1/models", "/v1/chat/completions"], "It goes on to connect")
        XCTAssertEqual(ScriptedEndpoint.sentKeys, [nil, nil])
    }

    func test_keepingAKeyLeavesAnUnsavedOneAlone() throws {
        try settings.saveOpenAICompatibleAPIKey("secret", for: editor.owner)
        editor.readSavedKeyIfNeeded()
        editor.setKey("new")
        editor.askToRemoveKey()
        editor.keepKey()
        XCTAssertEqual(editor.key, "new")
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

    // MARK: - Checking again

    /// Connect stops when the models cannot be listed. Such a server may still write suggestions, and only
    /// a test can tell.
    func test_tryAgainTestsAServerThatCannotListItsModels() async throws {
        answer(.status(500))
        try settings.saveOpenAICompatibleAPIKey("secret", for: editor.owner)
        await editor.connector.refreshApproved()
        XCTAssertEqual(editor.summary.action, .retry)
        XCTAssertNotNil(connection.attentionDetail)
        editor.connect()
        await waitForTheTest()
        XCTAssertTrue(connection.health.provesTextGeneration(by: "gemma3:4b"), "\(connection.health)")
        XCTAssertNil(editor.summary.problem, "The list still fails, but the endpoint was just seen working")
        XCTAssertEqual(editor.summary.tone, .good)
        XCTAssertNil(connection.attentionDetail, "The sidebar's dot agrees with the row")
        XCTAssertEqual(ScriptedEndpoint.sentKeys, Array(repeating: "Bearer secret", count: 3))
    }

    /// Suggestions can work before the page first asks for the models. If the server has gone wrong since,
    /// that earlier success must not hide it, and the next one ends it.
    func test_aSuccessFromBeforeTheListFailedDoesNotHideTheFailure() async {
        func recordSuccess() {
            connection.recordGenerationSuccess(model: "gemma3:4b", latency: 0.2, generation: connection.healthGeneration)
        }
        answer(.status(500))
        recordSuccess()
        XCTAssertEqual(editor.summary.tone, .good)

        await editor.connector.refreshApproved()
        XCTAssertTrue(connection.health.provesTextGeneration(by: "gemma3:4b"), "Listing leaves health alone")
        XCTAssertNotNil(editor.summary.problem)
        XCTAssertEqual(editor.summary.action, .retry)
        XCTAssertNotNil(connection.attentionDetail)

        recordSuccess()
        XCTAssertEqual(editor.summary.tone, .good)
        XCTAssertNil(connection.attentionDetail)

        // Another model starts health over, but the list that failed is the same for every model.
        connection.resetHealth()
        XCTAssertNil(editor.summary.problem)
        XCTAssertNil(connection.attentionDetail)
    }

    /// "Try again" sends no test when a suggestion worked while the models were being listed.
    func test_aSuccessWhileTheListIsFailingCounts() async throws {
        let release = DispatchSemaphore(value: 0)
        answer(.heldStatus(500, release: release))
        let retry = Task { await editor.connector.retry() }
        for _ in 0..<400 where ScriptedEndpoint.requestedPaths.isEmpty {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(connection.state, .connecting)
        connection.recordGenerationSuccess(model: "gemma3:4b", latency: 0.2, generation: connection.healthGeneration)
        release.signal()
        await retry.value
        XCTAssertNotNil(connection.state.failureDetail)
        XCTAssertEqual(ScriptedEndpoint.requestedPaths, ["/v1/models"])
        XCTAssertNil(editor.summary.problem)
        XCTAssertNil(connection.attentionDetail)
    }

    /// A suggestion that already had its key can finish after the key became unreadable.
    func test_anEarlierRequestDoesNotHideAnUnreadableKey() {
        let sentBefore = connection.healthGeneration
        connection.setFailure(KeychainCredentialError(status: errSecInteractionNotAllowed, subject: .apiKey))
        connection.recordGenerationSuccess(model: "gemma3:4b", latency: 0.2, generation: sentBefore)
        XCTAssertNotNil(connection.attentionDetail)
        XCTAssertEqual(editor.summary.action, .retry)
        XCTAssertNotNil(editor.summary.problem)
    }

    // MARK: - Model

    func test_aChosenModelBelongsToThePowerSourceInUse() {
        settings.setPowerBasedModelSwitchingEnabled(true)
        for source in PowerSource.allCases { settings.setPowerProfile(.openAICompatible(modelName: "old"), for: source) }
        editor.pickModel("new")
        XCTAssertEqual(settings.openAICompatibleModelName, "new")
        for source in PowerSource.allCases {
            let expected = source == powerSource.source ? "new" : "old"
            XCTAssertEqual(settings.powerProfile(for: source), .openAICompatible(modelName: expected))
        }
    }

    func test_aTypedModelIsUsedOnceFinished() {
        editor.openModelField()
        XCTAssertEqual(editor.typedModelName, "")
        editor.typeModel("qwen3.5")
        editor.typeModel(" qwen3.5:2b ")
        XCTAssertEqual(settings.openAICompatibleModelName, "gemma3:4b", "Half a name is never asked for")
        XCTAssertTrue(editor.hasUnusedTypedModel)
        editor.useTypedModel()
        XCTAssertEqual(settings.openAICompatibleModelName, "qwen3.5:2b")
        XCTAssertFalse(editor.hasUnusedTypedModel)

        editor.typeModel("")
        editor.useTypedModel()
        XCTAssertEqual(settings.openAICompatibleModelName, "qwen3.5:2b", "An emptied field is no choice")
        XCTAssertEqual(editor.typedModelName, "qwen3.5:2b")
    }

    func test_connectUsesAModelNameThatIsStillInTheField() async {
        answer(.status(404))
        editor.selectProvider(.custom)
        editor.setAddress("http://127.0.0.1:9999/v1")
        editor.typeModel("my-model")
        editor.connect()
        await waitForTheTest()
        XCTAssertEqual(settings.openAICompatibleBaseURL, "http://127.0.0.1:9999/v1")
        XCTAssertEqual(settings.openAICompatibleModelName, "my-model")
    }

    func test_aFieldReplacesTheMenuOnlyWhenThereIsNothingToChoose() async {
        func entry() -> EndpointEditor.ModelEntry { editor.modelEntry(editor.modelMenu) }
        answer(.models(["gemma3:4b", "qwen3.5:2b"]))
        XCTAssertEqual(entry(), .menu, "The list is about to be asked for")
        editor.typeModel("half a na")
        await editor.connector.refreshApproved()
        XCTAssertEqual(entry(), .menuAndField, "An unfinished name stays in sight")
        editor.pickModel("gemma3:4b")
        XCTAssertEqual(entry(), .menu)
        XCTAssertNil(editor.modelNote)
        editor.pickModel("gone:1b")
        XCTAssertEqual(editor.modelNote, "Not in this endpoint's list")
        XCTAssertEqual(editor.modelMenu.unlisted, "gone:1b")
        editor.openModelField()
        XCTAssertEqual(entry(), .menuAndField)
        editor.pickModel("gemma3:4b")
        XCTAssertEqual(entry(), .menu, "Choosing from the menu puts the field away")

        // Another server's models are not known before it is connected.
        editor.setAddress("http://127.0.0.1:9999/v1")
        XCTAssertEqual(entry(), .field)
        editor.selectProvider(.openAI)
        XCTAssertEqual(entry(), .menu, "OpenAI has models Cotabby can recommend")

        for listing in [ScriptedEndpoint.Listing.status(404), .status(500), .models([])] {
            answer(listing)
            await editor.connector.refreshApproved()
            XCTAssertEqual(entry(), .field, "\(listing)")
        }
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
