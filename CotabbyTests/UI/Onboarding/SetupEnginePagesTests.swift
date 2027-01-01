import SwiftUI
import XCTest
@testable import Cotabby

/// Choosing the engine, the model and the endpoint in setup. Downloads are paused before their task gets to
/// run, so none opens a connection, and the endpoint is the fixture's, which never reaches a network.
@MainActor
final class SetupEnginePagesTests: XCTestCase {
    // MARK: - Engine

    func test_enginePageDraws() throws {
        try draw(makeModel(step: .engine), name: "engine")
        let model = try makeModel(
            step: .engine, appleIntelligence: .unavailable("Apple Intelligence is turned off in System Settings.")
        )
        try draw(model, name: "engine-no-apple-intelligence")
    }

    // MARK: - Model

    func test_everyStateOfADownloadDraws() throws {
        let states: [(String, ModelDownloadState)] = [
            ("starting", .downloading(progress: nil)), ("downloading", .downloading(progress: 0.42)),
            ("paused", .paused(progress: 0.42)),
            ("failed", .failed("The Internet connection appears to be offline. " + String(repeating: "More. ", count: 60)))
        ]
        for (name, state) in states {
            let model = try makeModel(engine: .llamaOpenSource)
            try draw(SetupModelPage(model: model) { $0 == .everyday ? state : .idle }, name: "model-\(name)")
        }
        try draw(SetupModelPage(model: makeModel(engine: .llamaOpenSource)) { _ in .idle }, name: "model")
        try draw(
            SetupModelPage(model: makeModel(engine: .llamaOpenSource)) { $0 == .quick ? .downloaded : .idle },
            name: "model-downloaded"
        )
        let small = try makeModel(engine: .llamaOpenSource, memoryGigabytes: 4)
        try draw(SetupModelPage(model: small) { _ in .idle }, name: "model-little-memory")
    }

    func test_choosingAnotherModelCancelsTheFirstDownload() async throws {
        let model = try makeModel(engine: .llamaOpenSource)
        let (quick, everyday) = try downloadableModels(model)
        let downloads = model.services.downloads
        model.chooseModel(.quick)
        XCTAssertTrue(downloads.state(for: quick).isDownloading)
        model.chooseModel(.everyday)
        downloads.pause(everyday)
        await poll { downloads.state(for: quick) == .idle && downloads.state(for: everyday).isPaused }
        XCTAssertEqual(downloads.state(for: quick), .idle)
        XCTAssertTrue(downloads.state(for: everyday).isPaused)
    }

    /// The models folder is replaced by a file, so the second attempt fails before it would connect. Failing
    /// shows that it was made.
    func test_goingBackToAModelWhoseDownloadIsStoppingStartsItAgain() async throws {
        let directory = try makeTemporaryDirectory().appendingPathComponent("models")
        let model = try SetupModelFixture.make(directory: directory, step: .engineDetails)
        model.chooseEngine(.llamaOpenSource)
        try? FileManager.default.removeItem(at: directory)
        try Data().write(to: directory)
        let (quick, everyday) = try downloadableModels(model)
        let downloads = model.services.downloads
        model.chooseModel(.quick)
        model.chooseModel(.everyday)
        model.chooseModel(.quick)
        func hasFailed() -> Bool {
            if case .failed = downloads.state(for: quick) { return true }
            return false
        }
        await poll { hasFailed() && downloads.state(for: everyday) == .idle }
        XCTAssertTrue(hasFailed())
        XCTAssertEqual(downloads.state(for: everyday), .idle)
    }

    func test_aDownloadStartedElsewhereIsLeftAlone() async throws {
        let model = try makeModel(engine: .llamaOpenSource)
        let (quick, everyday) = try downloadableModels(model)
        let downloads = model.services.downloads
        downloads.download(quick)
        downloads.pause(quick)
        await poll { downloads.state(for: quick).isPaused }
        model.chooseModel(.everyday)
        downloads.pause(everyday)
        await poll { downloads.state(for: everyday).isPaused }
        XCTAssertTrue(downloads.state(for: quick).isPaused)
    }

    func test_continuingWithAnotherEngineCancelsTheDownload() async throws {
        let model = try makeModel(engine: .llamaOpenSource)
        let (quick, _) = try downloadableModels(model)
        model.chooseModel(.quick)
        model.goBack()
        model.chooseEngine(.appleIntelligence)
        model.confirmEngine()
        await poll { model.services.downloads.state(for: quick) == .idle }
        XCTAssertEqual(model.services.downloads.state(for: quick), .idle)
        XCTAssertNil(model.modelTier)
    }

    func test_goingOnWithAPausedDownloadChoosesItAndLeavesItPaused() async throws {
        let model = try makeModel(engine: .llamaOpenSource)
        model.services.settings.selectEngine(.appleIntelligence)
        let (quick, _) = try downloadableModels(model)
        let downloads = model.services.downloads
        downloads.download(quick)
        downloads.pause(quick)
        await poll { downloads.state(for: quick).isPaused }
        model.adoptDownload(.quick)
        XCTAssertEqual(model.modelTier, .quick)
        XCTAssertEqual(model.services.settings.selectedEngine, .llamaOpenSource)
        XCTAssertTrue(downloads.state(for: quick).isPaused)
    }

    func test_aModelChosenWhileTheRuntimeStartsIsUsedOnceItHas() async throws {
        let (model, runtime, loader, chosen) = try await modelWhileTheRuntimeStarts()
        model.chooseModel(.quick)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(runtime.selectedModelFilename, "alpha.gguf", "ignored while starting")

        loader.release(call: 0)
        try await loader.waitForStartedLoads(2)
        loader.release(call: 1)
        XCTAssertEqual(runtime.selectedModelFilename, chosen)
        XCTAssertEqual(loader.startedFilenames, ["alpha.gguf", chosen])
    }

    func test_aNewerChoiceInSettingsEndsTheWait() async throws {
        let (model, runtime, loader, _) = try await modelWhileTheRuntimeStarts()
        model.chooseModel(.quick)
        await runtime.selectModel("beta.gguf")
        XCTAssertEqual(runtime.selectionRequestCount, 1, "A choice the runtime ignores does not count")
        runtime.selectModelWithoutLoading("beta.gguf")
        loader.release(call: 0)
        // Longer than setup waits before it asks again.
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(runtime.selectedModelFilename, "beta.gguf")
        XCTAssertEqual(loader.startedFilenames, ["alpha.gguf"])
    }

    /// Setup with its Quick model installed, while the runtime is still loading `alpha.gguf`. Returns the
    /// installed model's file name last.
    private func modelWhileTheRuntimeStarts() async throws -> (
        SetupModel, RuntimeBootstrapModel, GatedModelLoader, String
    ) {
        let directory = try makeTemporaryDirectory()
        let chosen = try XCTUnwrap(
            OnboardingTemplateRecommender.resolvePlan(for: .quick, engine: .llamaOpenSource).modelToDownload
        ).filename
        let loader = GatedModelLoader()
        loader.holdLoads()
        let manager = try loader.makeManager(in: directory, filenames: ["alpha.gguf", "beta.gguf", chosen])
        let defaults = IsolatedUserDefaults.make()
        let runtime = TestLifetime.retain(RuntimeBootstrapModel(runtimeManager: manager, userDefaults: defaults))
        runtime.selectModelWithoutLoading("alpha.gguf")
        let base = try SetupModelFixture.make(directory: directory).services
        let model = TestLifetime.retain(SetupModel(
            services: .init(
                permissions: base.permissions, guidance: base.guidance, runtime: runtime, downloads: base.downloads,
                settings: base.settings, appleIntelligence: base.appleIntelligence, connection: base.connection,
                powerSource: base.powerSource
            ),
            startingAt: .engineDetails, isReturningUser: false, onStepChange: { _ in }, onFinish: {}
        ))
        model.chooseEngine(.llamaOpenSource)

        runtime.startIfNeeded()
        try await loader.waitForStartedLoads(1)
        return (model, runtime, loader, chosen)
    }

    func test_theDownloadToGoOnWithIsTheMostUsefulOne() throws {
        let model = try makeModel(engine: .llamaOpenSource)
        XCTAssertNil(model.tierBeingDownloaded { _ in .downloaded })
        XCTAssertEqual(
            model.tierBeingDownloaded { $0 == .quick ? .failed("Offline") : .downloading(progress: nil) }, .everyday
        )
        XCTAssertEqual(model.tierBeingDownloaded { $0 == .quick ? .failed("Offline") : .idle }, .quick)
        let small = try makeModel(engine: .llamaOpenSource, memoryGigabytes: 4)
        XCTAssertNil(small.tierBeingDownloaded { $0 == .powerful ? .paused(progress: 0.5) : .idle })
    }

    func test_aModelThatArrivesAfterTheWindowClosedIsStillUsed() async throws {
        let (runtime, quick) = try await finishDownloadAfterClosing { _ in }
        await poll { runtime.selectedModelFilename == quick }
        XCTAssertEqual(runtime.selectedModelFilename, quick)
    }

    /// No model is installed when the window closes, so the first to arrive is taken without anyone choosing it.
    func test_aModelChosenAfterTheWindowClosedIsKept() async throws {
        let (runtime, quick) = try await finishDownloadAfterClosing { $0.selectModelWithoutLoading("alpha.gguf") }
        await poll { runtime.availableModels.contains { $0.filename == quick } }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(runtime.selectedModelFilename, "alpha.gguf")
    }

    /// Closes setup during a download with no model installed, lets another model arrive, and then ends the
    /// download with its file in place. Returns the runtime and the downloaded file's name.
    private func finishDownloadAfterClosing(
        choose: (RuntimeBootstrapModel) -> Void
    ) async throws -> (RuntimeBootstrapModel, String) {
        let directory = try makeTemporaryDirectory()
        let manager = try GatedModelLoader().makeManager(in: directory, filenames: [])
        let runtime = TestLifetime.retain(
            RuntimeBootstrapModel(runtimeManager: manager, userDefaults: IsolatedUserDefaults.make())
        )
        let base = try SetupModelFixture.make(directory: directory).services
        let model = TestLifetime.retain(SetupModel(
            services: .init(
                permissions: base.permissions, guidance: base.guidance, runtime: runtime, downloads: base.downloads,
                settings: base.settings, appleIntelligence: base.appleIntelligence, connection: base.connection,
                powerSource: base.powerSource
            ),
            startingAt: .engineDetails, isReturningUser: false, onStepChange: { _ in }, onFinish: {}
        ))
        model.chooseEngine(.llamaOpenSource)
        model.chooseModel(.quick)
        let quick = try XCTUnwrap(model.model(for: .quick))
        base.downloads.pause(quick)
        await poll { base.downloads.state(for: quick).isPaused }
        XCTAssertNil(runtime.selectedModelFilename)
        model.windowClosed()

        try Data("not a real model".utf8).write(to: directory.appendingPathComponent("alpha.gguf"))
        runtime.refreshAvailableModels()
        XCTAssertEqual(runtime.selectedModelFilename, "alpha.gguf")
        choose(runtime)
        try Data("not a real model".utf8).write(to: directory.appendingPathComponent(quick.filename))
        base.downloads.cancel(quick)
        base.downloads.refreshModelStates()
        runtime.refreshAvailableModels()
        return (runtime, quick.filename)
    }

    // MARK: - Endpoint

    func test_connectingSavesTheServerButNotTheEngine() async throws {
        let model = try makeModel(engine: .openAICompatible, endpointAnswers: true)
        let settings = model.services.settings
        settings.selectEngine(.appleIntelligence)
        let editor = makeEditor(model)
        editor.connect()
        await waitUntilConnected(model)
        XCTAssertNotNil(try? settings.openAICompatibleApprovedConfiguration)
        XCTAssertEqual(settings.openAICompatibleModelName, "gemma3:4b")
        XCTAssertEqual(settings.selectedEngine, .appleIntelligence)

        model.confirmEndpoint()
        XCTAssertEqual(settings.selectedEngine, .openAICompatible)
        XCTAssertEqual(model.step, .tryIt)
    }

    func test_openingThePageSendsNothing() throws {
        let model = try makeModel(engine: .openAICompatible, endpointAnswers: true)
        try draw(model, name: "endpoint")
        XCTAssertEqual(model.services.connection.state, .idle)
    }

    func test_endpointThatNeedsAKeyDraws() throws {
        let model = try makeModel(engine: .openAICompatible)
        let editor = makeEditor(model)
        editor.selectProvider(.openAI)
        try draw(SetupEndpointPage(model: model, editor: editor), name: "endpoint-key")
        editor.connect()
        XCTAssertNotNil(editor.keyError)
        try draw(SetupEndpointPage(model: model, editor: editor), name: "endpoint-key-missing")
        XCTAssertEqual(model.services.connection.state, .idle)

        editor.selectProvider(.custom)
        editor.setAddress("http://" + String(repeating: "long.", count: 30) + "example.com/v1")
        try draw(SetupEndpointPage(model: model, editor: editor), name: "endpoint-refused-address")
    }

    func test_connectedEndpointDraws() async throws {
        for (name, provider, address) in [
            ("connected", OpenAICompatibleProvider.ollama, "http://127.0.0.1:11434/v1"),
            ("connected-custom", .custom, "http://192.168.1.20:8080/v1")
        ] {
            let model = try makeModel(engine: .openAICompatible, endpointAnswers: true)
            try await listModels(model, provider: provider, address: address)
            let connection = model.services.connection
            connection.recordGenerationSuccess(
                model: "gemma3:4b", latency: 0.24, generation: connection.healthGeneration
            )
            try draw(model, name: "endpoint-\(name)")

            connection.recordGenerationFailure(URLError(.timedOut), generation: connection.healthGeneration)
            try draw(model, name: "endpoint-\(name)-test-failed")
        }
    }

    func test_unreachableEndpointDraws() async throws {
        let model = try makeModel(engine: .openAICompatible)
        try await listModels(model, provider: .ollama, address: "http://127.0.0.1:11434/v1")
        XCTAssertEqual(model.services.connection.listingFailure, .unavailable)
        try draw(model, name: "endpoint-unreachable")
    }

    // MARK: - Helpers

    /// On the page for `engine`'s details, or on the engine page itself.
    private func makeModel(
        step: SetupStep = .engineDetails, engine: SuggestionEngineKind? = nil,
        appleIntelligence: FoundationModelAvailabilityState = .available,
        endpointAnswers: Bool = false, memoryGigabytes: UInt64 = 16
    ) throws -> SetupModel {
        let model = try SetupModelFixture.make(
            directory: makeTemporaryDirectory(), step: step, appleIntelligence: appleIntelligence,
            endpointAnswers: endpointAnswers, memoryGigabytes: memoryGigabytes
        )
        if let engine { model.chooseEngine(engine) }
        return model
    }

    private func downloadableModels(
        _ model: SetupModel
    ) throws -> (quick: DownloadableRuntimeModel, everyday: DownloadableRuntimeModel) {
        (try XCTUnwrap(model.model(for: .quick)), try XCTUnwrap(model.model(for: .everyday)))
    }

    private func makeEditor(_ model: SetupModel) -> EndpointEditor {
        TestLifetime.retain(EndpointEditor(
            settings: model.services.settings, connection: model.services.connection,
            powerSource: model.services.powerSource
        ))
    }

    private func listModels(_ model: SetupModel, provider: OpenAICompatibleProvider, address: String) async throws {
        let services = model.services
        // Never the endpoint: then the page itself would ask for the models again while it is drawn.
        services.settings.selectEngine(.appleIntelligence)
        _ = try services.settings.approveOpenAICompatibleEndpoint(baseURLString: address, provider: provider)
        await OpenAICompatibleEndpointConnector(settings: services.settings, connection: services.connection)
            .refreshApproved()
    }

    private func waitUntilConnected(_ model: SetupModel) async {
        let connection = model.services.connection
        await poll {
            if case .ready = connection.state { return connection.health != .unknown && connection.health != .testing }
            return false
        }
    }

    private func poll(until isDone: () -> Bool) async {
        for _ in 0..<400 where !isDone() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    private func draw(_ model: SetupModel, name: String) throws {
        try draw(SetupWindowView(model: model), name: name)
    }

    /// In a page's own frame, so content that does not fit shows in the image.
    private func draw(_ page: some View, name: String) throws {
        for dark in [true, false] {
            let view = page
                .frame(width: SetupWindowView.size.width, height: SetupWindowView.size.height)
                .background(DesignColor.background)
                .ignoresSafeArea()
            let image = try ViewSnapshot.capture(view, dark: dark, name: "setup-\(name)")
            XCTAssertEqual(image.size, SetupWindowView.size)
            XCTAssertGreaterThan(ViewSnapshot.distinctColorCount(image), 5)
        }
    }
}
