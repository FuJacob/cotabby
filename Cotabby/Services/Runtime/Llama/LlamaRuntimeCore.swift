import Foundation
import Logging
import CotabbyInference

/// File overview:
/// Owns the C++ inference engine and manages the autocomplete KV cache lifecycle. This is the
/// lowest-level runtime boundary in the app: it loads the GGUF model, owns Cotabby's single
/// autocomplete sequence, tokenizes prompts, samples continuations, and frees native resources on
/// shutdown.
///
/// The engine serializes its one mutable llama context internally. This class is `@unchecked
/// Sendable` rather than an `actor` so native work can execute away from MainActor.
/// `autocompleteLock` serializes autocomplete-specific KV-cache state, while a separate
/// `lifecycleCondition` prevents `shutdown()` from unloading the model during generation.

/// Immutable runtime metadata captured after a model has been successfully prepared.
struct PreparedLlamaRuntime: Sendable {
    let resolvedRuntime: ResolvedLlamaRuntime
    let contextWindowTokens: Int
    let batchSize: Int
    let threadCount: Int
    let gpuLayerCount: Int
    /// The start token `tokenize` adds because this model expects it and its file says not to. Part of
    /// this value so a model switch can never pair one model's token with another's vocabulary.
    let missingStartToken: Int32?
}

nonisolated final class LlamaRuntimeCore: @unchecked Sendable {
    private var engine = CotabbyInferenceEngine()
    private var preparedRuntime: PreparedLlamaRuntime?

    private let autocompleteLock = PromptCacheLock()
    /// The one native sequence kept between requests, with the description of what it holds.
    /// Nil whenever no native sequence exists, so a description can never outlive its sequence.
    /// Guarded by `autocompleteLock`.
    private var cachedSequence: CachedSequence?
    /// Prompt tokens the most recent generate/prefill kept from native KV instead of decoding
    /// (0 after a fresh build). Integration tests read it to prove reuse actually happened;
    /// equal outputs alone cannot distinguish a reused cache from a silent rebuild.
    private(set) var lastReusedPromptTokens = 0
    /// Prompt tokens the most recent generate/prefill needed in native KV (after healing and
    /// front truncation). With `lastReusedPromptTokens` it gives the tokens actually decoded,
    /// which is what a latency benchmark has to attribute a slow request to.
    private(set) var lastPromptTokenCount = 0
    /// Prompt tokens the cached sequence is known to hold right now (0 when nothing is cached). After
    /// a cancelled prompt decode this is the part that was kept, which integration tests need to
    /// prove that a cancel landed mid-prompt: one that lands before the first batch keeps nothing
    /// and makes the next request an ordinary fresh build. Waits for an operation in flight.
    var cachedPromptTokenCount: Int {
        autocompleteLock.withExclusiveAccess(discard: discardAutocompleteSequence) {
            cachedSequence?.promptTokens.count ?? 0
        }
    }
    /// Tokens the most recent generate sampled, the end-of-generation token excepted. This is what a
    /// benchmark divides decode time by, so it includes tokens that only replayed the healing prefix:
    /// each cost a full sampling step although it added no visible text and is not charged to the
    /// output budget. Streaming callbacks are not a token count either: the healing buffer withholds
    /// a piece that ends mid-character, so two tokens can arrive as one callback.
    private(set) var lastSampledTokenCount = 0

    /// The sequence the in-flight autocomplete operation is decoding into, published for
    /// `abortInFlightGeneration` to target from the canceller's thread. Guarded by its own lock
    /// because the abort fires while `autocompleteLock` is held by the very work being aborted.
    private let abortTargetLock = NSLock()
    private var abortTarget: AbortTarget?

    /// A restoration miss describes one checkpoint/prefix, not a model family's permanent
    /// capability. Log the first miss prominently and keep trying later compatible prompts.
    private var loggedTrimRejectionForCurrentModel = false

    /// Coordinates model lifecycle with in-flight work. `withActiveOperation` counts each generate
    /// or prefill in and out; `shutdown()` sets the shutting-down flag and blocks until the count
    /// drains before unloading.
    private let lifecycleCondition = NSCondition()
    private var activeOperationCount = 0
    private var isShuttingDown = false

    // MARK: - Model lifecycle

    /// Loads the requested model once and records the characteristics prompt budgeting and the
    /// load log lines need.
    func prepare(
        resolvedRuntime: ResolvedLlamaRuntime,
        configuration: LlamaRuntimeConfiguration
    ) throws -> PreparedLlamaRuntime {
        if let preparedRuntime,
           preparedRuntime.resolvedRuntime.modelFileURL == resolvedRuntime.modelFileURL {
            return preparedRuntime
        }

        if preparedRuntime != nil {
            shutdown()
        }

        CotabbyLogger.runtime.info(
            "Loading model",
            metadata: [
                "model_path": .string(resolvedRuntime.modelFileURL.path),
                "context_window_tokens": .stringConvertible(configuration.contextWindowTokens),
                "batch_size": .stringConvertible(configuration.batchSize),
                "gpu_layers": .stringConvertible(configuration.gpuLayerCount)
            ]
        )
        let status = engine.loadModel(
            resolvedRuntime.modelFileURL.path,
            configuration.gpuLayerCount,
            configuration.contextWindowTokens,
            configuration.batchSize
        )

        guard status == .ok else {
            CotabbyLogger.runtime.error(
                "Model load failed",
                metadata: [
                    "model": .string(resolvedRuntime.modelDisplayName),
                    "model_path": .string(resolvedRuntime.modelFileURL.path)
                ]
            )
            throw LlamaRuntimeError.unavailable(
                "Unable to load \(resolvedRuntime.modelDisplayName) with CotabbyInferenceEngine."
            )
        }

        let result = PreparedLlamaRuntime(
            resolvedRuntime: resolvedRuntime,
            contextWindowTokens: Int(engine.getContextWindowTokens()),
            batchSize: Int(engine.getBatchSize()),
            threadCount: Int(engine.getThreadCount()),
            gpuLayerCount: Int(engine.getGPULayerCount()),
            missingStartToken: GGUFStartTokenPolicy.missingStartToken(inModelAt: resolvedRuntime.modelFileURL)
        )
        self.preparedRuntime = result
        loggedTrimRejectionForCurrentModel = false
        CotabbyLogger.runtime.info(
            "Model loaded",
            metadata: [
                "model": .string(resolvedRuntime.modelDisplayName),
                "context_window_tokens": .stringConvertible(result.contextWindowTokens),
                "batch_size": .stringConvertible(result.batchSize),
                "threads": .stringConvertible(result.threadCount),
                "gpu_layers": .stringConvertible(result.gpuLayerCount),
                "adds_missing_start_token": .stringConvertible(result.missingStartToken != nil),
                "backend": .string("CotabbyInferenceEngine (llama.cpp in-process)")
            ]
        )
        return result
    }

    // MARK: - Autocomplete generation

    /// Prepares the prompt context, reusing cached KV state when safe, then samples a short completion.
    /// Holds `autocompleteLock` for the full call to prevent concurrent KV cache mutation.
    /// `onPartialRawText` receives the cumulative raw completion after each sampled token, on the
    /// calling (detached) thread, so the UI can render ghost text before the decode finishes.
    func generate(
        prompt: String,
        options: LlamaGenerationOptions,
        operationID: UUID = UUID(),
        onPartialRawText: ((String) -> Void)? = nil
    ) throws -> LlamaGenerationOutput {
        try withActiveOperation {
            // Tokenization reads native vocabulary; lifecycle ownership must begin before that
            // read so shutdown cannot free the model while this request waits for the cache lock.
            let preparation = try preparedPrompt(prompt: prompt, options: options, kind: "generate")
            lastPromptTokenCount = preparation.promptTokens.count
            // Registered before `obtainAutocompleteSequence` because that call publishes the abort
            // target ahead of its prompt decode; every exit (including a cancelled prefill
            // throwing) must clear it so a late abort can never flag a recycled sequence slot.
            defer { clearAbortTarget() }

            // Generated tokens stay in native memory after this call until the next request
            // reveals the exact shared prefix to restore. Eagerly restoring this whole prompt
            // would replay its tail now and a second time during reuse. The exit defer closes this
            // operation's abort target; successful restoration in obtain rearms native
            // cancellation before publishing the next operation's target.
            let sequenceID = try obtainAutocompleteSequence(
                preparation: preparation,
                options: options,
                operationID: operationID
            )
            return runEngineSampledDecode(
                sequenceID: sequenceID,
                options: options,
                prompt: prompt,
                healingPrefix: preparation.healingPrefix,
                onPartialRawText: onPartialRawText
            )
        }
    }

    /// Decodes `prompt` into the autocomplete KV cache without sampling, so the next `generate`
    /// whose prompt extends this one only pays for the typed delta. This is the llama half of
    /// prewarm-on-focus: a new field's prompt replaces the previous field's sequence, and without a
    /// prefill the first suggestion in every field pays the full cold prompt decode.
    func prefill(
        prompt: String,
        options: LlamaGenerationOptions,
        operationID: UUID = UUID()
    ) throws {
        try withActiveOperation {
            let preparation = try preparedPrompt(prompt: prompt, options: options, kind: "prefill")
            lastPromptTokenCount = preparation.promptTokens.count
            // Same exit guarantee as `generate`: see the comment there.
            defer { clearAbortTarget() }

            // A superseding generation cancels the warmup task before contending on the lock.
            // The engine-level abort only reaches a decode that already published its target, so
            // close the window where the cancel landed while this prefill was still tokenizing
            // or queued.
            guard !Task.isCancelled else {
                throw CancellationError()
            }

            let sequenceID = try obtainAutocompleteSequence(
                preparation: preparation,
                options: options,
                operationID: operationID
            )

            // The seed is sampled but not decoded; prefill already has prompt-only KV. Trimming
            // clears pending sampling and cancellation without requiring recurrent rollback.
            clearAbortTarget()
            if !engine.trimKV(sequenceID, Int32(preparation.promptTokens.count)) {
                discardAutocompleteSequence()
                logTrimRejectionIfNeeded(reusableTokenCount: preparation.promptTokens.count)
            }
        }
    }

    /// Runs `body` as the one autocomplete operation in flight. Registering with the lifecycle
    /// gate first keeps `shutdown()` from unloading the model underneath it, and holding
    /// `autocompleteLock` for the whole body keeps the cached sequence from being mutated by a
    /// concurrent request.
    private func withActiveOperation<Value>(_ body: () throws -> Value) throws -> Value {
        lifecycleCondition.lock()
        guard !isShuttingDown else {
            lifecycleCondition.unlock()
            throw LlamaRuntimeError.unavailable("The runtime is shutting down.")
        }
        activeOperationCount += 1
        lifecycleCondition.unlock()

        defer {
            lifecycleCondition.lock()
            activeOperationCount -= 1
            lifecycleCondition.broadcast()
            lifecycleCondition.unlock()
        }

        return try autocompleteLock.withExclusiveAccess(discard: discardAutocompleteSequence) {
            try Task.checkCancellation()
            return try body()
        }
    }

    /// Stops an operation between prompt batches or sampled tokens. The currently submitted
    /// native decode finishes; the next batch observes this flag instead of processing the rest
    /// of a stale prompt. Safe from any thread: the engine flag
    /// is atomic and its sequence lookup is mutex-guarded; a no-op when nothing is in flight.
    func abortInFlightGeneration(operationID: UUID) {
        abortTargetLock.lock()
        defer { abortTargetLock.unlock() }
        guard let abortTarget, abortTarget.operationID == operationID else {
            return
        }
        engine.cancelSequence(abortTarget.sequenceID)
    }

    private func setAbortTarget(_ sequenceID: Int32, operationID: UUID) {
        abortTargetLock.lock()
        abortTarget = AbortTarget(sequenceID: sequenceID, operationID: operationID)
        // A cancellation can arrive during tokenization, before there is a native target. Close
        // that gap when publishing the target so stale work cannot enter an entire prompt decode.
        if Task.isCancelled { engine.cancelSequence(sequenceID) }
        abortTargetLock.unlock()
    }

    private func clearAbortTarget() {
        abortTargetLock.lock()
        abortTarget = nil
        abortTargetLock.unlock()
    }

    /// Shared tokenize/truncate/log front half of `generate` and `prefill`.
    private func preparedPrompt(
        prompt: String,
        options: LlamaGenerationOptions,
        kind: String
    ) throws -> PreparedPrompt {
        guard let preparedRuntime else {
            throw LlamaRuntimeError.modelNotLoaded
        }

        let promptBytes = Array(prompt.utf8)
        let allPromptTokens = tokenize(prompt, missingStartToken: preparedRuntime.missingStartToken)
        guard !allPromptTokens.isEmpty else {
            CotabbyLogger.runtime.error(
                "Tokenization returned no prompt tokens",
                metadata: ["prompt_bytes": .stringConvertible(promptBytes.count)]
            )
            throw LlamaRuntimeError.generationFailed("Tokenization returned no prompt tokens.")
        }

        // Reconsider the entire bounded word fragment, not just its last vocabulary token.
        // The pure plan protects byte identity; native sampling enforces the resulting prefix.
        // A caret inside a word keeps the unhealed prompt so the whitespace mask stays in force.
        let healing = options.forceWordContinuation
            ? TokenHealingPlan.unhealed(tokens: allPromptTokens)
            : TokenHealingPlan(
                prompt: prompt, tokens: allPromptTokens, singleLine: options.singleLine,
                piece: { Array(engine.tokenPiece($0)) }
            )
        let tokens = healing.promptTokens
        let healingPrefix = healing.replayBytes
        // A byte-fallback vocabulary can replay at most one token per prefix byte. Reserve a
        // separate bounded allowance so healing cannot consume the user's output-token budget.
        // A front-truncated prompt shifts every token position, so its token prefix no longer
        // matches the cached one and reuse simply finds nothing in common; no flag is needed.
        let maxPromptTokens = max(1, preparedRuntime.contextWindowTokens
            - options.maxPredictionTokens - healingPrefix.count)
        var promptTokens = Array(tokens.suffix(maxPromptTokens))
        if let missingStartToken = preparedRuntime.missingStartToken,
           promptTokens.count > 1, promptTokens.count < tokens.count {
            // The cut dropped the start token with the oldest text; these models fail without it.
            // With room for a single token, the newest text is worth more than the marker.
            promptTokens[0] = missingStartToken
        }
        // Logged after healing and front truncation so `prompt_tokens` is the sequence a cold
        // decode really processes. `scripts/latency_report.py` reports it as the cost of a full
        // prompt decode; the raw tokenizer count would overstate that.
        CotabbyLogger.runtime.debug(
            "Decode start",
            metadata: [
                "kind": .string(kind),
                "prompt_tokens": .stringConvertible(promptTokens.count),
                "max_tokens": .stringConvertible(options.maxPredictionTokens)
            ]
        )
        return PreparedPrompt(
            promptBytes: promptBytes,
            promptTokens: promptTokens,
            healingPrefix: healingPrefix,
            fingerprint: SamplingFingerprint(options: options)
        )
    }

    private struct PreparedPrompt {
        let promptBytes: [UInt8]
        let promptTokens: [Int32]
        let healingPrefix: [UInt8]
        let fingerprint: SamplingFingerprint
    }

    /// Describes the prompt tokens known to be decoded, not the current end of native KV. Sampling
    /// may leave a generated tail after this prefix; `obtainAutocompleteSequence` must restore the
    /// validated shared prefix before decoding any new request, including a cancelled sequence.
    /// After a cancelled prompt decode `promptTokens` holds only the batches that finished, while
    /// `promptBytes` stays the whole prompt: it only screens out unrelated prompts, and
    /// `promptTokens` alone decides how much is reused.
    private struct CachedSequence {
        let id: Int32
        var promptBytes: [UInt8]
        var promptTokens: [Int32]
        var fingerprint: SamplingFingerprint
    }

    /// The sequence an in-flight operation is decoding into, paired with that operation's
    /// identity so an abort meant for an earlier operation cannot flag its successor.
    private struct AbortTarget {
        let sequenceID: Int32
        let operationID: UUID
    }

    // MARK: - Decoders

    /// The shipping decoder: delegates token selection to the engine's built-in sampler
    /// (`sampleNext`), which applies temperature / top-k / top-p / min-p and commits each token.
    /// The next request restores or discards retained cache after cancellation. `onPartialRawText` receives
    /// cumulative raw completion after each sampled token, on the calling thread.
    private func runEngineSampledDecode(
        sequenceID: Int32,
        options: LlamaGenerationOptions,
        prompt: String,
        healingPrefix: [UInt8],
        onPartialRawText: ((String) -> Void)? = nil
    ) -> LlamaGenerationOutput {
        var generatedText = ""
        var tokensGenerated = 0
        // Every sampled token, for measurement only; `tokensGenerated` alone decides the budget and
        // the confidence average.
        var tokensSampled = 0
        var sumLogprob = 0.0
        var stopReason = "budget_exhausted"
        var buffer = TokenHealingBuffer(replayedPrefix: healingPrefix)
        var replayTokens = 0

        for _ in 0 ..< options.maxPredictionTokens + healingPrefix.count {
            // Cooperative cancellation: when the wrapping Task is cancelled (caller hit a new
            // keystroke, focus changed, Compose started), bail before the next sampleNext call so
            // we release `autocompleteLock` instead of running the full prediction budget and
            // making the next autocomplete wait behind us.
            if Task.isCancelled {
                stopReason = "cancelled"
                break
            }

            let result = engine.sampleNext(sequenceID)

            if result.was_cancelled {
                stopReason = "engine_cancelled"
                break
            }
            if result.is_eos {
                stopReason = "eos"
                break
            }
            tokensSampled += 1
            // The raw distribution's most-likely token is end-of-generation: the model wants to
            // stop here even though the stochastic sampler drew something else. Finalize with the
            // text accumulated so far and discard the sampled-but-unwanted token; this is the
            // anti-rambling stop the sentence classifier cannot express (lists, fragments, code).
            if options.stopAtArgmaxEOG, result.argmax_is_eog {
                stopReason = "argmax_eog"
                break
            }

            let replayWasComplete = buffer.replayComplete
            let partial = buffer.append(tokenBytes: Self.extractPieceBytes(result))
            if buffer.hasReplayMismatch {
                generatedText = ""
                stopReason = "healing_prefix_mismatch"
                break
            }
            if !replayWasComplete && !buffer.hasVisibleBytes {
                replayTokens += 1
                continue
            }
            generatedText = buffer.text
            tokensGenerated += 1
            sumLogprob += Double(result.logprob)
            // Cumulative text, not the delta: consumers render whole partials, and cumulative
            // semantics make late or reordered deliveries harmless downstream.
            if let partial { onPartialRawText?(partial) }

            // Stop at the first natural sentence boundary, at the blank line that ends a multi-line
            // suggestion, or as soon as the text contains a chat-template stop marker, instead of
            // running the full token budget. All are latency-positive (fewer tokens) and add no
            // per-token vocabulary work: they only inspect the text already accumulated. The
            // boundary classifier ignores decimals, abbreviations, and list markers, so it will not
            // truncate "e.g." or "3.14" mid-thought; the marker and blank-line stops produce identical visible text because
            // the normalizer truncates there anyway.
            if let earlyStop = DecodeStopPolicy.verdict(
                accumulated: generatedText,
                tokensGenerated: tokensGenerated,
                minimumTokens: options.sentenceStopMinimumTokens,
                minimumWords: options.sentenceStopMinimumWords,
                prompt: prompt,
                multiLinePrefixText: options.multiLinePrefixText
            ) {
                stopReason = earlyStop.rawValue
                break
            }
            if tokensGenerated >= options.maxPredictionTokens { break }
        }

        lastSampledTokenCount = tokensSampled
        CotabbyLogger.runtime.debug(
            "Decode end",
            metadata: [
                "kind": .string("generate"),
                "tokens_generated": .stringConvertible(tokensGenerated),
                "replay_tokens": .stringConvertible(replayTokens),
                "chars_generated": .stringConvertible(generatedText.count),
                "stop_reason": .string(stopReason)
            ]
        )

        return Self.generationOutput(text: generatedText, sumLogprob: sumLogprob, tokensGenerated: tokensGenerated, options: options)
    }

    /// Confidence affects the returned value after decode; it must not change retained KV state.
    private static func generationOutput(
        text generatedText: String,
        sumLogprob: Double,
        tokensGenerated: Int,
        options: LlamaGenerationOptions
    ) -> LlamaGenerationOutput {
        // The average is only meaningful when the engine actually computed per-token logprobs,
        // which is keyed on the floor being enabled (see setComputeLogprob at sequence setup).
        let averageLogprob: Double? = options.computesLogprob && tokensGenerated > 0
            ? sumLogprob / Double(tokensGenerated)
            : nil
        let suppressed = averageLogprob.map {
            Self.shouldSuppress(averageLogprob: $0, tokensGenerated: tokensGenerated, floor: options.confidenceFloor)
        } ?? false
        return LlamaGenerationOutput(
            text: suppressed ? "" : generatedText,
            averageLogprob: averageLogprob,
            suppressedByLowConfidence: suppressed
        )
    }

    /// Low-confidence gate for the sampled decoder: drop completions the model itself was unsure
    /// about. Disabled by default (confidenceFloor == -infinity). Suppressed output leaves the
    /// same retained native tail as visible output; the next request must restore its own prefix.
    private static func shouldSuppress(
        averageLogprob: Double,
        tokensGenerated: Int,
        floor: Double
    ) -> Bool {
        let suppress = ConfidenceSuppressionPolicy.shouldSuppress(
            averageLogprob: averageLogprob,
            floor: floor
        )
        if suppress {
            CotabbyLogger.runtime.debug(
                "Suppressed low-confidence completion",
                metadata: [
                    "tokens_generated": .stringConvertible(tokensGenerated),
                    "avg_logprob": .stringConvertible(averageLogprob)
                ]
            )
        }
        return suppress
    }

    // MARK: - Cache and lifecycle

    /// Drops the reusable autocomplete sequence while keeping the loaded model alive.
    ///
    /// Never waits for a running operation, because focus changes call this on the main actor: the
    /// operation drops the sequence when it ends, and any request made after this call starts
    /// without it (see `PromptCacheLock`).
    func resetPromptCache() {
        autocompleteLock.requestDiscard(discardAutocompleteSequence)
    }

    /// Called with autocompleteLock held. The logged form of `destroyCachedSequence`, for the
    /// paths where the cache is dropped on purpose rather than replaced by the next prompt.
    private func discardAutocompleteSequence() {
        if let cachedSequence {
            CotabbyLogger.runtime.debug(
                "Prompt cache reset",
                metadata: ["sequence_id": .stringConvertible(cachedSequence.id)]
            )
        }
        destroyCachedSequence()
    }

    /// Called with autocompleteLock held. Frees the native sequence and forgets its prompt
    /// description in one step, so a failed restoration can never masquerade as a reusable prefix
    /// on the next run.
    private func destroyCachedSequence() {
        if let cachedSequence {
            engine.destroySequence(cachedSequence.id)
        }
        cachedSequence = nil
    }

    /// Waits for every in-flight generate or prefill to finish, then frees all
    /// sequences and the loaded model. Blocking is intentional: callers should dispatch this off
    /// the main thread via `Task.detached` when UI responsiveness matters.
    ///
    /// `timeoutSeconds` caps the wait for in-flight work to drain. On timeout we still proceed
    /// with `engine.unloadModel()` so the caller (typically `applicationWillTerminate`) does not
    /// hang the main thread on a runaway generation. A nil timeout waits indefinitely.
    func shutdown(timeoutSeconds: TimeInterval? = nil) {
        CotabbyLogger.runtime.info(
            "Runtime shutdown requested",
            metadata: [
                "timeout_seconds": .string(timeoutSeconds.map { String(format: "%.1f", $0) } ?? "unbounded")
            ]
        )
        lifecycleCondition.lock()
        isShuttingDown = true

        if let timeoutSeconds {
            let deadline = Date(timeIntervalSinceNow: timeoutSeconds)
            while activeOperationCount > 0 {
                if !lifecycleCondition.wait(until: deadline) { break }
            }
        } else {
            while activeOperationCount > 0 {
                lifecycleCondition.wait()
            }
        }
        lifecycleCondition.unlock()

        // Unlike a reset, this waits: after a timeout above, an operation may still be decoding.
        autocompleteLock.waitAndDiscard(discardAutocompleteSequence)
        engine.unloadModel()
        preparedRuntime = nil
        CotabbyLogger.runtime.info("Runtime shutdown complete")

        lifecycleCondition.lock()
        isShuttingDown = false
        lifecycleCondition.unlock()
    }

    // MARK: - Private: autocomplete sequence management

    /// Returns a sequence ID with KV state representing the new prompt. The existing sequence may
    /// retain generated tokens or a cancellation flag; restoration is mandatory before reuse,
    /// even when both prompt descriptions are identical. A missed checkpoint rebuilds cold.
    /// Must be called while holding `autocompleteLock`.
    ///
    /// Reuse is decided here from the token prefix alone. KV contents are a pure function of the
    /// token sequence and its positions, so a shared token prefix is always safe to keep no matter
    /// which field, frame, or request produced it. Callers therefore pass no reuse hint: any
    /// caller-side notion of "same field" would only discard prefixes that are still valid, such
    /// as after a cancelled request or when the field's frame grows while the user types.
    private func obtainAutocompleteSequence(
        preparation: PreparedPrompt,
        options: LlamaGenerationOptions,
        operationID: UUID
    ) throws -> Int32 {
        let promptTokens = preparation.promptTokens
        if adoptSamplingIfNeeded(preparation.fingerprint, options: options),
           let cached = cachedSequence,
           Self.commonPrefixCount(cached.promptBytes, preparation.promptBytes) > 0 {
            let reusableTokenCount = Self.reusableTokenCount(
                commonTokenPrefix: Self.commonPrefixCount(cached.promptTokens, promptTokens),
                newPromptTokenCount: promptTokens.count
            )

            if reusableTokenCount > 0 {
                if engine.trimKV(cached.id, Int32(reusableTokenCount)) {
                    logCacheRestoration(sequenceID: cached.id)
                    let status = decodeReusedSuffix(
                        sequenceID: cached.id,
                        preparation: preparation,
                        reusableTokenCount: reusableTokenCount,
                        options: options,
                        operationID: operationID
                    )
                    if status == .cancelled {
                        // The caller's request was superseded between prompt batches. Do NOT
                        // rebuild fresh here: that would decode the full stale prompt right after
                        // its cancellation. Keep what did decode and surface cancellation.
                        retainDecodedPrompt(sequenceID: cached.id, preparation: preparation)
                        throw CancellationError()
                    }
                    if status != .ok {
                        // Reuse failed mid-decode; fall back to a fresh build.
                        destroyCachedSequence()
                        return try buildFreshSequence(preparation: preparation, options: options, operationID: operationID)
                    }
                    // Recorded only now that the entire prompt decoded successfully.
                    cachedSequence = CachedSequence(
                        id: cached.id,
                        promptBytes: preparation.promptBytes,
                        promptTokens: promptTokens,
                        fingerprint: preparation.fingerprint
                    )
                    lastReusedPromptTokens = reusableTokenCount
                    CotabbyLogger.runtime.debug(
                        "KV prefix reused",
                        metadata: [
                            "reused_tokens": .stringConvertible(reusableTokenCount),
                            "decoded_delta_tokens": .stringConvertible(promptTokens.count - reusableTokenCount)
                        ]
                    )
                    return cached.id
                }

                logTrimRejectionIfNeeded(reusableTokenCount: reusableTokenCount)
            }
        }

        destroyCachedSequence()
        return try buildFreshSequence(preparation: preparation, options: options, operationID: operationID)
    }

    /// Decodes the part of the new prompt that follows the restored prefix into the reused
    /// sequence. `reusableTokenCount` is always below the prompt's token count, so there is at
    /// least one token to decode and a seed token is sampled at its end.
    private func decodeReusedSuffix(
        sequenceID: Int32,
        preparation: PreparedPrompt,
        reusableTokenCount: Int,
        options: LlamaGenerationOptions,
        operationID: UUID
    ) -> EngineStatus {
        // The seed for the reuse path is sampled at the end of this decodePrompt; apply the
        // word-continuation constraint to it like the fresh path does.
        engine.setForceWordContinuation(
            sequenceID,
            preparation.healingPrefix.isEmpty && options.forceWordContinuation
        )
        setCompletionPrefix(preparation.healingPrefix, sequenceID: sequenceID)
        // Per-token log-probabilities cost two O(vocab) passes each in the engine; only compute
        // them when the confidence gate would actually read them. Re-assert per request: the
        // floor is not part of the sampling fingerprint, so a reused sequence must not carry a
        // stale flag.
        engine.setComputeLogprob(sequenceID, options.computesLogprob)
        setAbortTarget(sequenceID, operationID: operationID)
        var remaining = Array(preparation.promptTokens[reusableTokenCount...])
        return engine.decodePrompt(
            sequenceID,
            &remaining,
            Int32(remaining.count),
            Int32(reusableTokenCount)
        )
    }

    /// Brings the live sequence's sampler in line with this request without touching its KV.
    /// A sampling change (temperature, top-k, single-line mask) only affects how the next tokens
    /// are drawn, never the cached prompt, so the native sampler chain is rebuilt in place instead
    /// of destroying the reusable prefix. Returns false when there is no sequence to adopt or the
    /// swap fails; the caller then rebuilds the sequence from scratch. Must be called while
    /// holding `autocompleteLock`.
    private func adoptSamplingIfNeeded(_ fingerprint: SamplingFingerprint, options: LlamaGenerationOptions) -> Bool {
        guard let cached = cachedSequence else { return false }
        guard cached.fingerprint != fingerprint else { return true }
        guard engine.updateSampling(cached.id, Self.samplingConfig(from: options)) else {
            return false
        }
        cachedSequence?.fingerprint = fingerprint
        return true
    }

    /// Must be called with no cached sequence, while holding `autocompleteLock`. The new sequence
    /// becomes the cached one once its whole prompt decoded, or with the part that did when a newer
    /// request cancels it (`retainDecodedPrompt`).
    private func buildFreshSequence(
        preparation: PreparedPrompt,
        options: LlamaGenerationOptions,
        operationID: UUID
    ) throws -> Int32 {
        let healingPrefix = preparation.healingPrefix
        lastReusedPromptTokens = 0
        let config = Self.samplingConfig(from: options)
        let seqID = engine.createSequence(config)
        guard seqID >= 0 else {
            throw LlamaRuntimeError.generationFailed("Unable to create inference sequence.")
        }

        // The engine samples the first (seed) token at the end of decodePrompt, so set the
        // word-continuation constraint here, before decoding.
        engine.setForceWordContinuation(seqID, healingPrefix.isEmpty && options.forceWordContinuation)
        setCompletionPrefix(healingPrefix, sequenceID: seqID)
        // Skip the engine's per-token log-probability work (two O(vocab) passes per token)
        // whenever confidence suppression is disabled — the shipping default — since the value
        // would be summed and then discarded.
        engine.setComputeLogprob(seqID, options.computesLogprob)

        setAbortTarget(seqID, operationID: operationID)
        var tokens = preparation.promptTokens
        let status = engine.decodePrompt(seqID, &tokens, Int32(tokens.count), 0)
        guard status == .ok else {
            if status == .cancelled {
                // Superseded between prompt batches; skip the remaining stale prompt so a new
                // request can acquire the lock. Quiet cancellation, no runtime error.
                retainDecodedPrompt(sequenceID: seqID, preparation: preparation)
                throw CancellationError()
            }
            engine.destroySequence(seqID)
            throw LlamaRuntimeError.generationFailed("Prompt decoding failed.")
        }

        cachedSequence = CachedSequence(
            id: seqID,
            promptBytes: preparation.promptBytes,
            promptTokens: preparation.promptTokens,
            fingerprint: preparation.fingerprint
        )
        return seqID
    }

    /// Keeps the batches a cancelled prompt decode finished, so the next request continues from there.
    ///
    /// While someone types, every key cancels the request before it. Dropping the sequence here
    /// restarted a cold prompt from its first token on each key, so a prompt that takes longer than
    /// one key to decode never finished and no suggestion appeared until the writer paused.
    ///
    /// The engine checks for cancellation only between batches and counts a batch only once it
    /// decoded, so its token count is exact. The next request goes through the same token-prefix
    /// comparison and native restoration as any other: a hybrid model resumes at exactly this
    /// position, or rebuilds when the new prompt differs earlier. The cancellation flag stays set
    /// until that restoration clears it. Must be called while holding `autocompleteLock`.
    private func retainDecodedPrompt(sequenceID: Int32, preparation: PreparedPrompt) {
        let decodedTokenCount = Int(engine.getCacheDiagnostics(sequenceID).decoded_token_count)
        guard decodedTokenCount > 0 else {
            engine.destroySequence(sequenceID)
            cachedSequence = nil
            return
        }
        cachedSequence = CachedSequence(
            id: sequenceID,
            promptBytes: preparation.promptBytes,
            promptTokens: Array(preparation.promptTokens.prefix(decodedTokenCount)),
            fingerprint: preparation.fingerprint
        )
        CotabbyLogger.runtime.debug(
            "Kept the decoded part of a cancelled prompt",
            metadata: [
                "decoded_tokens": .stringConvertible(decodedTokenCount),
                "prompt_tokens": .stringConvertible(preparation.promptTokens.count)
            ]
        )
    }

    /// Records a cold fallback without permanently disabling prefill. A checkpoint is bounded:
    /// editing before it can miss even when ordinary typing reuses the same model successfully.
    private func logTrimRejectionIfNeeded(reusableTokenCount: Int) {
        if !loggedTrimRejectionForCurrentModel {
            loggedTrimRejectionForCurrentModel = true
            CotabbyLogger.runtime.info(
                "Prompt cache restoration missed; rebuilding this request",
                metadata: [
                    "model": .string(preparedRuntime?.resolvedRuntime.modelDisplayName ?? "unknown"),
                    "rejected_reusable_tokens": .stringConvertible(reusableTokenCount)
                ]
            )
            return
        }

        CotabbyLogger.runtime.debug(
            "KV prefix trim rejected; rebuilding sequence",
            metadata: ["rejected_reusable_tokens": .stringConvertible(reusableTokenCount)]
        )
    }

    private func logCacheRestoration(sequenceID: Int32) {
        let cache = engine.getCacheDiagnostics(sequenceID)
        CotabbyLogger.runtime.debug(
            "Prompt cache restored",
            metadata: [
                "reused_tokens": .stringConvertible(cache.decoded_token_count),
                "checkpoint_bytes": .stringConvertible(cache.checkpoint_bytes),
                "checkpoint_position": .stringConvertible(cache.checkpoint_position),
                "restore_replayed_tokens": .stringConvertible(cache.last_restore_replayed_tokens),
                "partial_state_checkpoint": .stringConvertible(cache.uses_partial_checkpoint)
            ]
        )
    }

    // MARK: - Private: helpers

    private func tokenize(_ text: String, missingStartToken: Int32?) -> [Int32] {
        let utf8Count = text.utf8.count
        guard utf8Count > 0 else { return [] }
        let vec = engine.tokenize(text, Int32(utf8Count))
        let tokens = Array(vec)
        // llama.cpp overrides the file's flag for some models (Gemma 4), so check what it produced.
        guard let missingStartToken, let first = tokens.first, first != missingStartToken else { return tokens }
        return [missingStartToken] + tokens
    }

    private func setCompletionPrefix(_ bytes: [UInt8], sequenceID: Int32) {
        bytes.withUnsafeBufferPointer { buffer in
            engine.setCompletionPrefix(sequenceID, buffer.baseAddress, Int32(buffer.count))
        }
    }

    private static func extractPieceBytes(_ result: SampleResult) -> [UInt8] {
        guard let piece = result.piece, result.piece_length > 0 else { return [] }
        let buffer = UnsafeBufferPointer(
            start: UnsafeRawPointer(piece).assumingMemoryBound(to: UInt8.self),
            count: Int(result.piece_length)
        )
        return Array(buffer)
    }

    /// Fixed default sampler seed so suggestions are reproducible for the same context. The engine
    /// treats seed 0 as "reseed randomly per sequence", which made identical contexts produce
    /// different ghost text run to run; a stable nonzero seed removes that variance. Requests can
    /// still override via `LlamaGenerationOptions.seed` (used by tests and microbenches).
    private static let defaultSamplerSeed: UInt32 = 0x00C0_FFEE

    private static func samplingConfig(from options: LlamaGenerationOptions) -> SamplingConfig {
        // Assign the fields after default construction so the app remains source-compatible while
        // CotabbyInference removes native configuration fields that Swift never consumed. C++
        // aggregate memberwise initializers otherwise require every imported field at the call site.
        var config = SamplingConfig()
        config.temperature = Float(options.temperature)
        config.top_k = Int32(options.topK)
        config.top_p = Float(options.topP)
        config.min_p = Float(options.minP)
        config.repetition_penalty = Float(options.repetitionPenalty)
        config.seed = options.seed ?? Self.defaultSamplerSeed
        config.single_line = options.singleLine
        return config
    }

    private static func reusableTokenCount(commonTokenPrefix: Int, newPromptTokenCount: Int) -> Int {
        guard newPromptTokenCount > 1 else { return 0 }
        return min(commonTokenPrefix, newPromptTokenCount - 1)
    }

    private static func commonPrefixCount<Element: Equatable>(_ lhs: [Element], _ rhs: [Element]) -> Int {
        var index = 0
        let limit = min(lhs.count, rhs.count)
        while index < limit, lhs[index] == rhs[index] {
            index += 1
        }
        return index
    }

    /// The settings baked into the native sampler chain. A change swaps the chain in place
    /// (`adoptSamplingIfNeeded`); it never invalidates the KV prefix. The output-token budget is
    /// deliberately absent: the Swift decode loop enforces it, so performance tuning that moves the
    /// budget between requests must not look like a different sampler.
    private struct SamplingFingerprint: Equatable {
        let temperature: Double
        let topK: Int
        let topP: Double
        let minP: Double
        let repetitionPenalty: Double
        let seed: UInt32?
        let singleLine: Bool

        init(options: LlamaGenerationOptions) {
            temperature = options.temperature
            topK = options.topK
            topP = options.topP
            minP = options.minP
            repetitionPenalty = options.repetitionPenalty
            seed = options.seed
            singleLine = options.singleLine
        }
    }
}
