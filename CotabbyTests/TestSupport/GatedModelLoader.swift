import Foundation
import XCTest
@testable import Cotabby

/// A stand-in for `LlamaRuntimeCore.prepare` and `shutdown` that never touches llama.cpp. Each
/// load can be held open and released by call order, so a test decides exactly when a model
/// "finishes loading" relative to a model switch or a stop; unloads can be held the same way.
final class GatedModelLoader: @unchecked Sendable {
    private let lock = NSLock()
    private var holdsLoads = false
    private var gates: [DispatchSemaphore] = []
    private var started: [String] = []
    private var failureMessages: [String: String] = [:]
    private var holdsUnloads = false
    private var unloadGates: [DispatchSemaphore] = []
    private var log: [String] = []

    /// Filenames in the order their loads began.
    var startedFilenames: [String] {
        lock.withLock { started }
    }

    /// Every load and unload in the order it began ("load alpha.gguf", "unload") or, for an
    /// unload, finished ("unloaded"), so a test can check what overlapped what.
    var events: [String] {
        lock.withLock { log }
    }

    /// Every unload that starts after this call blocks until `releaseUnload(call:)` names it.
    func holdUnloads() {
        lock.withLock { holdsUnloads = true }
    }

    /// Lets the unload that started `call`-th (zero-based) finish.
    func releaseUnload(call: Int) {
        lock.withLock { unloadGates.indices.contains(call) ? unloadGates[call] : nil }?.signal()
    }

    func unload() {
        let gate = lock.withLock { () -> DispatchSemaphore in
            log.append("unload")
            // Balanced the same way as a load's gate: see `load`.
            let gate = DispatchSemaphore(value: 0)
            if !holdsUnloads {
                gate.signal()
            }
            unloadGates.append(gate)
            return gate
        }
        gate.wait()
        lock.withLock { log.append("unloaded") }
    }

    /// Every load that starts after this call blocks until `release(call:)` names it.
    func holdLoads() {
        lock.withLock { holdsLoads = true }
    }

    /// Lets the load that started `call`-th (zero-based) finish.
    func release(call: Int) {
        lock.withLock { gates.indices.contains(call) ? gates[call] : nil }?.signal()
    }

    func failLoads(of filename: String, message: String) {
        lock.withLock { failureMessages[filename] = message }
    }

    func load(_ resolvedRuntime: ResolvedLlamaRuntime, _ configuration: LlamaRuntimeConfiguration) throws -> PreparedLlamaRuntime {
        let filename = resolvedRuntime.modelFileURL.lastPathComponent
        let (gate, failureMessage) = lock.withLock { () -> (DispatchSemaphore, String?) in
            started.append(filename)
            log.append("load \(filename)")
            // Always created at zero and balanced by exactly one signal: libdispatch traps when
            // a semaphore is released below the value it was created with.
            let gate = DispatchSemaphore(value: 0)
            if !holdsLoads {
                gate.signal()
            }
            gates.append(gate)
            return (gate, failureMessages[filename])
        }
        gate.wait()
        if let failureMessage {
            throw LlamaRuntimeError.unavailable(failureMessage)
        }
        return PreparedLlamaRuntime(
            resolvedRuntime: resolvedRuntime,
            contextWindowTokens: Int(configuration.contextWindowTokens),
            batchSize: Int(configuration.batchSize),
            threadCount: 1,
            gpuLayerCount: 0,
            missingStartToken: nil
        )
    }

    /// Plants placeholder `.gguf` files in `directory` and returns a manager whose loads go
    /// through this loader. The files only need to exist for `BundledRuntimeLocator` to list them.
    @MainActor
    func makeManager(in directory: URL, filenames: [String]) throws -> LlamaRuntimeManager {
        for filename in filenames {
            try Data("not a real model".utf8).write(to: directory.appendingPathComponent(filename))
        }
        return TestLifetime.retain(LlamaRuntimeManager(
            configuration: LlamaRuntimeConfiguration(
                runtimeDirectoryPath: directory.path,
                // An empty preferred list keeps discovery ordering purely alphabetical.
                preferredModelNames: [],
                contextWindowTokens: 512,
                batchSize: 128,
                gpuLayerCount: 0
            ),
            runtimeLocator: BundledRuntimeLocator(),
            loadModel: { [self] resolvedRuntime, configuration in
                try load(resolvedRuntime, configuration)
            },
            unloadModel: { [self] in
                unload()
            }
        ))
    }

    /// Polls until the `count`-th load has begun. Loads start on a detached task, so there is no
    /// main-actor signal to await instead.
    func waitForStartedLoads(_ count: Int, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<1_000 {
            if startedFilenames.count >= count {
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Expected \(count) load(s) to start, saw \(startedFilenames)", file: file, line: line)
    }

    /// Polls until `event` has been logged `count` times.
    func waitForEvent(_ event: String, count: Int = 1, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<1_000 {
            if events.filter({ $0 == event }).count >= count {
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Expected \(count)× \(event), saw \(events)", file: file, line: line)
    }
}
