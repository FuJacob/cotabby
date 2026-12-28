import Combine
import Foundation
import XCTest
@testable import Cotabby

/// Drives the runtime manager's model-load lifecycle through a gated loader: sharing one load
/// between concurrent callers, replacing a load when the selected model changes, and above all
/// that a load the manager moved on from can never publish its late result.
@MainActor
final class LlamaRuntimeManagerTests: XCTestCase {
    private func makeManager(_ loader: GatedModelLoader) throws -> LlamaRuntimeManager {
        try loader.makeManager(in: makeTemporaryDirectory(), filenames: ["alpha.gguf", "beta.gguf"])
    }

    private let options = LlamaGenerationOptions(
        maxPredictionTokens: 8, temperature: 0.1, topK: 20, topP: 0.7, minP: 0.08, repetitionPenalty: 1.05, seed: nil
    )

    private func assertCancelled(
        _ task: Task<Void, Error>,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            try await task.value
            XCTFail("Expected the abandoned load to report cancellation", file: file, line: line)
        } catch LlamaRuntimeError.cancelled {
            // Expected.
        } catch {
            XCTFail("Unexpected error: \(error)", file: file, line: line)
        }
    }

    func test_prepare_loadsTheSelectedModelOnceAndReusesIt() async throws {
        let loader = GatedModelLoader()
        let manager = try makeManager(loader)

        try await manager.prepare()
        try await manager.prepare()

        XCTAssertEqual(loader.startedFilenames, ["alpha.gguf"])
        XCTAssertEqual(manager.state, .ready("Loaded alpha.gguf in-process."))
        XCTAssertEqual(manager.loadedModelFileURL?.lastPathComponent, "alpha.gguf")
    }

    func test_concurrentPreparesShareOneLoad() async throws {
        let loader = GatedModelLoader()
        loader.holdLoads()
        let manager = try makeManager(loader)

        let first = Task { try await manager.prepare() }
        let second = Task { try await manager.prepare() }
        try await loader.waitForStartedLoads(1)
        XCTAssertEqual(manager.state, .loading("Loading alpha.gguf into memory."))

        loader.release(call: 0)
        try await first.value
        try await second.value

        XCTAssertEqual(loader.startedFilenames, ["alpha.gguf"])
        XCTAssertEqual(manager.state, .ready("Loaded alpha.gguf in-process."))
    }

    /// Model loading does not observe cancellation, so the replaced load still finishes natively.
    /// Its result must not mark the old model ready or disturb the load that replaced it.
    func test_supersededLoadCannotPublishOverTheCurrentOne() async throws {
        let loader = GatedModelLoader()
        loader.holdLoads()
        let manager = try makeManager(loader)
        var states: [RuntimeBootstrapState] = []
        let observation = manager.$state.sink { states.append($0) }
        defer { observation.cancel() }

        let alphaLoad = Task { try await manager.prepare() }
        try await loader.waitForStartedLoads(1)
        manager.configureSelectedModel(filename: "beta.gguf")
        let betaLoad = Task { try await manager.prepare() }
        try await loader.waitForStartedLoads(2)

        loader.release(call: 0)
        await assertCancelled(alphaLoad)
        XCTAssertEqual(manager.state, .loading("Loading beta.gguf into memory."))

        loader.release(call: 1)
        try await betaLoad.value

        XCTAssertEqual(loader.startedFilenames, ["alpha.gguf", "beta.gguf"])
        XCTAssertEqual(manager.state, .ready("Loaded beta.gguf in-process."))
        XCTAssertFalse(states.contains(.ready("Loaded alpha.gguf in-process.")))
        XCTAssertEqual(manager.loadedModelFileURL?.lastPathComponent, "beta.gguf")
    }

    func test_supersededLoadFailureIsNotPublished() async throws {
        let loader = GatedModelLoader()
        loader.holdLoads()
        loader.failLoads(of: "alpha.gguf", message: "alpha is corrupt")
        let manager = try makeManager(loader)

        let alphaLoad = Task { try await manager.prepare() }
        try await loader.waitForStartedLoads(1)
        manager.configureSelectedModel(filename: "beta.gguf")
        let betaLoad = Task { try await manager.prepare() }
        try await loader.waitForStartedLoads(2)

        loader.release(call: 0)
        await assertCancelled(alphaLoad)
        XCTAssertEqual(manager.state, .loading("Loading beta.gguf into memory."))

        loader.release(call: 1)
        try await betaLoad.value
        XCTAssertEqual(manager.state, .ready("Loaded beta.gguf in-process."))
    }

    func test_stopDuringLoadKeepsTheRuntimeIdle() async throws {
        let loader = GatedModelLoader()
        loader.holdLoads()
        let manager = try makeManager(loader)

        let load = Task { try await manager.prepare() }
        try await loader.waitForStartedLoads(1)
        manager.stop()
        XCTAssertEqual(manager.state, .idle)

        loader.release(call: 0)
        await assertCancelled(load)

        XCTAssertEqual(manager.state, .idle, "A load that finishes after stop must not mark the runtime ready")
        XCTAssertNil(manager.loadedModelFileURL, "A load that finishes after stop must not be kept in memory")
    }

    /// `stop()` unloads in the background. A load requested before that unload has run must wait
    /// for it: loading first would find the old model still in memory, report it ready, and then
    /// have the unload free it underneath a manager that believes it is loaded.
    func test_loadAfterStopWaitsForTheStopsUnload() async throws {
        let loader = GatedModelLoader()
        let manager = try makeManager(loader)
        try await manager.prepare()

        loader.holdUnloads()
        manager.stop()
        let reload = Task { try await manager.prepare() }
        try await loader.waitForEvent("unload")
        // Nothing to await: the point is that the load does not start while the unload runs.
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(loader.startedFilenames, ["alpha.gguf"], "The reload must not start before the unload finishes")

        loader.releaseUnload(call: 0)
        try await reload.value
        XCTAssertEqual(loader.events, ["load alpha.gguf", "unload", "unloaded", "load alpha.gguf"])
        XCTAssertEqual(manager.state, .ready("Loaded alpha.gguf in-process."))
    }

    /// A load abandoned by `stop()` still finishes natively, so the stop's unload waits for it
    /// instead of freeing the engine while the model is being read in.
    func test_stopDuringLoadUnloadsOnlyAfterTheAbandonedLoadFinishes() async throws {
        let loader = GatedModelLoader()
        loader.holdLoads()
        let manager = try makeManager(loader)

        let load = Task { try await manager.prepare() }
        try await loader.waitForStartedLoads(1)
        manager.stop()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(loader.events, ["load alpha.gguf"], "The unload must wait for the load it abandoned")

        loader.release(call: 0)
        await assertCancelled(load)
        try await loader.waitForEvent("unloaded")
        XCTAssertEqual(loader.events, ["load alpha.gguf", "unload", "unloaded"])
        XCTAssertEqual(manager.state, .idle)
    }

    /// A model switch abandons a load that is still running natively. A stop after that has to wait
    /// for both loads, not only the one the manager was tracking.
    func test_stopAfterModelSwitchWaitsForTheLoadTheSwitchAbandoned() async throws {
        let loader = GatedModelLoader()
        loader.holdLoads()
        let manager = try makeManager(loader)

        let first = Task { try await manager.prepare() }
        try await loader.waitForStartedLoads(1)
        let second = Task { try await manager.selectModel(filename: "beta.gguf") }
        try await loader.waitForStartedLoads(2)
        manager.stop()

        loader.release(call: 1)
        await assertCancelled(second)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(loader.events.contains("unload"), "The switched-away load is still running")

        loader.release(call: 0)
        await assertCancelled(first)
        try await loader.waitForEvent("unloaded")
        XCTAssertEqual(loader.events.suffix(2), ["unload", "unloaded"])
        XCTAssertEqual(manager.state, .idle)
    }

    /// Two stops in a row unload twice, one after the other, and a load waits for both.
    func test_loadAfterTwoStopsWaitsForBothUnloads() async throws {
        let loader = GatedModelLoader()
        let manager = try makeManager(loader)
        try await manager.prepare()

        loader.holdUnloads()
        manager.stop()
        manager.stop()
        let reload = Task { try await manager.prepare() }
        try await loader.waitForEvent("unload")
        loader.releaseUnload(call: 0)
        try await loader.waitForEvent("unload", count: 2)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(loader.startedFilenames, ["alpha.gguf"])

        loader.releaseUnload(call: 1)
        try await reload.value
        XCTAssertEqual(loader.events, ["load alpha.gguf", "unload", "unloaded", "unload", "unloaded", "load alpha.gguf"])
    }

    /// A load abandoned while it still waits for an unload must never start: reading the model in
    /// only to discard it would also delay the next unload and load.
    func test_loadStoppedWhileWaitingForAnUnloadNeverStarts() async throws {
        let loader = GatedModelLoader()
        let manager = try makeManager(loader)
        try await manager.prepare()

        loader.holdUnloads()
        manager.stop()
        let abandoned = Task { try await manager.prepare() }
        try await loader.waitForEvent("unload")
        // The second stop only abandons the load if the manager has already begun it.
        for _ in 0..<1_000 {
            if case .loading = manager.state { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        manager.stop()

        loader.releaseUnload(call: 0)
        await assertCancelled(abandoned)
        try await loader.waitForEvent("unload", count: 2)
        loader.releaseUnload(call: 1)
        try await loader.waitForEvent("unloaded", count: 2)
        XCTAssertEqual(loader.startedFilenames, ["alpha.gguf"], "Only the original load ever ran")
        XCTAssertEqual(manager.state, .idle)
    }

    /// If the core ever answers that no model is loaded while the manager holds one as loaded,
    /// the manager forgets it, so the next request loads again instead of every later request
    /// failing the same way until the app restarts. The test loader never loads anything into the
    /// real core, which is exactly that mismatch.
    func test_generateFindingNoModelInTheCoreReloadsOnTheNextRequest() async throws {
        let loader = GatedModelLoader()
        let manager = try makeManager(loader)
        try await manager.prepare()

        do {
            _ = try await manager.generate(prompt: "Hello", options: options, onPartialRawText: nil)
            XCTFail("Expected the core to report that no model is loaded")
        } catch LlamaRuntimeError.modelNotLoaded {
            // Expected.
        }
        XCTAssertNil(manager.loadedModelFileURL)

        try await manager.prepare()
        XCTAssertEqual(loader.startedFilenames, ["alpha.gguf", "alpha.gguf"])
        XCTAssertEqual(manager.state, .ready("Loaded alpha.gguf in-process."))
    }

    func test_prefillFindingNoModelInTheCoreReloadsOnTheNextRequest() async throws {
        let loader = GatedModelLoader()
        let manager = try makeManager(loader)
        try await manager.prepare()

        do {
            try await manager.prefill(prompt: "Hello", options: options)
            XCTFail("Expected the core to report that no model is loaded")
        } catch LlamaRuntimeError.modelNotLoaded {
            // Expected.
        }

        try await manager.prepare()
        XCTAssertEqual(loader.startedFilenames, ["alpha.gguf", "alpha.gguf"])
    }

    func test_failedLoadReachesEveryWaiterAndAllowsARetry() async throws {
        let loader = GatedModelLoader()
        loader.holdLoads()
        loader.failLoads(of: "alpha.gguf", message: "alpha is corrupt")
        let manager = try makeManager(loader)
        var states: [RuntimeBootstrapState] = []
        let observation = manager.$state.sink { states.append($0) }
        defer { observation.cancel() }

        let first = Task { try await manager.prepare() }
        let second = Task { try await manager.prepare() }
        try await loader.waitForStartedLoads(1)
        loader.release(call: 0)

        for waiter in [first, second] {
            do {
                try await waiter.value
                XCTFail("Expected the load failure")
            } catch LlamaRuntimeError.unavailable(let message) {
                XCTAssertEqual(message, "alpha is corrupt")
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertEqual(manager.state, .failed("alpha is corrupt"))
        XCTAssertNil(manager.loadedModelFileURL)
        XCTAssertEqual(states.filter { $0 == .failed("alpha is corrupt") }.count, 1, "One load publishes one failure")

        let retry = Task { try await manager.prepare() }
        try await loader.waitForStartedLoads(2)
        loader.release(call: 1)
        _ = try? await retry.value
        XCTAssertEqual(loader.startedFilenames, ["alpha.gguf", "alpha.gguf"])
    }

    func test_selectModel_switchesModelsAndSkipsTheOneAlreadyLoaded() async throws {
        let loader = GatedModelLoader()
        let manager = try makeManager(loader)
        try await manager.prepare()

        try await manager.selectModel(filename: "beta.gguf")
        XCTAssertEqual(manager.currentModelFilename, "beta.gguf")
        XCTAssertEqual(manager.state, .ready("Loaded beta.gguf in-process."))

        try await manager.selectModel(filename: "beta.gguf")
        XCTAssertEqual(loader.startedFilenames, ["alpha.gguf", "beta.gguf"])
    }
}
