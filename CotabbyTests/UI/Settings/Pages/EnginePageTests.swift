import SwiftUI
import XCTest
@testable import Cotabby

/// The Engine page's words, and the page and its screens drawn in the states that look different. The
/// endpoint's drafts have a suite of their own (`EndpointEditorTests`).
@MainActor
final class EnginePageTests: XCTestCase {
    private let mini = "Qwen3.5-2B-Base.i1-Q4_K_M.gguf"

    // MARK: - The sentence

    func test_theSentenceSaysWhoWritesAndWhereTextGoes() {
        XCTAssertEqual(
            text(.init(engine: .appleIntelligence, writer: "Apple Intelligence")),
            "Written by Apple Intelligence. Stays on this Mac."
        )
        XCTAssertEqual(
            text(.init(engine: .openAICompatible, writer: "gpt-6-luna", destination: "api.openai.com")),
            "Written by gpt-6-luna. Sent to api.openai.com."
        )
        XCTAssertEqual(
            text(.init(engine: .appleIntelligence, writer: "Apple Intelligence", laterDestination: "api.openai.com")),
            "Written by Apple Intelligence. Stays on this Mac until your battery settings switch to api.openai.com."
        )
    }

    func test_theSentenceNamesWhatIsMissingInstead() {
        XCTAssertEqual(
            text(.init(engine: .appleIntelligence, writer: "Apple Intelligence", appleProblem: "Not on this Mac.")),
            "Not on this Mac."
        )
        XCTAssertEqual(
            text(.init(engine: .llamaOpenSource, writer: "a model on this Mac", hasModel: false)),
            "Download a model to start."
        )
        // An address that was never approved must not read as if text went there already.
        XCTAssertEqual(
            text(.init(
                engine: .openAICompatible, writer: "gpt-6-luna", isEndpointApproved: false, destination: "api.openai.com"
            )),
            "Nothing is sent to your endpoint until you connect."
        )
    }

    func test_onlyAddressesOffThisMacHaveADestination() {
        XCTAssertNil(EngineSentence.hostOffThisMac("http://localhost:11434/v1"))
        XCTAssertNil(EngineSentence.hostOffThisMac("not an address"))
        XCTAssertEqual(EngineSentence.hostOffThisMac("https://api.openai.com/v1"), "api.openai.com")
    }

    func test_theTopShowsTheEnginesProblemEvenWhileCotabbyIsOff() throws {
        let services = try SettingsServicesFixture.make(
            directory: makeTemporaryDirectory(), accessibility: .notGranted, appleIntelligence: .unavailable("No.")
        )
        services.settings.selectEngine(.appleIntelligence)
        services.settings.setGloballyEnabled(false)
        let status = EnginePageStatus.resolve(services.status.everywhereInput)
        XCTAssertEqual(status.tone, .needsAttention)
        XCTAssertEqual(status.detail, "No.")
    }

    // MARK: - Models and battery

    func test_powerProfilesListWhatThisMacCanUse() {
        let model = RuntimeModelOption(filename: mini, url: URL(fileURLWithPath: "/tmp/\(mini)"))
        let options = PowerProfileOption.all(
            appleIsAvailable: false, models: [model], endpointModels: ["a"], configuredEndpointModel: "b"
        )
        XCTAssertEqual(options.map(\.title), ["Open Source · tabby-2-mini", "Endpoint · a", "Endpoint · b"])
        let withApple = PowerProfileOption.all(
            appleIsAvailable: true, models: [], endpointModels: ["a"], configuredEndpointModel: "a"
        )
        XCTAssertEqual(withApple.map(\.title), ["Apple Intelligence", "Endpoint · a"])
    }

    func test_aProfileWithoutAModelShowsTheOneInUse() {
        XCTAssertEqual(
            PowerProfileOption.shown(.llama(filename: ""), selectedModel: "x.gguf", endpointModel: ""),
            .llama(filename: "x.gguf")
        )
        XCTAssertEqual(
            PowerProfileOption.shown(.openAICompatible(modelName: ""), selectedModel: nil, endpointModel: "m"),
            .openAICompatible(modelName: "m")
        )
        XCTAssertEqual(
            PowerProfileOption.shown(.llama(filename: "y.gguf"), selectedModel: "x.gguf", endpointModel: ""),
            .llama(filename: "y.gguf")
        )
    }

    func test_everyRecommendedModelSaysWhatItIsGoodAt() {
        for model in RuntimeModelCatalog.downloadableModels {
            XCTAssertNotNil(EngineModelText.tagline(model.filename), model.displayName)
        }
        XCTAssertNil(EngineModelText.tagline("mine.gguf"))
        XCTAssertEqual(EngineModelText.note(nil, "4 GB"), "4 GB")
        XCTAssertEqual(EngineModelText.compactCount(999), "999")
        XCTAssertEqual(EngineModelText.compactCount(18_400), "18.4K")
        XCTAssertEqual(EngineModelText.compactCount(1_200_000), "1.2M")
    }

    func test_offeredModelsSayHowTheySuitThisMacsMemory() throws {
        func note(_ name: String, gigabytes: UInt64) throws -> String {
            let model = try XCTUnwrap(RuntimeModelCatalog.downloadableModels.first { $0.displayName == name })
            let hardware = HardwareCapability(physicalMemoryBytes: gigabytes * 1_073_741_824)
            return EngineModelText.offerNote(model, hardware: hardware)
        }
        let pro = "Writes best, 5.0 GB, gemma-4-E4B.i1-Q4_K_M.gguf"
        XCTAssertEqual(try note("tabby-2-pro", gigabytes: 16), pro)
        XCTAssertEqual(try note("tabby-2-pro", gigabytes: 8), pro + ". May be slow on this Mac")
        XCTAssertEqual(try note("tabby-2-pro", gigabytes: 4), pro + ". Needs more memory than this Mac has")
        XCTAssertTrue(try note("tabby-2-base", gigabytes: 4).hasSuffix(". May be slow on this Mac"))
        // Setup doesn't offer this one, so there is no memory rule for it.
        XCTAssertTrue(try note("tabby-2-mini", gigabytes: 4).hasSuffix(".gguf"))
    }

    func test_diskUseMeasuresTheFilesAndTheRoomLeft() throws {
        let directory = try makeTemporaryDirectory()
        let file = directory.appendingPathComponent("a.gguf")
        let link = directory.appendingPathComponent("b.gguf")
        try Data(count: 4_000).write(to: file)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        let models = [file, link].map { RuntimeModelOption(filename: $0.lastPathComponent, url: $0) }

        // The model folder does not exist before the first download; its disk still has room to report.
        let use = EngineDiskUse.measure(models, directoryPath: directory.appendingPathComponent("not/yet").path)
        XCTAssertEqual(use.sizes, ["a.gguf": 4_000, "b.gguf": 4_000])
        XCTAssertEqual(use.downloaded, "2 models, \(EngineDiskUse.label(8_000))")
        XCTAssertNotNil(use.freeLabel)
        XCTAssertEqual(EngineDiskUse().downloaded, "None yet")
    }

    /// Looking again finds the same model, so nothing about the list says that its file has changed.
    func test_diskUseIsMeasuredOnEveryLookForModels() throws {
        let services = try makeServices(.llamaOpenSource, models: ["a.gguf"])
        let folder = services.modelDownloadManager.modelsDirectoryPath
        let monitor = TestLifetime.retain(EngineDiskUseMonitor(runtime: services.runtime, directoryPath: folder))
        EngineModelActions.refresh(services)
        XCTAssertEqual(monitor.use.sizes, ["a.gguf": 2_000])
        let models = services.runtime.availableModels

        try Data(count: 9_000).write(to: URL(fileURLWithPath: folder).appendingPathComponent("a.gguf"))
        EngineModelActions.refresh(services)
        XCTAssertEqual(services.runtime.availableModels, models)
        XCTAssertEqual(monitor.use.sizes, ["a.gguf": 9_000])
    }

    func test_aDownloadRowSaysWhatStoppedIt() {
        func words(_ state: ModelDownloadState) -> ModelDownloadWords {
            ModelDownloadWords(title: "tabby-2-mini", note: "1.4 GB", state: state)
        }
        XCTAssertEqual(words(.idle).note, "1.4 GB")
        XCTAssertEqual(words(.paused(progress: 0.42)).note, "Paused at 42%, 1.4 GB")
        XCTAssertEqual(words(.paused(progress: nil)).note, "Paused, 1.4 GB")
        XCTAssertTrue(words(.failed("The disk is full.")).isProblem)
        XCTAssertEqual(words(.failed("The disk is full.")).note, "Download stopped. The disk is full.")
    }

    // MARK: - Performance

    func test_missingGPUReadingsLeaveAGap() {
        let shares: [Double?] = [nil, 10, nil, 20, 30]
        let readings = SystemReadings(samples: shares.indices.map { sample($0, gpu: shares[$0]) })
        XCTAssertEqual(readings.gpu.map(\.value), [10, 20, 30])
        XCTAssertEqual(readings.gpu.map(\.segment), [1, 2, 2])
        XCTAssertEqual(PerformancePoint.alone(in: readings.gpu).map(\.value), [10], "Drawn as a dot, not a line")
        XCTAssertTrue(PerformancePoint.alone(in: readings.cpu).isEmpty)
        XCTAssertEqual(readings.cpu.count, 5)
        XCTAssertEqual(readings.gpuLabel, "30%")
        XCTAssertEqual(SystemReadings(samples: []).cpuLabel, "Measuring…")
        XCTAssertEqual(SystemReadings(samples: [sample(0, gpu: nil)]).gpuLabel, "Measuring…")
        XCTAssertEqual(SystemReadings(samples: (0..<3).map { sample($0, gpu: nil) }).gpuLabel, "No reading")
    }

    func test_heldBackReasonsReadAsWordsAndAreCountedTogether() {
        var counters = SuggestionQualityMetricsStore.Counters()
        counters.suppressedByReason = [
            "seamMisspelling": 2, "leadingWordMisspelling": 3, "lowConfidence": 4, "explicitDismissal": 1
        ]
        let words = SuggestionCountWords(counters: counters)
        XCTAssertEqual(words.heldBackReasons, "misspelled word 5, low confidence 4, dismissed 1")
        XCTAssertFalse(words.isEmpty)
        XCTAssertTrue(SuggestionCountWords(counters: .init()).isEmpty)
        XCTAssertEqual(SuggestionCountWords.reason("aNewReason"), "a new reason")
    }

    // MARK: - Drawing

    func test_thePageDrawsForEachEngine() throws {
        let apple = try makeServices(.appleIntelligence)
        apple.settings.setAppleLanguageFallbackEnabled(true)
        apple.settings.setPowerBasedModelSwitchingEnabled(true)
        try drawPage(apple, name: "apple")
        try drawPage(try makeServices(.appleIntelligence, availability: .unavailable("Turned off in System Settings.")), name: "apple-off")
        try drawPage(try makeServices(.llamaOpenSource, models: [mini, "mine.gguf"]), name: "open-source")
        try drawPage(try makeServices(.llamaOpenSource), name: "no-model")
    }

    func test_thePageDrawsForEachStateOfAnEndpoint() async throws {
        try drawPage(try makeServices(.openAICompatible), name: "endpoint-new")

        let working = try approvedEndpoint(answers: true)
        await OpenAICompatibleEndpointConnector(settings: working.settings, connection: working.connection)
            .refreshApproved()
        XCTAssertEqual(working.connection.state, .ready(modelCount: 1))
        working.connection.recordGenerationSuccess(
            model: "gemma3:4b", latency: 0.24, generation: working.connection.healthGeneration
        )
        try drawPage(working, name: "endpoint-working")

        let failing = try approvedEndpoint()
        failing.connection.recordGenerationFailure(
            URLError(.cannotConnectToHost), generation: failing.connection.healthGeneration
        )
        try drawPage(failing, name: "endpoint-failing")
    }

    func test_openingThePageAsksOnlyAnApprovedServer() async throws {
        let notApproved = try makeServices(.openAICompatible)
        try drawPage(notApproved, name: "endpoint-new")
        await Task.yield()
        XCTAssertEqual(notApproved.connection.state, .idle)

        let approved = try approvedEndpoint()
        try drawPage(approved, name: "endpoint-unreachable")
        await settle { approved.connection.state != .idle }
        XCTAssertNotEqual(approved.connection.state, .idle, "Its real state shows without pressing anything")
    }

    func test_theModelBrowserDraws() throws {
        for (name, models) in [("some", [mini, "mine.gguf"]), ("none", [])] {
            let services = try makeServices(.llamaOpenSource, models: models)
            let use = EngineDiskUse.measure(
                services.runtime.availableModels, directoryPath: services.modelDownloadManager.modelsDirectoryPath
            )
            try draw(ModelBrowserSheet(services: services, diskUse: use), name: "engine-models-\(name)")
        }
    }

    func test_huggingFaceResultsDraw() async throws {
        let services = try makeServices(.llamaOpenSource)
        let search = TestLifetime.retain(HuggingFaceSearchService(
            searchModels: { _, _, _ in [HFModelSearchResult(id: "example/gemma-GGUF", downloads: 1_200_000, likes: 840)] },
            fetchRepoFiles: { _ in
                [
                    HFRepoFile(
                        path: "gemma.Q4.gguf", size: 3_000_000_000,
                        lfs: HFLFSPointer(oid: String(repeating: "a", count: 64), size: 3_000_000_000)
                    ),
                    HFRepoFile(path: "gemma.Q8.gguf", size: 6_000_000_000)
                ]
            }
        ))
        search.searchQuery = "gemma"
        search.search()
        await settle { search.searchState != .searching }
        search.fetchFiles(for: "example/gemma-GGUF")
        await settle { search.detailState != .loading(repoId: "example/gemma-GGUF") }
        let group = HuggingFaceSearchGroup(service: search, downloads: services.modelDownloadManager)
        try draw(group.padding(28).frame(width: 640).background(DesignColor.background), name: "engine-hugging-face")
    }

    func test_theModelRowDrawsWithAndWithoutAList() async throws {
        let long = "example-lab/a-model-with-a-remarkably-long-name-instruct-2512-q4_k_m:latest"
        try await drawEndpoint(.models([long, "gemma3:4b"]), model: long, name: "long-name")
        try await drawEndpoint(.models(["gemma3:4b"]), model: "gone:1b", name: "not-listed") { $0.openModelField() }
        try await drawEndpoint(.status(404), model: "my-model", name: "no-list") { $0.typeModel("my-other-model") }
        try await drawEndpoint(.status(404), model: "", name: "no-list-no-model")
        try await drawEndpoint(.models(["gemma3:4b"]), model: "gemma3:4b", name: "draft") { $0.selectProvider(.openAI) }
    }

    /// The endpoint's groups alone, with an editor the test can reach.
    private func drawEndpoint(
        _ listing: ScriptedEndpoint.Listing, model: String, name: String, change: (EndpointEditor) -> Void = { _ in }
    ) async throws {
        let services = try approvedEndpoint()
        services.settings.setOpenAICompatibleModelName(model)
        let connection = ScriptedEndpoint.makeConnection(listing: listing)
        let editor = TestLifetime.retain(EndpointEditor(
            settings: services.settings, connection: connection, powerSource: services.powerSourceMonitor
        ))
        await editor.connector.refreshApproved()
        services.settings.setOpenAICompatibleModelName(model)
        change(editor)
        let groups = VStack(alignment: .leading, spacing: 0) {
            EndpointGroups(
                editor: editor, settings: services.settings, connection: connection, hasFilledButtonAbove: false
            )
        }
        try draw(groups.padding(28).frame(width: 674).background(DesignColor.background), name: "engine-endpoint-\(name)")
    }

    func test_thePerformanceSheetDrawsAndMeasuresOnlyWhileOpen() throws {
        let services = try makeServices(.llamaOpenSource)
        try drawPerformance(services, name: "empty")

        services.settings.setPerformanceTrackingEnabled(true)
        let single = try makeServices(.llamaOpenSource)
        single.settings.setPerformanceTrackingEnabled(true)
        single.performanceMetricsStore.record(
            modelName: mini, latencyMs: 180, timestamp: Date(timeIntervalSince1970: 1_790_000_000)
        )
        try drawPerformance(single, name: "single")

        for (index, latency) in [180, 240, 160, 212, 184].enumerated() {
            services.performanceMetricsStore.record(
                modelName: mini, latencyMs: latency, timestamp: Date(timeIntervalSince1970: 1_790_000_000 + Double(index * 9))
            )
        }
        for _ in 0..<12 { services.qualityMetricsStore.recordGenerated() }
        for _ in 0..<8 { services.qualityMetricsStore.recordShown() }
        services.qualityMetricsStore.recordAcceptedSuggestion()
        services.qualityMetricsStore.recordSuppressed(reason: "lowConfidence")
        XCTAssertTrue(services.systemMetricsStore.samples.isEmpty, "Nothing is measured before the sheet opens")
        try drawPerformance(services, name: "recorded")
    }

    // MARK: - Helpers

    private func text(_ sentence: EngineSentence) -> String { sentence.parts.map(\.text).joined() }

    private func sample(_ index: Int, gpu: Double?) -> SystemMetricSample {
        SystemMetricSample(
            id: UInt64(index), timestamp: Date(timeIntervalSince1970: Double(index)), cpuPercent: 12,
            footprintBytes: 1_048_576, gpuPercent: gpu, deviceGPUPercent: nil, gpuMemoryBytes: nil
        )
    }

    private func makeServices(
        _ engine: SuggestionEngineKind, models: [String] = [],
        availability: FoundationModelAvailabilityState = .available, endpointAnswers: Bool = false
    ) throws -> SettingsServices {
        let directory = try makeTemporaryDirectory()
        for model in models { try Data(count: 2_000).write(to: directory.appendingPathComponent(model)) }
        let services = try SettingsServicesFixture.make(
            directory: directory, appleIntelligence: availability, endpointAnswers: endpointAnswers
        )
        services.settings.selectEngine(engine)
        return services
    }

    /// An endpoint on this Mac that the user has connected before. Nothing is sent to it.
    private func approvedEndpoint(answers: Bool = false) throws -> SettingsServices {
        let services = try makeServices(.openAICompatible, endpointAnswers: answers)
        try services.settings.approveOpenAICompatibleEndpoint(
            baseURLString: "http://127.0.0.1:11434/v1", provider: .ollama
        )
        services.settings.setOpenAICompatibleModelName("gemma3:4b")
        return services
    }

    private func drawPage(_ services: SettingsServices, name: String) throws {
        let page = EnginePage(services: services)
            .frame(width: 674, height: 900)
            .background(DesignColor.background)
        try draw(page, name: "engine-\(name)")
    }

    private func drawPerformance(_ services: SettingsServices, name: String) throws {
        let sheet = PerformanceSheet(
            settings: services.settings, system: services.systemMetricsStore,
            quality: services.qualityMetricsStore, requests: services.performanceMetricsStore
        )
        try draw(sheet, name: "engine-performance-\(name)")
        // The snapshots' windows are gone or going; whatever they started must not run on into other tests.
        while !services.systemMetricsStore.samples.isEmpty { services.systemMetricsStore.endSampling() }
    }

    private func draw(_ view: some View, name: String) throws {
        // The LM Studio switch is stored in the defaults, which must not be the developer's own.
        let isolated = view.defaultAppStorage(IsolatedUserDefaults.make())
        for dark in [true, false] {
            let image = try ViewSnapshot.capture(isolated, dark: dark, name: "settings-\(name)")
            XCTAssertGreaterThan(ViewSnapshot.distinctColorCount(image), 5, name)
        }
    }

    private func settle(_ isDone: () -> Bool) async {
        for _ in 0..<200 where !isDone() { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(isDone())
    }
}
