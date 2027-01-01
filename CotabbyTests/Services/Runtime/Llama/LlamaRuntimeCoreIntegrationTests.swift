import Foundation
import XCTest
@testable import Cotabby

/// Opt-in real-model checks for the Swift/native boundary. Pure byte-buffer tests cover individual
/// Unicode fragments; these tests verify that a loaded runtime streams and restores full requests.
final class LlamaRuntimeCoreIntegrationTests: XCTestCase {
    func testRestoredRequestMatchesFreshRequest() throws {
        let core = try makeCore()
        defer { core.shutdown() }
        let prompt = "Hi Alex, thanks for sending the project update. I will review the schedule and send you my"
        let cold = try core.generate(prompt: prompt, options: options)
        let warm = try core.generate(prompt: prompt, options: options)
        XCTAssertFalse(cold.text.isEmpty)
        XCTAssertEqual(warm.text, cold.text, "Discarded suggestions must not change sampler or prompt state")
        XCTAssertEqual(warm.averageLogprob, cold.averageLogprob)
        XCTAssertEqual(warm.suppressedByLowConfidence, cold.suppressedByLowConfidence)
    }

    /// Cache reuse must reset the distribution sampler as well as native KV. A fixed seed belongs
    /// to each request, so repeatedly discarding a sampled suggestion cannot advance the next
    /// request's random stream or leave generated words in its repetition history.
    func testSampledRestoredRequestResetsRandomStreamAndRepetitionHistory() throws {
        let core = try makeCore()
        defer { core.shutdown() }
        let prompt = "Hi Alex, thanks for sending the project update. I will review the schedule and send you my"

        for configuration in sampledConfigurations {
            core.resetPromptCache()
            let cold = try core.generate(prompt: prompt, options: configuration.options)
            XCTAssertFalse(cold.text.isEmpty, configuration.label)
            for repetition in 1...2 {
                let reused = try core.generate(prompt: prompt, options: configuration.options)
                XCTAssertEqual(
                    reused.text, cold.text,
                    "\(configuration.label), discarded tail \(repetition): sampler state must restart from the writer's prompt"
                )
            }
        }
    }

    /// Changing the writer's prompt exercises restoration beyond an identical-request shortcut.
    /// The same edited prompt must produce the same sampled continuation with retained native
    /// state or a freshly reset cache; neither the discarded tail nor its RNG draws are context.
    func testSampledEditedPromptMatchesFreshStateAfterDiscardedGeneration() throws {
        let core = try makeCore()
        defer { core.shutdown() }
        let original = "Hi Alex, thanks for sending the project update. I will review the schedule and send you my"
        let editedPrompts = [original + " feedback", String(original.dropLast(2)) + "our feedback"]

        for configuration in sampledConfigurations {
            for edited in editedPrompts {
                core.resetPromptCache()
                _ = try core.generate(prompt: original, options: configuration.options)
                let reused = try core.generate(prompt: edited, options: configuration.options)
                core.resetPromptCache()
                let fresh = try core.generate(prompt: edited, options: configuration.options)
                XCTAssertFalse(fresh.text.isEmpty, configuration.label)
                XCTAssertEqual(
                    reused.text, fresh.text,
                    "\(configuration.label): retained generation changed the sampled result for \(edited)"
                )
            }
        }
    }

    /// A focus change resets the cache on the main actor, so the reset must return while another
    /// request is still using it. The new field's prompt is then decoded from scratch and kept: the
    /// earlier reset must not discard it when the old request finally ends.
    ///
    /// The old request is held inside its first streamed partial, so it has the cache for certain
    /// when the reset is made. The new prompt extends the old one: without the reset it would reuse
    /// the old tokens.
    func testResetDuringGenerationReturnsImmediatelyAndKeepsTheNextPrompt() throws {
        let core = try makeCore()
        defer { core.shutdown() }
        let oldField = "Hi Alex, thanks for sending the project update. I will review the schedule and send you my"
        let newField = oldField + " feedback"
        let options = options
        let fresh = try core.generate(prompt: newField, options: options)
        core.resetPromptCache()

        let generating = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let oldFinished = expectation(description: "old field finished")
        DispatchQueue.global().async {
            var isFirstPartial = true
            _ = try? core.generate(prompt: oldField, options: options) { _ in
                guard isFirstPartial else { return }
                isFirstPartial = false
                generating.signal()
                release.wait()
            }
            oldFinished.fulfill()
        }
        XCTAssertEqual(generating.wait(timeout: .now() + 30), .success, "The old request never streamed")

        // Off this thread, so a reset that waits fails the test instead of hanging it.
        let resetReturned = expectation(description: "reset returned")
        DispatchQueue.global().async {
            core.resetPromptCache()
            resetReturned.fulfill()
        }
        let result = XCTWaiter().wait(for: [resetReturned], timeout: 5)
        release.signal()
        XCTAssertEqual(result, .completed, "The reset waited for the running request")

        let first = try core.generate(prompt: newField, options: options)
        XCTAssertEqual(core.lastReusedPromptTokens, 0, "The reset cache was still used")
        XCTAssertEqual(first.text, fresh.text)
        wait(for: [oldFinished], timeout: 30)
        let second = try core.generate(prompt: newField, options: options)
        XCTAssertGreaterThan(core.lastReusedPromptTokens, 0, "The earlier reset discarded the new field's prompt")
        XCTAssertEqual(second.text, fresh.text)
    }

    func testHealingStreamsOnlyValidCumulativeContinuation() throws {
        let core = try makeCore()
        defer { core.shutdown() }
        // Include both a partial word and a completed word. Healing permits a whitespace-leading
        // next token after a complete word; it does not force another letter onto every word.
        for prompt in ["Please send me the sched", "Please send me the schedule", "The café serves "] {
            var partials: [String] = []
            let result = try core.generate(prompt: prompt, options: options) { partials.append($0) }
            XCTAssertFalse(result.text.isEmpty)
            XCTAssertFalse(result.text.contains("\u{FFFD}"))
            XCTAssertEqual(partials.last, result.text)
            for pair in zip(partials, partials.dropFirst()) {
                XCTAssertTrue(pair.1.hasPrefix(pair.0), "Streaming text must grow monotonically")
            }
        }
    }

    /// Each transition starts with a generated tail still in native KV. Appending, retokenizing,
    /// and shortening must restore only the shared prompt or fall back to a fresh sequence; the
    /// previous prediction must never become context merely because it remains allocated.
    func testRetainedGenerationTailDoesNotChangeEditedPromptResults() throws {
        let core = try makeCore()
        defer { core.shutdown() }
        let original = "Hi Alex, thanks for sending the project update. I will review the schedule and send you my"
        let editedPrompts = [
            original + " feedback",
            String(original.dropLast(2)) + "our feedback",
            String(original.dropLast(18)),
            "A different document starts with the following summary of the project"
        ]

        for edited in editedPrompts {
            _ = try core.generate(prompt: original, options: options)
            let reused = try core.generate(prompt: edited, options: options)
            core.resetPromptCache()
            let fresh = try core.generate(prompt: edited, options: options)
            XCTAssertEqual(reused.text, fresh.text, "Retained tail changed the completion for: \(edited)")
            XCTAssertEqual(reused.averageLogprob, fresh.averageLogprob)
        }
    }

    /// Reuse is decided from the token prefix alone. An edited prompt must keep the shared prefix
    /// and produce exactly the fresh result. With a sliding-window model this is the case
    /// `swa_full` enables: the trim lands inside the window instead of rebuilding.
    func testEditedPromptReusesSharedPrefixAndMatchesFreshRequest() throws {
        let core = try makeCore()
        defer { core.shutdown() }
        let original = "Hi Alex, thanks for sending the project update. I will review the schedule and send you my"
        for edited in [original + " feedback", String(original.dropLast(2)) + "our feedback"] {
            core.resetPromptCache()
            _ = try core.generate(prompt: original, options: options)
            let reused = try core.generate(prompt: edited, options: options)
            XCTAssertGreaterThan(core.lastReusedPromptTokens, 0, "A shared token prefix must be kept: \(edited)")
            core.resetPromptCache()
            let fresh = try core.generate(prompt: edited, options: options)
            XCTAssertEqual(core.lastReusedPromptTokens, 0)
            XCTAssertEqual(reused.text, fresh.text, "Prefix reuse changed the completion for: \(edited)")
        }
    }

    /// A different output budget or sampler setting must not discard the cached prompt: the budget
    /// lives in the Swift loop and the sampler chain is swapped in place. The reused request must
    /// still sample exactly like a fresh sequence built with the new settings.
    func testSamplingChangeKeepsPromptAndMatchesFreshRequest() throws {
        let core = try makeCore()
        defer { core.shutdown() }
        let prompt = "Hi Alex, thanks for sending the project update. I will review the schedule and send you my"
        for configuration in sampledConfigurations {
            core.resetPromptCache()
            _ = try core.generate(prompt: prompt, options: options)
            let changed = LlamaGenerationOptions(
                maxPredictionTokens: configuration.options.maxPredictionTokens - 4,
                temperature: configuration.options.temperature,
                topK: configuration.options.topK,
                topP: configuration.options.topP,
                minP: configuration.options.minP,
                repetitionPenalty: configuration.options.repetitionPenalty,
                seed: configuration.options.seed,
                stopAtArgmaxEOG: false
            )
            let reused = try core.generate(prompt: prompt, options: changed)
            XCTAssertGreaterThan(core.lastReusedPromptTokens, 0, "\(configuration.label): sampling change must keep the prompt")
            core.resetPromptCache()
            let fresh = try core.generate(prompt: prompt, options: changed)
            XCTAssertEqual(reused.text, fresh.text, "\(configuration.label): swapped sampler diverged from a fresh one")
        }
    }

    func testCancelledRetainedTailCanBeRestoredByNextRequest() throws {
        let core = try makeCore()
        defer { core.shutdown() }
        let prompt = "Hi Alex, thanks for sending the project update. I will review the schedule and send you my"
        let operationID = UUID()
        var didCancel = false
        _ = try core.generate(prompt: prompt, options: options, operationID: operationID) { _ in
            // This deterministic native cancellation happens after visible generation began,
            // exercising restoration of a retained tail and a still-set cancellation flag.
            if !didCancel {
                didCancel = true
                core.abortInFlightGeneration(operationID: operationID)
            }
        }
        XCTAssertTrue(didCancel)
        let reused = try core.generate(prompt: prompt, options: options)
        core.resetPromptCache()
        let fresh = try core.generate(prompt: prompt, options: options)
        XCTAssertEqual(reused.text, fresh.text)
    }

    /// A keystroke that lands while a prompt is still decoding cancels it between native batches.
    /// The next request must continue from the batches already decoded, not from zero, and still
    /// produce exactly the fresh result. The small batch size gives the abort many places to land.
    func testCancelledPromptDecodeResumesAndMatchesFreshRequest() async throws {
        let core = try makeCore(batchSize: 32)
        defer { core.shutdown() }
        let head = Self.numberedNotes(0 ..< 18)
        let superseded = head + Self.numberedNotes(18 ..< 36) + "Hi Alex, I will review the schedule and send you my"
        let next = superseded + " feedback"
        core.resetPromptCache()
        let fresh = try core.generate(prompt: next, options: options)
        XCTAssertFalse(fresh.text.isEmpty)

        // First with nothing cached, then with a shared head already decoded: a cancelled suffix
        // must not cost the head either.
        for warmHead in [nil, head] {
            var resumed = 0
            for delay in stride(from: 10, through: 400, by: 15) where resumed < 3 {
                core.resetPromptCache()
                var headTokens = 0
                if let warmHead {
                    try core.prefill(prompt: warmHead, options: options)
                    headTokens = core.lastPromptTokenCount
                }
                guard try await cancelledPrefill(superseded, core: core, afterMilliseconds: delay) else { break }

                let result = try core.generate(prompt: next, options: options)
                XCTAssertEqual(result.text, fresh.text, "Resuming a cancelled prompt changed the completion")
                let reused = core.lastReusedPromptTokens
                // Retokenization at the head's end may change its last few tokens.
                XCTAssertGreaterThanOrEqual(reused, headTokens - 16, "A cancelled suffix discarded the shared head")
                if reused > headTokens { resumed += 1 }
            }
            XCTAssertGreaterThan(resumed, 0, "No cancelled prompt decode was resumed (warm head: \(warmHead != nil))")
        }
    }

    /// Text that diverges inside the kept part must not inherit any of it: hybrid models have no
    /// checkpoint there and rebuild, attention models trim to the shared tokens.
    func testDivergingPromptAfterCancelledDecodeMatchesFreshRequest() async throws {
        let core = try makeCore(batchSize: 32)
        defer { core.shutdown() }
        let superseded = Self.numberedNotes(0 ..< 36) + "Hi Alex, I will review the schedule and send you my"
        let diverging = Self.numberedNotes(0 ..< 2) + "Dear Priya, thank you for sending the project"
        core.resetPromptCache()
        let fresh = try core.generate(prompt: diverging, options: options)
        XCTAssertFalse(fresh.text.isEmpty)
        let divergingTokens = core.lastPromptTokenCount
        var compared = 0
        for delay in stride(from: 10, through: 400, by: 15) where compared < 3 {
            core.resetPromptCache()
            guard try await cancelledPrefill(superseded, core: core, afterMilliseconds: delay) else { break }
            // Only a kept part longer than the whole diverging prompt is certain to contain text the
            // new prompt must not inherit. A cancel that lands earlier would compare two fresh builds.
            guard core.cachedPromptTokenCount > divergingTokens else { continue }
            let result = try core.generate(prompt: diverging, options: options)
            XCTAssertEqual(result.text, fresh.text, "Text from a cancelled prompt leaked into another one")
            compared += 1
        }
        XCTAssertGreaterThan(compared, 0, "No cancelled prompt decode kept text past the point where the prompts diverge")
    }

    /// Starts decoding `prompt` and aborts it after `delay`, the way `LlamaRuntimeManager` does
    /// when a newer request arrives. Returns false when the decode finished before the abort.
    private func cancelledPrefill(_ prompt: String, core: LlamaRuntimeCore, afterMilliseconds delay: Int) async throws -> Bool {
        let operationID = UUID()
        let options = options
        let task = Task.detached { try core.prefill(prompt: prompt, options: options, operationID: operationID) }
        try await Task.sleep(for: .milliseconds(delay))
        task.cancel()
        core.abortInFlightGeneration(operationID: operationID)
        do {
            try await task.value
            return false
        } catch is CancellationError {
            return true
        }
    }

    private static func numberedNotes(_ range: Range<Int>) -> String {
        range.map { "Note \($0): the team reviewed the plan and agreed to revisit it next month.\n" }.joined()
    }

    private var options: LlamaGenerationOptions {
        LlamaGenerationOptions(
            maxPredictionTokens: 12,
            temperature: 0,
            topK: 20,
            topP: 0.7,
            minP: 0.08,
            repetitionPenalty: 1.05,
            seed: 42,
            stopAtArgmaxEOG: false
        )
    }

    /// The first two entries cover the production sampler and this round's no-penalty candidate.
    /// Their low temperature can collapse to one allowed token, so the final diagnostic entry
    /// deliberately leaves more choices available and makes a missing RNG reset observable.
    /// These are per-test values; they never change app preferences or the benchmark defaults.
    private var sampledConfigurations: [(label: String, options: LlamaGenerationOptions)] {
        [
            ("sampled baseline", 0.1, 20, 0.7, 0.08, 1.05),
            ("sampled without repetition penalty", 0.1, 20, 0.7, 0.08, 1.0),
            ("RNG diagnostic", 0.8, 0, 1.0, 0.0, 1.0)
        ].map { label, temperature, topK, topP, minP, repetitionPenalty in
            (label, LlamaGenerationOptions(
                maxPredictionTokens: 12,
                temperature: temperature,
                topK: topK,
                topP: topP,
                minP: minP,
                repetitionPenalty: repetitionPenalty,
                seed: 42,
                stopAtArgmaxEOG: false
            ))
        }
    }

    private func makeCore(batchSize: Int32 = 256) throws -> LlamaRuntimeCore {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["COTABBY_TEST_MODEL_PATH"] ?? environment["COTABBY_EVAL_MODEL_PATH"],
              path.hasPrefix("/"), FileManager.default.fileExists(atPath: path) else {
            throw XCTSkip("Set COTABBY_TEST_MODEL_PATH to an absolute GGUF path for native integration tests")
        }
        let modelURL = URL(fileURLWithPath: path)
        let core = LlamaRuntimeCore()
        _ = try core.prepare(
            resolvedRuntime: ResolvedLlamaRuntime(
                modelFileURL: modelURL,
                modelDisplayName: modelURL.lastPathComponent
            ),
            configuration: LlamaRuntimeConfiguration(
                runtimeDirectoryPath: nil,
                preferredModelNames: [],
                contextWindowTokens: 1024,
                batchSize: batchSize,
                gpuLayerCount: -1
            )
        )
        return core
    }
}
