import AppKit
import XCTest
@testable import Cotabby

/// What setup may not do behind the user's back: switch engines before Continue, undo a newer choice, or
/// hold on to the keyboard once the sample is over.
@MainActor
final class SetupNewerChoiceTests: XCTestCase {
    // MARK: - A separate engine on battery

    func test_anEndpointModelWaitsForContinue() async throws {
        let model = try SetupModelFixture.make(
            directory: makeTemporaryDirectory(), step: .engineDetails, endpointAnswers: true
        )
        let (settings, connection, power) = (model.services.settings, model.services.connection, model.services.powerSource)
        settings.setPowerBasedModelSwitchingEnabled(true)
        settings.chooseEngine(.appleIntelligence, localModel: nil, on: power.source)
        model.chooseEngine(.openAICompatible)
        let editor = TestLifetime.retain(EndpointEditor(
            settings: settings, connection: connection, powerSource: power, choosesEngine: false
        ))
        editor.connect()
        for _ in 0..<400 where settings.openAICompatibleModelName != "gemma3:4b" {
            try await Task.sleep(for: .milliseconds(5))
        }
        editor.pickModel("another")
        XCTAssertEqual(settings.openAICompatibleModelName, "another")
        XCTAssertEqual(settings.powerProfile(for: power.source), .appleIntelligence)

        model.confirmEndpoint()
        XCTAssertEqual(settings.powerProfile(for: power.source), .openAICompatible(modelName: "another"))
        XCTAssertEqual(settings.selectedEngine, .openAICompatible)
    }

    func test_aFinishedDownloadKeepsANewerEngine() async throws {
        let (model, runtime, directory, quick) = try makeModelWithoutQuick()
        let (settings, power) = (model.services.settings, model.services.powerSource)
        settings.setPowerBasedModelSwitchingEnabled(true)
        model.adoptDownload(.quick)
        settings.chooseEngine(.appleIntelligence, localModel: nil, on: power.source)
        try install(quick, in: directory, runtime)
        model.useChosenModelIfAvailable()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(settings.powerProfile(for: power.source), .appleIntelligence)
        XCTAssertEqual(settings.selectedEngine, .appleIntelligence)
        XCTAssertNotEqual(runtime.selectedModelFilename, quick)
    }

    func test_aFinishedDownloadIsSavedForThePowerSource() async throws {
        let (model, runtime, directory, quick) = try makeModelWithoutQuick()
        let (settings, power) = (model.services.settings, model.services.powerSource)
        settings.setPowerBasedModelSwitchingEnabled(true)
        model.adoptDownload(.quick)
        try install(quick, in: directory, runtime)
        model.useChosenModelIfAvailable()
        XCTAssertEqual(settings.powerProfile(for: power.source), .llama(filename: quick))
        await waitUntil { runtime.selectedModelFilename == quick }
        XCTAssertEqual(runtime.selectedModelFilename, quick)
    }

    // MARK: - A newer model

    func test_anotherDownloadDoesNotBringSetupsModelBack() async throws {
        let (model, runtime, directory, quick) = try makeModelWithoutQuick()
        model.adoptDownload(.quick)
        try install(quick, in: directory, runtime)
        model.useChosenModelIfAvailable()
        await waitUntil { runtime.selectedModelFilename == quick }
        XCTAssertEqual(runtime.selectedModelFilename, quick)
        // The task that chose it ends on the next pass.
        try await Task.sleep(for: .milliseconds(100))

        runtime.selectModelWithoutLoading("alpha.gguf")
        try install("beta.gguf", in: directory, runtime)
        model.useChosenModelIfAvailable()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(runtime.selectedModelFilename, "alpha.gguf")
    }

    func test_aModelChosenDuringTheDownloadIsKept() async throws {
        for isSwitching in [false, true] {
            let (model, runtime, directory, quick) = try makeModelWithoutQuick()
            let (settings, power) = (model.services.settings, model.services.powerSource)
            try install("beta.gguf", in: directory, runtime)
            settings.setPowerBasedModelSwitchingEnabled(isSwitching)
            model.adoptDownload(.quick)
            if isSwitching { settings.setPowerProfile(.llama(filename: "beta.gguf"), for: power.source) }
            runtime.selectModelWithoutLoading("beta.gguf")
            try install(quick, in: directory, runtime)
            model.useChosenModelIfAvailable()
            try await Task.sleep(for: .milliseconds(400))
            XCTAssertEqual(runtime.selectedModelFilename, "beta.gguf")
            if isSwitching {
                XCTAssertEqual(settings.powerProfile(for: power.source), .llama(filename: "beta.gguf"))
            }
        }
    }

    // MARK: - Set up later

    func test_setUpLaterRestoresTheEngineFromBeforeAMissingModel() throws {
        for isSwitching in [false, true] {
            let (model, _, _, _) = try makeModelWithoutQuick()
            let (settings, power) = (model.services.settings, model.services.powerSource)
            settings.setPowerBasedModelSwitchingEnabled(isSwitching)
            settings.chooseEngine(.appleIntelligence, localModel: nil, on: power.source)
            model.adoptDownload(.quick)
            XCTAssertEqual(settings.selectedEngine, .llamaOpenSource)
            model.setUpLater()
            XCTAssertEqual(settings.selectedEngine, .appleIntelligence)
            if isSwitching { XCTAssertEqual(settings.powerProfile(for: power.source), .appleIntelligence) }
        }
    }

    func test_setUpLaterKeepsAModelChosenSince() throws {
        for isSwitching in [false, true] {
            let (model, runtime, _, _) = try makeModelWithoutQuick()
            let (settings, power) = (model.services.settings, model.services.powerSource)
            settings.setPowerBasedModelSwitchingEnabled(isSwitching)
            settings.chooseEngine(.appleIntelligence, localModel: nil, on: power.source)
            model.adoptDownload(.quick)
            if isSwitching { settings.setPowerProfile(.llama(filename: "alpha.gguf"), for: power.source) }
            runtime.selectModelWithoutLoading("alpha.gguf")
            model.setUpLater()
            XCTAssertEqual(settings.selectedEngine, .llamaOpenSource)
            if isSwitching {
                XCTAssertEqual(settings.powerProfile(for: power.source), .llama(filename: "alpha.gguf"))
            }
        }
    }

    // MARK: - An endpoint without a list

    func test_anEndpointThatWritesTextIsReadyWithoutItsList() async throws {
        for code in [404, 500] {
            let connection = ScriptedEndpoint.makeConnection(listing: .status(code))
            let base = try SetupModelFixture.make(directory: makeTemporaryDirectory(), step: .engineDetails).services
            let settings = base.settings
            _ = try settings.approveOpenAICompatibleEndpoint(baseURLString: "http://127.0.0.1:11434/v1", provider: .ollama)
            settings.setOpenAICompatibleModelName("gemma3:4b")
            func isReady() -> Bool {
                OnboardingEndpointSetupRules.isEndpointReady(
                    state: connection.state, catalog: [], modelName: settings.openAICompatibleModelName,
                    profile: settings.openAICompatibleProvider.profile, health: connection.health,
                    worksWithoutList: connection.worksWithoutList
                )
            }
            let connector = OpenAICompatibleEndpointConnector(settings: settings, connection: connection)
            await connector.refreshApproved()
            XCTAssertFalse(isReady(), "\(code)")
            await connector.retry()
            XCTAssertTrue(connection.hasWorkedSinceListing, "\(code)")
            XCTAssertTrue(isReady(), "\(code)")

            await connector.refreshApproved()
            XCTAssertTrue(connection.health.provesTextGeneration(by: "gemma3:4b"), "\(code)")
            XCTAssertTrue(isReady(), "The same answer again is no news, so going Back does not block Continue")

            ScriptedEndpoint.answer(.offline)
            await connector.refreshApproved()
            XCTAssertFalse(isReady(), "A server that gives no answer may be down")
            ScriptedEndpoint.answer(.status(code))
            await connector.retry()
            XCTAssertTrue(isReady(), "\(code)")

            settings.setOpenAICompatibleModelName("another")
            XCTAssertFalse(isReady(), "Only the model that wrote text is known to work")
        }
    }

    /// Continue selects the engine, and the app then lists the models again. That list failing as it did when
    /// the model wrote text is no news, so nothing may call the endpoint broken.
    func test_continueKeepsAnEndpointThatWritesTextWithoutItsList() async throws {
        for code in [404, 500] {
            let (model, connection) = try await makeModelWritingTextWithoutAList(code)
            assertEndpointWorks(model, "\(code)")
            try await pressContinue(model)
            XCTAssertNotNil(connection.state.failureDetail, "\(code)")
            XCTAssertEqual(ScriptedEndpoint.requestedPaths.last, "/v1/models", "Continue sends no test of its own")
            assertEndpointWorks(model, "\(code)")

            // Switching to another engine and back lists them once more.
            try await listModelsAsTheAppDoes(model)
            assertEndpointWorks(model, "\(code)")

            // From here on a failed suggestion is the problem to show, not the list.
            connection.recordGenerationFailure(URLError(.cannotConnectToHost), generation: connection.healthGeneration)
            XCTAssertEqual(endpointStatus(model).message, "Can't reach endpoint", "\(code)")
            XCTAssertEqual(connection.attentionDetail, connection.health.failure?.message, "\(code)")
            XCTAssertEqual(makeEditor(model).summary.problem, connection.health.failure?.message, "\(code)")
        }
    }

    func test_continueShowsAServerThatWentDown() async throws {
        let (model, connection) = try await makeModelWritingTextWithoutAList(500)
        ScriptedEndpoint.answer(.offline)
        try await pressContinue(model)
        XCTAssertEqual(endpointStatus(model).message, "Can't reach endpoint")
        XCTAssertNotNil(connection.attentionDetail)
        XCTAssertEqual(makeEditor(model).summary.action, .retry)

        // It answers again, but has not been seen writing text since it was down.
        ScriptedEndpoint.answer(.status(500))
        try await listModelsAsTheAppDoes(model)
        XCTAssertEqual(endpointStatus(model).message, "Endpoint error")
    }

    /// A list that fails another way than before is news: here the server now refuses the key.
    func test_continueShowsAListThatFailsAnotherWay() async throws {
        let (model, connection) = try await makeModelWritingTextWithoutAList(500)
        ScriptedEndpoint.answer(.status(401))
        try await pressContinue(model)
        XCTAssertEqual(endpointStatus(model).message, "Endpoint refused the request")
        XCTAssertNotNil(connection.attentionDetail)
        XCTAssertEqual(makeEditor(model).summary.action, .retry)
    }

    /// Only the model that wrote text is known to work, and only on the server it did so on.
    func test_anotherModelOrServerHasToShowItWorks() async throws {
        for isOtherServer in [false, true] {
            for changesBeforeContinue in [false, true] {
                let (model, connection) = try await makeModelWritingTextWithoutAList(500)
                // What `CotabbyAppEnvironment` does when the model, or the server or its key, changes.
                func change() {
                    if isOtherServer { return connection.invalidate() }
                    model.services.settings.setOpenAICompatibleModelName("another")
                    connection.resetHealth()
                }
                if changesBeforeContinue { change() }
                try await pressContinue(model)
                if !changesBeforeContinue {
                    assertEndpointWorks(model)
                    change()
                    try await listModelsAsTheAppDoes(model)
                }
                XCTAssertEqual(endpointStatus(model).message, "Endpoint error")
                XCTAssertNotNil(connection.attentionDetail)
                XCTAssertEqual(makeEditor(model).summary.action, .retry)
            }
        }
    }

    // MARK: - The practice field

    func test_tabLeavesTheFieldOnceTheSampleIsOver() throws {
        let (field, window) = makeFieldInWindow()
        field.insertText("x", replacementRange: field.selectedRange())
        XCTAssertTrue(field.handleKey(try key(48, at: 1)))
        XCTAssertFalse(window.firstResponder === field)
    }

    func test_oneTabTooManyStaysInTheField() throws {
        let (field, window) = makeFieldInWindow()
        XCTAssertTrue(field.handleKey(try key(50, at: 10)))
        XCTAssertFalse(field.script.isRunning)
        XCTAssertTrue(field.handleKey(try key(48, at: 10.3)))
        XCTAssertTrue(window.firstResponder === field)
        XCTAssertTrue(field.handleKey(try key(48, at: 12)))
        XCTAssertFalse(window.firstResponder === field)
    }

    func test_textKeptByAnInputMethodEndsTheSample() {
        let (field, _) = makeFieldInWindow()
        field.setMarkedText("n", selectedRange: NSRange(location: 1, length: 0), replacementRange: field.selectedRange())
        XCTAssertTrue(field.script.isRunning)
        field.unmarkText()
        XCTAssertFalse(field.script.isRunning)
    }

    // MARK: - Helpers

    /// Setup on the endpoint page once "Connect" has shown that the model writes text, although the endpoint
    /// answers `code` when asked for its models.
    private func makeModelWritingTextWithoutAList(
        _ code: Int
    ) async throws -> (SetupModel, OpenAICompatibleConnectionModel) {
        let connection = ScriptedEndpoint.makeConnection(listing: .status(code))
        let base = try SetupModelFixture.make(directory: makeTemporaryDirectory()).services
        _ = try base.settings.approveOpenAICompatibleEndpoint(baseURLString: "http://127.0.0.1:11434/v1", provider: .ollama)
        base.settings.setOpenAICompatibleModelName("gemma3:4b")
        let model = TestLifetime.retain(SetupModel(
            services: .init(
                permissions: base.permissions, guidance: base.guidance, runtime: base.runtime, downloads: base.downloads,
                settings: base.settings, appleIntelligence: base.appleIntelligence, connection: connection,
                powerSource: base.powerSource
            ),
            startingAt: .engineDetails, isReturningUser: true, onStepChange: { _ in }, onFinish: {}
        ))
        model.chooseEngine(.openAICompatible)
        let connector = OpenAICompatibleEndpointConnector(settings: base.settings, connection: connection)
        await connector.refreshApproved()
        await connector.retry()
        XCTAssertTrue(connection.hasWorkedSinceListing)
        return (model, connection)
    }

    private func pressContinue(_ model: SetupModel) async throws {
        model.confirmEndpoint()
        XCTAssertEqual(model.services.settings.selectedEngine, .openAICompatible)
        try await listModelsAsTheAppDoes(model)
    }

    /// What `CotabbyAppEnvironment` does each time the endpoint becomes the engine in use.
    private func listModelsAsTheAppDoes(_ model: SetupModel) async throws {
        await model.services.connection.refresh(
            configuration: try model.services.settings.openAICompatibleApprovedConfiguration, apiKey: nil
        )
    }

    /// What Home shows, and the menu bar panel when nothing about the app in use comes first.
    private func endpointStatus(_ model: SetupModel) -> MenuBarStatus {
        let services = model.services
        return MenuBarStatusResolver.resolve(CotabbyStatusServices(
            permissionManager: services.permissions, runtimeModel: services.runtime,
            suggestionSettings: services.settings, connectionModel: services.connection,
            appleIntelligence: services.appleIntelligence, lowPowerModeMonitor: LowPowerModeMonitor()
        ).everywhereInput)
    }

    private func makeEditor(_ model: SetupModel) -> EndpointEditor {
        TestLifetime.retain(EndpointEditor(
            settings: model.services.settings, connection: model.services.connection,
            powerSource: model.services.powerSource
        ))
    }

    /// Home and the menu, the dot in the sidebar, and the Engine page agree.
    private func assertEndpointWorks(_ model: SetupModel, _ message: String = "", line: UInt = #line) {
        // Before Continue another engine is in use, and the status is about that one.
        if model.services.settings.selectedEngine == .openAICompatible {
            XCTAssertEqual(endpointStatus(model).message, "Ready", message, line: line)
        }
        XCTAssertNil(model.services.connection.attentionDetail, message, line: line)
        XCTAssertEqual(makeEditor(model).summary.tone, .good, message, line: line)
    }

    private func makeModelWithoutQuick() throws -> (SetupModel, RuntimeBootstrapModel, URL, String) {
        let directory = try makeTemporaryDirectory()
        let manager = try GatedModelLoader().makeManager(in: directory, filenames: ["alpha.gguf"])
        let runtime = TestLifetime.retain(
            RuntimeBootstrapModel(runtimeManager: manager, userDefaults: IsolatedUserDefaults.make())
        )
        runtime.refreshAvailableModels()
        let base = try SetupModelFixture.make(directory: directory).services
        let model = TestLifetime.retain(SetupModel(
            services: .init(
                permissions: base.permissions, guidance: base.guidance, runtime: runtime, downloads: base.downloads,
                settings: base.settings, appleIntelligence: base.appleIntelligence, connection: base.connection,
                powerSource: base.powerSource
            ),
            startingAt: .engineDetails, isReturningUser: true, onStepChange: { _ in }, onFinish: {}
        ))
        model.chooseEngine(.llamaOpenSource)
        return (model, runtime, directory, try XCTUnwrap(model.model(for: .quick)).filename)
    }

    private func install(_ filename: String, in directory: URL, _ runtime: RuntimeBootstrapModel) throws {
        try Data("not a real model".utf8).write(to: directory.appendingPathComponent(filename))
        runtime.refreshAvailableModels()
    }

    private func waitUntil(_ isDone: () -> Bool) async {
        for _ in 0..<400 where !isDone() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    private func makeFieldInWindow() -> (SetupTryItTextView, NSWindow) {
        let field = TestLifetime.retain(SetupTryItTextView(frame: NSRect(x: 0, y: 0, width: 560, height: 50)))
        field.configure()
        field.begin(SetupTryItScript())
        let window = NSWindow(contentRect: field.bounds, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        TestLifetime.retain(window)
        window.contentView = field
        window.makeFirstResponder(field)
        return (field, window)
    }

    /// 48 is Tab. 50 is the key above it, which accepts everything.
    private func key(_ code: UInt16, at time: TimeInterval) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: time, windowNumber: 0, context: nil,
            characters: code == 48 ? "\t" : "`", charactersIgnoringModifiers: code == 48 ? "\t" : "`",
            isARepeat: false, keyCode: code
        ))
    }
}
