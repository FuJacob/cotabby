import Foundation
import Logging

/// File overview:
/// Debounce, generation, stale-result handling, and visual-context-triggered rescheduling.
/// This is the async half of the coordinator's state machine.
extension SuggestionCoordinator {
    // MARK: - Prediction Pipeline

    /// How recent a focus capture must be for the pipeline to trust it instead of paying another
    /// synchronous AX walk. Chosen to cover the debounce window plus scheduling jitter: a capture
    /// younger than this was taken after the keystroke that scheduled the current work, so a fresh
    /// read cannot observe a different editing context without the downstream generation guards
    /// also tripping.
    static let freshSnapshotReuseWindowMilliseconds = 30

    func schedulePrediction(consumedDelayMilliseconds: Int = 0) {
        if usePreparedContinuationIfPossible() { return }
        cancelPreparedContinuation()
        clearTypingPrediction()
        // Any normal reschedule supersedes an outstanding speculative bet (its work id retires the
        // in-flight task; this retires the signature exemption so a late result cannot sneak in).
        speculativeBet.clear()
        if let disabledReason = currentDisabledReason(focusSnapshot: focusModel.snapshot) {
            disablePredictions(reason: disabledReason)
            return
        }

        // The debounce window adapts to how quickly the engine produces text: none when a warm
        // request shows its first text fast, calmer when the model is slow (fewer doomed
        // generations to cancel). The configured value is the fallback until a latency exists.
        let debounceMilliseconds = DebouncePolicy.milliseconds(
            lastGenerationLatencyMilliseconds:
                engineLatency.lastCompletionMilliseconds[settingsSnapshot.selectedEngine],
            lastFirstTextLatencyMilliseconds:
                engineLatency.typicalFirstTextMilliseconds(engine: settingsSnapshot.selectedEngine),
            fallback: settingsSnapshot.debounceMilliseconds,
            engine: settingsSnapshot.selectedEngine
        )
        // The debounce clock starts at the keystroke, not here. The host-publish poll has already
        // consumed real wall time waiting for the host to publish the keystroke to AX, and that
        // wait collapses bursts just as well as sleeping does. Stacking the full debounce on top
        // of the publish wait was pure added latency, so only the unconsumed remainder is slept.
        let remainingDelay = max(0, debounceMilliseconds - consumedDelayMilliseconds)

        // Task cancellation in Swift is cooperative, so we also use an explicit work id.
        // That gives us strict "latest request wins" semantics even if an old task wakes up late.
        let workID = workController.replaceDebouncedWork(
            delayMilliseconds: remainingDelay
        ) { [weak self] workID in
            await self?.generateFromCurrentFocus(workID: workID)
        }

        state = .debouncing
        logStage(
            "debouncing",
            workID: workID,
            message: "Debouncing (\(debounceMilliseconds)ms window, \(remainingDelay)ms remaining) before generating."
        )
    }

    /// Refreshes focus after debounce, materializes a stable context, and starts generation.
    func generateFromCurrentFocus(workID: UInt64) async {
        guard workController.isCurrent(workID) else {
            return
        }

        await awaitCachedGenerationContextResetIfNeeded()
        guard workController.isCurrent(workID) else {
            return
        }

        // We intentionally re-read the latest focus snapshot here instead of trusting the earlier
        // key event, because the user may have switched apps or fields during the debounce window.
        // The host-publish poll usually captured one milliseconds ago, though, so a fresh-enough
        // capture is reused instead of paying another synchronous AX walk back to back.
        focusModel.refreshIfStale(maxAgeMilliseconds: Self.freshSnapshotReuseWindowMilliseconds)
        // Refresh may synchronously publish navigation and cancel this work.
        guard workController.isCurrent(workID) else { return }
        let snapshot = focusModel.snapshot

        if let disabledReason = currentDisabledReason(focusSnapshot: snapshot) {
            disablePredictions(reason: disabledReason)
            return
        }

        guard let rawContext = snapshot.context else {
            disablePredictions(reason: snapshot.capability.summary)
            return
        }

        guard passesPreGenerationGates(rawContext: rawContext, snapshot: snapshot) else {
            return
        }

        // Typo gate: only a delimiter commits a word for NSSpellChecker. A pause inside a
        // word always reaches normal completion with the writer's letters intact. A committed typo
        // either suppresses the continuation (so completions never
        // pile onto a broken word), presents a green correction, or automatically fixes a completed
        // word after Space. Native correction is instant and needs no model generation, so it is
        // handled synchronously and returns before any request runs.
        if handleTypoGate(rawContext: rawContext, workID: workID) {
            return
        }

        let context = interactionState.materializeContext(from: rawContext)
        // Validate age before restoring prediction memory too. Expiry may synchronously cancel
        // work conditioned on the old excerpt; retry once with the now-cleared visual context.
        let visualContextSummary = screenExcerpt(for: context)
        guard workController.isCurrent(workID) else {
            schedulePrediction()
            return
        }
        // A cached suggestion consistent with the live text re-shows instantly: no debounce paid,
        // no model run. Covers backspace rollback, type-through re-entry, and field return.
        if restoreSuggestionFromAnchorCache(context: context, workID: workID) {
            return
        }
        let requestBuildResult = buildRequest(
            for: context, rawContext: rawContext, visualContextSummary: visualContextSummary
        )
        let request = requestBuildResult.request
        noteInFlightRequest(request, context: context)

        state = .generating
        // The model needs tens to hundreds of milliseconds; the overlay uses that time to measure
        // the host's baseline so the ghost lands right the first time.
        overlayController.prepareInlinePresentation(for: context)
        logStage(
            "generating",
            workID: workID,
            generation: context.generation,
            message: "Requesting a completion for \(context.elementIdentifier).",
            prompt: requestBuildResult.promptPreview
        )

        dispatchGeneration(request: request, workID: workID)
    }

    /// The gates that run before any request is built: the host's own marked text (an inline
    /// prediction or IME composition) holds everything, and a field with no typed text, a caret
    /// inside a token, or an unfinished word under the boundary preference gets no request. Returns
    /// false when it handled the cycle.
    private func passesPreGenerationGates(rawContext: FocusedInputSnapshot, snapshot: FocusSnapshot) -> Bool {
        // No generation while the host shows its own inline prediction or composes text.
        if rawContext.hasHostMarkedText {
            holdForHostMarkedText()
            return false
        }
        guard SuggestionRequestFactory.shouldGenerateSuggestion(
            for: rawContext.precedingText,
            trailingText: rawContext.trailingText,
            suggestWithinWords: settingsSnapshot.suggestWithinWords
        ) else {
            // A visual-context refresh may ask for new work while a valid tail is visible.
            // The boundary preference quiets new suggestions without interrupting type-through.
            if interactionState.activeSession != nil {
                reconcileActiveSession(with: snapshot)
            } else {
                let isEmpty = rawContext.precedingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                retireSuggestion(reason: isEmpty
                    ? "Overlay hidden because the field has no typed text yet."
                    : "Overlay hidden while waiting for a word boundary or because the caret is inside a word.")
            }
            return false
        }
        return true
    }

    /// Re-shows the freshest cached suggestion consistent with the live text, if any survives the
    /// same display guards a fresh generation passes. Returns true when a suggestion was restored
    /// (the caller skips generation entirely). The win is exactly the common editing moments:
    /// deleting a typo, retyping suggested words after an invalidation, returning to a field.
    private func restoreSuggestionFromAnchorCache(context: FocusedInputContext, workID: UInt64) -> Bool {
        dropCachedSuggestionsIfKeyboardLanguageChanged()
        guard !userDefaults.bool(forKey: Self.anchorReuseDisabledDefaultsKey) else { return false }
        guard context.selection.length == 0, !context.isSecure else { return false }
        guard let remainder = suggestionAnchorCache.remainder(
            identityKey: context.suggestionSessionIdentityKey,
            precedingText: context.precedingText
        ), !remainder.isEmpty else { return false }

        // Same display guards `apply` enforces on a fresh result. The remainder is a suffix of a
        // suggestion that already passed the normalizer and seam guard for this exact text path,
        // so only the guards that depend on CURRENT field state need re-checking.
        if TrailingDuplicationFilter.duplicatesTrailingText(remainder, trailingText: context.trailingText) {
            return false
        }
        if let pendingAcceptedTail = lastAcceptedTail,
           SuggestionSessionReconciler.isStaleAcceptanceEcho(
               resultText: remainder,
               acceptedChunk: pendingAcceptedTail.text,
               currentPrecedingText: context.precedingText,
               acceptedPrecedingText: pendingAcceptedTail.precedingText
           ) {
            return false
        }

        // The cache retains the complete prediction, including hidden following words. Recheck
        // the visible boundary at this caret so restoring an unknown ending cannot expose its
        // buffered phrase early, then preserve that phrase behind the same acceptance boundary.
        guard case let .show(visibleText, wordEndingOnly) = completionPresentation(text: remainder, context: context, isFinal: true),
              !wasDismissed(visibleText, context: context), presentationDelay(context: context) == 0 else { return false }
        let text = remainder
        lastAcceptedTail = nil
        latestGenerationNumber = context.generation
        let session = startCompletionSession(prediction: text, visibleText: visibleText,
            context: context, latency: 0, isFinal: true, wordEndingOnly: wordEndingOnly)
        state = .ready
        presentSessionOverlay(session, context: context)
        logStage(
            "anchor-restore",
            workID: workID,
            generation: context.generation,
            message: "Re-showed a cached suggestion without regenerating.",
            normalizedOutput: text
        )
        if let rawContext = focusModel.snapshot.context {
            prepareContinuation(after: session, rawContext: rawContext)
        }
        return true
    }

    /// Starts the next generation immediately after a final-chunk accept, against the snapshot
    /// the host is expected to publish, instead of idling through the publish poll first. The
    /// poll keeps running as the validator: a matching publish lets this result through
    /// (`speculativeBet` in `apply`), a mismatch schedules a normal regeneration
    /// whose newer work id retires this one automatically.
    func dispatchSpeculativePostAcceptanceGeneration(
        rawContext: FocusedInputSnapshot,
        insertionChunk: String
    ) {
        guard !userDefaults.bool(forKey: Self.speculativePrefetchDisabledDefaultsKey) else { return }
        guard !insertionChunk.isEmpty else { return }

        dispatchSpeculativeGeneration(
            optimistic: SpeculativeAcceptanceContext.optimisticSnapshot(after: rawContext, inserting: insertionChunk),
            message: "Started the post-acceptance generation against the expected post-insert text."
        )
    }

    /// Starts generating for a plain typed character at keystroke time, against the text the host
    /// is about to publish, instead of after the host-publish poll sees it (10-50 ms in native
    /// hosts, longer in Chromium). The poll that follows validates exactly as it does for
    /// post-acceptance speculation: a matching publish keeps this request, anything else (smart
    /// quotes, dead keys, IME, auto-pairing, a key the host had not yet applied to the snapshot)
    /// schedules the ordinary request and retires this one. Results and streamed partials are only
    /// shown once the live text matches, so a wrong bet costs one discarded generation, never a
    /// ghost at the wrong caret.
    ///
    /// Endpoint requests keep their debounced path: speculative traffic must not multiply requests
    /// to a configured server.
    ///
    /// `knownPrecedingText` is the text before the caret as Cotabby already knows it when the
    /// captured snapshot lags: typing through a visible suggestion advances the session without a
    /// new AX capture, so the snapshot can still miss those letters. It is used only when it
    /// extends the snapshot's own text.
    func dispatchSpeculativeTypingGeneration(
        rawContext: FocusedInputSnapshot, typed characters: String, knownPrecedingText: String? = nil
    ) {
        guard settingsSnapshot.selectedEngine != .openAICompatible,
              !userDefaults.bool(forKey: Self.speculativePrefetchDisabledDefaultsKey),
              characters.count == 1, let typed = characters.first, !typed.isNewline,
              rawContext.selection.length == 0, !rawContext.isSecure else { return }
        let base = knownPrecedingText.flatMap { $0.hasPrefix(rawContext.precedingText) ? $0 : nil }
            ?? rawContext.precedingText
        dispatchSpeculativeGeneration(
            optimistic: SpeculativeAcceptanceContext.optimisticSnapshot(after: rawContext, precedingText: base + characters),
            message: "Started generating against the typed character before the host published it."
        )
    }

    /// Shared body of the speculative paths: gate, build the request for `optimistic`, and run it
    /// with no debounce while `speculativeBet` lets the publish poll validate it.
    private func dispatchSpeculativeGeneration(optimistic: FocusedInputSnapshot, message: String) {
        // Same pre-generation gates the ordinary cycle applies, minus their UI side effects: a
        // speculative request must not spend a decode on text the normal path would refuse (too
        // little text) or suppress (typo gate). The post-publish regeneration still runs the full
        // gate with its correction semantics; declining here only skips the speculation.
        guard SuggestionRequestFactory.shouldGenerateSuggestion(
            for: optimistic.precedingText, trailingText: optimistic.trailingText,
            suggestWithinWords: settingsSnapshot.suggestWithinWords
        ) else {
            return
        }
        if settingsSnapshot.suppressCompletionsOnTypo,
           let trailingWord = CaretWordContext.committedWord(in: optimistic.precedingText)?.word,
           spellChecker.isTypo(trailingWord) {
            return
        }

        let context = interactionState.materializeContext(from: optimistic)
        speculativeBet.place(expecting: context)

        let requestBuildResult = buildRequest(
            for: context, rawContext: optimistic, visualContextSummary: screenExcerpt(for: context)
        )
        let request = requestBuildResult.request
        noteInFlightRequest(request, context: context)

        let workID = workController.replaceDebouncedWork(delayMilliseconds: 0) { [weak self] workID in
            guard let self else { return }
            self.dispatchGeneration(request: request, workID: workID)
        }
        state = .generating
        logStage(
            "speculative-generating",
            workID: workID,
            generation: context.generation,
            message: message,
            prompt: requestBuildResult.promptPreview
        )
    }

    /// Longest remaining ghost text that still counts as "about to run out", in characters.
    /// A short word plus its space: past this the user has enough ahead of them that the
    /// continuation can wait for the ordinary cycle.
    static let continuationPrefetchRemainingCharacters = 9

    /// Generates the suggestion that comes AFTER the visible one and files it in the anchor cache,
    /// so typing through the last word lands on a ready suggestion instead of a blank gap.
    ///
    /// Why the cache rather than the session: the result arrives while the user is still typing
    /// through the visible ghost, and anything that touched the session or the overlay then would
    /// either replace text the user is mid-way through or be dropped as stale (which hides the
    /// ghost). Writing only to `suggestionAnchorCache` cannot disturb what is on screen; when the
    /// type-through exhausts the suggestion, the regeneration that follows finds this entry through
    /// `restoreSuggestionFromAnchorCache` and shows it with no model round-trip at all.
    ///
    /// This matters most at short word-count presets: a 2-4 word suggestion is typed through in a
    /// second or two, and the gap that followed it was most of the time the ghost was absent.
    ///
    /// Deliberately outside `workController`: this generation must not become "the current work",
    /// or it would retire the in-flight cycle and its own result would be judged as the visible
    /// suggestion. It is fire-and-forget, and a stale answer is simply a cache entry the live text
    /// never matches.
    func prefetchContinuation(after session: ActiveSuggestionSession, rawContext: FocusedInputSnapshot) {
        guard !userDefaults.bool(forKey: Self.continuationPrefetchDisabledDefaultsKey) else { return }
        guard !hasPrefetchedContinuation, !rawContext.isTerminalCaretLine, case .continuation = session.kind else { return }
        let remaining = session.remainingText
        guard !remaining.isEmpty, remaining.count <= Self.continuationPrefetchRemainingCharacters else { return }
        // The field once the ghost is typed through, from the session's own text: not the live
        // snapshot plus the remaining tail. The typed-through advance runs on the keystroke, before
        // the host publishes it, so the snapshot can still lack the characters just typed, and the
        // model was prompted with "The budget" + "is $100," read as "The budgetis $100," (and
        // "the pilot " + "s $250,00" as "pilot s", 2026-09-11).
        let optimistic = SpeculativeAcceptanceContext.optimisticSnapshot(
            after: rawContext, precedingText: session.precedingTextOnceTypedThrough
        )
        guard SuggestionRequestFactory.shouldGenerateSuggestion(
            for: optimistic.precedingText, trailingText: optimistic.trailingText
        ) else { return }
        hasPrefetchedContinuation = true

        let context = interactionState.materializeContext(from: optimistic)
        let identityKey = context.focusedInputIdentityKey
        let precedingText = context.precedingText
        let request = buildRequest(
            for: context, rawContext: optimistic, visualContextSummary: screenExcerpt(for: context)
        ).request
        let suggestionEngine = suggestionEngine
        Task { @MainActor [weak self] in
            let result = try? await suggestionEngine.generateSuggestion(for: request)
            guard let self, let result, !result.text.isEmpty else { return }
            // Space-corrected against the text this continuation will follow, so the cached entry
            // is already right when it is restored (see `GhostSpaceBoundary`).
            let text = GhostSpaceBoundary.liveAdjusted(
                result.text,
                precedingText: precedingText,
                requestPrecedingText: result.spacingIsExact ? request.context.precedingText : nil
            )
            self.suggestionAnchorCache.record(identityKey: identityKey, precedingText: precedingText, fullText: text)
            CotabbyLogger.suggestion.debug(
                "Prefetched the continuation of the visible suggestion",
                metadata: [
                    "stage": .string("continuation-prefetch"),
                    "request_id": .string(request.requestID),
                    "after": .string(String(remaining.suffix(12))),
                    "cached": .string(String(text.prefix(28)))
                ]
            )
        }
    }

    /// Runs the engine generation for `request` as the replaceable work for `workID`, applying the
    /// result (or failure) only while it is still the current work.
    private func dispatchGeneration(request: SuggestionRequest, workID: UInt64) {
        // A new generation starts a new stream. The state value deliberately preserves an already
        // scheduled drain callback while dropping the old request's partial and rendered text.
        suggestionStreamingState.beginGeneration()
        beginTypingPrediction(for: request)
        // Presentation remains opt-in, but on-device lookahead needs partials internally to know
        // whether a newly typed character still agrees with the request already being decoded.
        let shouldStreamPartials = settingsSnapshot.streamSuggestionsWhileGenerating
        let shouldCollectPartials = shouldStreamPartials || typingPrediction != nil
        workController.replaceGenerationWork(for: workID) { [weak self] in
            guard let self else {
                return
            }

            do {
                let onPartial: (@MainActor (SuggestionResult) -> Void)?
                if shouldCollectPartials {
                    onPartial = { [weak self] partial in
                        self?.receiveTypingPartial(partial, workID: workID, showPartials: shouldStreamPartials)
                    }
                } else {
                    onPartial = nil
                }
                let result = try await suggestionEngine.generateSuggestion(
                    for: request,
                    onPartial: onPartial
                )
                guard !Task.isCancelled, self.workController.isCurrent(workID) else {
                    return
                }

                await finishTypingPrediction(result, workID: workID)
            } catch SuggestionClientError.cancelled {
                if self.workController.isCurrent(workID) { self.clearTypingPrediction() }
                return
            } catch {
                guard self.workController.isCurrent(workID) else {
                    return
                }

                self.clearTypingPrediction()
                applyFailure(error.localizedDescription, workID: workID)
            }
        }
    }

    /// The screen excerpt a request for `context` may carry. Screen Recording is optional, so a
    /// revoked permission must withhold an excerpt captured while it was still granted.
    func screenExcerpt(for context: FocusedInputContext) -> String? {
        permissionManager.screenRecordingGranted ? visualContextCoordinator.excerpt(for: context) : nil
    }

    /// Builds the request for `context` from the context sources every request kind shares.
    /// Ordinary, speculative, and continuation requests all come through here so their prompts
    /// keep one head: the llama KV cache is only reusable across requests whose leading bytes
    /// match. The clipboard section is the pinned verdict, never a fresh relevance pass, for the
    /// same reason.
    func buildRequest(
        for context: FocusedInputContext,
        rawContext: FocusedInputSnapshot,
        visualContextSummary: String?
    ) -> SuggestionRequestBuildResult {
        SuggestionRequestFactory.buildRequest(
            context: context,
            settings: settingsSnapshot,
            configuration: configuration,
            clipboardContext: pinnedClipboardContext(rawContext: rawContext),
            visualContextSummary: visualContextSummary,
            historyExamples: historyExamples(for: context)
        )
    }

    /// Records `request` as the one in flight, so log lines join on its id and a result's leading
    /// space is read against the text the request was built from.
    private func noteInFlightRequest(_ request: SuggestionRequest, context: FocusedInputContext) {
        latestGenerationNumber = context.generation
        latestRequestID = request.requestID
        latestRequestPrecedingText = request.context.precedingText
    }

    /// Shows a session's visible tail at the caret of the context it was just validated against.
    private func presentSessionOverlay(
        _ session: ActiveSuggestionSession,
        context: FocusedInputContext,
        isCorrection: Bool = false
    ) {
        presentOverlay(
            text: session.remainingText,
            at: context.caretRect,
            context: context,
            isRightToLeft: TextDirectionDetector.isRightToLeft(context.precedingText),
            isCorrection: isCorrection
        )
    }

    /// Resolves the clipboard prompt section under the pinning policy documented on
    /// `clipboardPrefaceMemo`: an accepted (non-nil) verdict is reused for the rest of the field
    /// session so the prompt head stays stable and the engine's KV common prefix survives; a nil
    /// verdict re-evaluates per request because it adds nothing to the prompt and the clipboard
    /// may only become relevant once more text is typed. A new copy or a field switch always
    /// re-evaluates.
    func pinnedClipboardContext(rawContext: FocusedInputSnapshot) -> String? {
        guard settingsSnapshot.isClipboardContextEnabled else {
            return nil
        }

        let changeCount = clipboardContextProvider.currentChangeCount
        if let memo = clipboardPrefaceMemo,
           memo.focusSequence == rawContext.focusChangeSequence,
           memo.changeCount == changeCount,
           memo.value != nil {
            return memo.value
        }

        // Same bounded window the downstream distiller sees, so the relevance gate and the
        // per-line filter can't disagree about what "shares tokens with the prefix" means.
        let truncatedPrefix = SuggestionRequestFactory.truncatedPromptPrefix(
            from: rawContext.precedingText,
            configuration: configuration,
            engine: settingsSnapshot.selectedEngine
        )
        let value = clipboardRelevanceFilter.filter(
            clipboard: clipboardContextProvider.currentContext(),
            pasteboardChangeCount: changeCount,
            precedingText: truncatedPrefix
        )
        clipboardPrefaceMemo = ClipboardPrefaceMemo(
            focusSequence: rawContext.focusChangeSequence,
            changeCount: changeCount,
            value: value
        )
        return value
    }

    // MARK: - Streamed partial rendering

    /// Coalesces streamed partials to at most one render per runloop turn. Tokens arrive every
    /// 10-50ms from the engine, and rendering each one would stack session updates and overlay
    /// layout on the main actor; latest-wins coalescing bounds that work while the authoritative
    /// final result still arrives through `apply`.
    func queueStreamedPartial(_ partial: SuggestionResult, workID: UInt64) {
        guard workController.isCurrent(workID) else {
            return
        }
        guard suggestionStreamingState.enqueue(partial, workID: workID) else {
            return
        }
        DispatchQueue.main.async { [weak self] in
            self?.drainStreamedPartial()
        }
    }

    private func drainStreamedPartial() {
        guard let pending = suggestionStreamingState.drain() else {
            return
        }
        applyStreamedPartial(pending.result, workID: pending.workID)
    }

    /// Renders one streamed partial as a real, acceptable session.
    ///
    /// A real session rather than a cosmetic overlay because acceptance gates on the live session
    /// (never on `state`), so the user can Tab into a stream the moment the first words appear;
    /// accepting cancels the in-flight work (work id bump), freezing the suggestion at what was
    /// streamed. Matching typed input can instead keep that stream alive; its candidate rebases
    /// only after AX confirms the exact append. All other edits still retire the work ID.
    private func applyStreamedPartial(_ partial: SuggestionResult, workID: UInt64) {
        guard workController.isCurrent(workID), !suggestionStreamingState.isFinalized else {
            return
        }
        focusModel.refreshIfStale(maxAgeMilliseconds: Self.freshSnapshotReuseWindowMilliseconds)
        guard workController.isCurrent(workID) else { return }
        guard let rawContext = focusModel.snapshot.context else {
            return
        }

        let liveContext = interactionState.materializeContext(from: rawContext)
        guard let presentedPartial = rebasedStreamedPartial(partial, rawContext: rawContext, liveContext: liveContext) else { return }

        // A partial that attaches to a word the user has since ended with a space is stale, and the
        // leading space of the rest is decided against the live text (see `GhostSpaceBoundary`).
        guard !GhostSpaceBoundary.isStaleAfterTypedSpace(presentedPartial.text, precedingText: liveContext.precedingText) else { return }
        let spacedText = GhostSpaceBoundary.liveAdjusted(
            presentedPartial.text,
            precedingText: liveContext.precedingText,
            requestPrecedingText: presentedPartial.spacingIsExact ? latestRequestPrecedingText : nil
        )
        guard case let .show(text, wordOnly) = completionPresentation(text: spacedText, context: liveContext, isFinal: false),
              !wasDismissed(text, context: liveContext) else { return }
        let delay = presentationDelay(context: liveContext)
        if delay > 0 {
            cancelDelayedStreamPresentation()
            delayedStreamPresentation = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) } catch { return }
                self?.applyStreamedPartial(partial, workID: workID)
            }
            return
        }
        let buffered = bufferedCompletionText(spacedText, visibleText: text, context: liveContext, isFinal: false)
        let candidate = ActiveSuggestionSession(baseContext: liveContext, fullText: buffered,
            initialVisibleCharacterCount: wordOnly ? text.count : nil,
            showFollowingWords: settingsSnapshot.showFollowingWords, latency: partial.latency)
        let visible = candidate.remainingText
        let growsBuffer = interactionState.activeSession.map {
            $0.remainingText == visible && buffered.count > $0.fullText.count && buffered.hasPrefix($0.fullText)
        } ?? false
        guard suggestionStreamingState.canRender(visible) || growsBuffer else { return }
        let session = startCompletionSession(prediction: spacedText, visibleText: text, context: liveContext,
            latency: partial.latency, isFinal: false, wordEndingOnly: wordOnly)
        if growsBuffer { return }
        suggestionStreamingState.recordRendered(session.remainingText)
        presentSessionOverlay(session, context: liveContext)
    }

    /// A retained typing candidate may rebase the stream; ordinary streams must still match
    /// the live generation. Keeping this check together prevents either path bypassing freshness.
    private func rebasedStreamedPartial(
        _ partial: SuggestionResult,
        rawContext: FocusedInputSnapshot,
        liveContext: FocusedInputContext
    ) -> SuggestionResult? {
        if let candidate = typingPrediction {
            guard let rebased = candidate.rebased(partial, in: rawContext, generation: liveContext.generation) else {
                return nil
            }
            // Past typed letters, a partial faces the same new-offer checks as the final answer.
            // It is only skipped here; the final delivery decides whether to request again.
            if !candidate.typedText.isEmpty, restartReason(forRebased: rebased.text, raw: rawContext) != nil {
                return nil
            }
            return rebased
        }
        if liveContext.generation == partial.generation { return partial }
        // A speculative request was built against text the host had not published yet, so any
        // read of the pre-publish snapshot moves the live generation past the partial's. Like
        // `apply`, accept it by content instead: once the live field reads exactly what was
        // speculated, the partial is current; before that it stays hidden.
        if speculativeBet.coversStreamedPartial(generation: partial.generation, in: liveContext) {
            return SuggestionResult(
                generation: liveContext.generation,
                rawText: partial.rawText,
                text: partial.text,
                latency: partial.latency,
                suppressionReason: partial.suppressionReason,
                spacingIsExact: partial.spacingIsExact
            )
        }
        return nil
    }

    /// Runs the typo gate for the current word. Returns `true` when it handled the cycle by suppressing,
    /// offering, or applying a correction; `false` proceeds with a normal continuation.
    private func handleTypoGate(rawContext: FocusedInputSnapshot, workID: UInt64) -> Bool {
        switch TypoGate.resolve(
            precedingText: rawContext.precedingText,
            settings: TypoGate.Settings(
                suppressCompletionsOnTypo: settingsSnapshot.suppressCompletionsOnTypo,
                offerTypoCorrections: settingsSnapshot.offerTypoCorrections,
                automaticallyFixTypos: settingsSnapshot.automaticallyFixTypos,
                bundleIdentifier: rawContext.bundleIdentifier
            ),
            isTypo: { spellChecker.isTypo($0) },
            bestCorrection: {
                bestCorrection(
                    for: $0,
                    precedingText: rawContext.precedingText
                )
            }
        ) {
        case .proceed:
            return false
        case .suppress:
            retireSuggestion(reason: "Overlay hidden because the current word looks misspelled.")
            logStage(
                "typo-suppressed",
                workID: workID,
                message: "Skipped generation because the current word looks misspelled."
            )
            return true
        case let .offerCorrection(word, correctedWord):
            let context = interactionState.materializeContext(from: rawContext)
            guard !wasDismissed(correctedWord, context: context) else {
                retireSuggestion(reason: "Overlay hidden because this correction was explicitly dismissed.")
                return true
            }
            presentCorrection(
                typoWord: word,
                correctedWord: correctedWord,
                rawContext: rawContext,
                workID: workID
            )
            return true
        case let .applyCorrection(word, correctedWord):
            // The user undid this fix. Like a dismissed offer, the word stays and nothing is suggested
            // until the next one.
            guard !automaticCorrectionMemory.alreadyCorrected(
                precedingText: rawContext.precedingText, bundleIdentifier: rawContext.bundleIdentifier
            ) else {
                retireSuggestion(reason: "Overlay hidden because the user undid this automatic correction.")
                logStage(
                    "typo-auto-correction-undone",
                    workID: workID,
                    message: "Kept a word the user put back after an automatic correction."
                )
                return true
            }
            applyAutomaticCorrection(
                typoWord: word,
                correctedWord: correctedWord,
                rawContext: rawContext,
                workID: workID
            )
            return true
        }
    }

    /// Routes the typo to one enabled language-specific SymSpell index. The dictionaries remain
    /// separate because frequency counts from different corpora are not comparable. Ambiguous
    /// multilingual context, a cold index, or a missing SymSpell candidate all fall back to the
    /// user's automatic-language macOS spell checker.
    private func bestCorrection(for word: String, precedingText: String) -> String? {
        let enabledLanguages = SpellingDictionaryCatalog.languages(
            for: settingsSnapshot.enabledSpellingDictionaryCodes
        )
        guard let language = spellingLanguageResolver.resolve(
            precedingText: precedingText,
            currentWord: word,
            enabledLanguages: enabledLanguages,
            keyboardLanguage: keyboardLanguageForCorrection(precedingText: precedingText)
        ) else {
            return spellChecker.bestCorrection(for: word)
        }

        return symSpellCorrector.bestCorrection(for: word, language: language)
            ?? spellChecker.bestCorrection(for: word)
    }

    /// The layout may choose the dictionary for a correction the user is asked about, never for one
    /// Cotabby applies by itself. Many people type English on a French or German layout, so a layout
    /// guess can be wrong, and a wrong automatic fix rewrites a word nobody offered to change. There
    /// an undecided language goes to the macOS spell checker. Automatic fixing acts only on a word ended
    /// by Space: one ended by punctuation is still offered, so the layout may help with it.
    func keyboardLanguageForCorrection(precedingText: String) -> SpellingDictionaryLanguage? {
        let isAppliedWithoutAsking = settingsSnapshot.automaticallyFixTypos
            && TypoGate.endsWithAutomaticallyFixableWord(precedingText)
        return isAppliedWithoutAsking ? nil : keyboardLanguageProvider()
    }

    /// Collapses native typo detection and correction availability into the seam guard's single
    /// spelling contract. Keeping this adapter at the orchestration boundary lets the pure guard
    /// express its policy without knowing about `NSSpellChecker` or accepting contradictory hooks.
    func completionSpellingAssessment(
        for word: String
    ) -> CompletionSeamGuard.SpellingAssessment {
        guard spellChecker.isTypo(word) else {
            return .known
        }
        return spellChecker.bestCorrection(for: word) == nil
            ? .uncorrectableTypo
            : .correctableTypo
    }

    /// Replaces a completed typo after Space without creating a visible correction session.
    ///
    /// Automatic mutation is intentionally limited to a committed word boundary. The shared planner
    /// revalidates the exact trailing word and requires that Space to still be present, so a stale AX
    /// snapshot or a user who resumed typing cannot make Cotabby delete an unrelated suffix.
    private func applyAutomaticCorrection(
        typoWord: String,
        correctedWord: String,
        rawContext: FocusedInputSnapshot,
        workID: UInt64
    ) {
        let liveContext = interactionState.materializeContext(from: rawContext)
        latestGenerationNumber = liveContext.generation
        guard let replacement = TypoCorrectionReplacementPlanner.plan(
            precedingText: rawContext.precedingText,
            expectedTypo: typoWord,
            correctedWord: correctedWord,
            requiresTrailingSpace: true
        ) else {
            retireSuggestion(reason: "Overlay hidden because the automatic correction target changed.")
            logStage(
                "typo-auto-correction-stale",
                workID: workID,
                generation: liveContext.generation,
                message: "Skipped automatic correction because the completed word no longer matched."
            )
            return
        }

        guard suggestionInserter.replace(
            deletingUTF16Count: replacement.deletingUTF16Count,
            with: replacement.replacementText,
            in: InsertionTarget(snapshot: rawContext)
        ) else {
            let message = suggestionInserter.lastErrorMessage ?? "Automatic correction insertion failed."
            cancelPredictionWork()
            retireSuggestion(
                reason: "Overlay hidden because automatic correction insertion failed.", clearDiagnostics: true
            )
            logStage(
                "typo-auto-correction-failed",
                workID: workID,
                generation: liveContext.generation,
                message: message,
                normalizedOutput: correctedWord
            )
            return
        }

        automaticCorrectionMemory.recordCorrection(
            precedingText: rawContext.precedingText, bundleIdentifier: rawContext.bundleIdentifier
        )
        automaticCorrectionUndo.recordFix(
            of: typoWord, with: replacement, in: rawContext, at: ProcessInfo.processInfo.systemUptime
        )
        focusModel.invalidateTransientCaretCaches()
        cancelPredictionWork()
        retireSuggestion(reason: "Overlay hidden because Cotabby automatically fixed a typo.")
        logStage(
            "typo-auto-corrected",
            workID: workID,
            generation: liveContext.generation,
            message: "Automatically replaced the completed misspelled word after Space.",
            normalizedOutput: correctedWord
        )
        // Synthetic replacement is asynchronous from the host editor's perspective. Poll until AX
        // publishes the corrected text before asking for the next continuation.
        let correctedSession = ActiveSuggestionSession(baseContext: liveContext, fullText: correctedWord,
            latency: 0, kind: .correction(typoWord: typoWord))
        prepareContinuation(after: correctedSession, rawContext: rawContext)
        markPreparedContinuationCommitted(after: correctedSession)
        schedulePredictionAfterHostPublishDelay(requiresTextChange: true)
    }

    /// Presents a native spell-checker correction as a replace-the-word suggestion, with no model
    /// generation. The session carries `.correction(typoWord:)` so the acceptance
    /// path swaps the typo for the fix, and the overlay renders green so the user can tell at a
    /// glance that accepting replaces their last word rather than extending it.
    private func presentCorrection(
        typoWord: String,
        correctedWord: String,
        rawContext: FocusedInputSnapshot,
        workID: UInt64
    ) {
        let liveContext = interactionState.materializeContext(from: rawContext)
        latestGenerationNumber = liveContext.generation
        let session = interactionState.startSession(
            fullText: correctedWord,
            liveContext: liveContext,
            latency: 0,
            kind: .correction(typoWord: typoWord)
        )
        state = .ready
        presentSessionOverlay(session, context: liveContext, isCorrection: true)
        logStage(
            "typo-correction-ready",
            workID: workID,
            generation: liveContext.generation,
            message: "Offered a native spell-checker correction for the current word.",
            normalizedOutput: correctedWord
        )
        prepareContinuation(after: session, rawContext: rawContext)
    }

    /// Retires the cycle for a result with nothing to show, and keeps the quality ledger balanced
    /// for the one empty case no engine-side counter already attributed.
    private func discardEmptyResult(_ result: SuggestionResult, workID: UInt64) {
        retireSuggestion(reason: "Overlay hidden because the model returned an empty continuation.")
        // The router already counted engine-attributed suppressions (normalizer, confidence
        // floor); only the unattributed "model produced nothing" case needs a ledger entry.
        if result.suppressionReason == nil {
            qualityMetricsStore.recordSuppressed(reason: "emptyUnattributed")
        }
        logStage(
            "empty-result",
            workID: workID,
            generation: result.generation,
            message: "Model returned an empty or whitespace-only continuation after normalization.",
            rawOutput: result.rawText,
            normalizedOutput: result.text
        )
    }

    private static func seamSuppressionReason(for verdict: CompletionSeamGuard.Verdict) -> String {
        switch verdict {
        case .seamMisspelling:
            return "seamMisspelling"
        case .abandonedWord:
            return "abandonedWord"
        case .leadingWordMisspelling:
            return "leadingWordMisspelling"
        case .junkPunctuationRun:
            return "seamJunkPunctuationRun"
        case .allow:
            return "unknownSeamGuardSuppression"
        }
    }

    /// Promotes a generated result to `ready` only when it is still fresh for the current field.
    func apply(result: SuggestionResult, workID: UInt64) async {
        guard workController.isCurrent(workID) else {
            return
        }

        suggestionStreamingState.finishGeneration()
        cancelDelayedStreamPresentation()
        guard await waitForTypingPause(workID: workID) else { return }

        // Record every completed result, including output later suppressed by normalization or seam
        // checks. Those requests still consumed backend time and are exactly the evidence the next
        // debounce needs to avoid another burst of doomed HTTP work.
        engineLatency.recordCompletion(
            milliseconds: Int((result.latency * 1_000).rounded()), engine: settingsSnapshot.selectedEngine
        )

        // The free-running focus poll keeps capturing while the engine generates, so a fresh
        // capture often already exists here; only pay a synchronous AX walk when it does not.
        // Unrelated edits retire the work ID. Matching typing is rebased before reaching apply;
        // the generation guard below still catches changes after that validation.
        focusModel.refreshIfStale(maxAgeMilliseconds: Self.freshSnapshotReuseWindowMilliseconds)
        // Refresh may synchronously publish navigation and cancel this work.
        guard workController.isCurrent(workID) else { return }
        let snapshot = focusModel.snapshot

        if let disabledReason = currentDisabledReason(focusSnapshot: snapshot) {
            disablePredictions(reason: disabledReason)
            return
        }

        guard let rawContext = snapshot.context else {
            disablePredictions(reason: snapshot.capability.summary)
            return
        }

        let liveContext = interactionState.materializeContext(from: rawContext)

        // Consume the tail recorded by a final-chunk accept. It gets exactly one shot to be
        // recognized as a stale echo on the regeneration scheduled right after acceptance.
        let pendingAcceptedTail = lastAcceptedTail
        lastAcceptedTail = nil

        // Generation numbers are our stale-result guard. If the text changed while the model was
        // thinking, we drop the answer instead of showing a suggestion for old content. One
        // exception: a speculative post-acceptance generation was built against text the host had
        // not published yet, so its generation predates the live one by construction. When the
        // live content now matches the signature the speculation was built against, the bet paid
        // off and the result is exactly current.
        let isPaidOffSpeculation = speculativeBet.isPaidOff(by: liveContext)
        if isPaidOffSpeculation {
            speculativeBet.clear()
        } else if speculativeBet.park(result, workID: workID, live: liveContext) {
            // The speculative request itself, finished before the host published its keystroke:
            // the live text cannot match yet, so the result waits for the publish poll to replay.
            logStage(
                "speculation-parked",
                workID: workID,
                generation: result.generation,
                message: "Speculative result finished before the host published its text; holding it."
            )
            return
        }

        guard isPaidOffSpeculation || liveContext.generation == result.generation else {
            // Lifecycle discards are counted under their own reasons so `generated` always equals
            // `shown` plus the suppression histogram; without this, every drop here silently
            // inflated the generated count against the others.
            qualityMetricsStore.recordSuppressed(reason: "discardedStaleContext")
            logStage(
                "stale-drop",
                workID: workID,
                generation: result.generation,
                message: "Dropped stale result because live generation is \(liveContext.generation).",
                rawOutput: result.rawText,
                normalizedOutput: result.text
            )
            hideOverlay(reason: "Overlay hidden because a stale result was dropped.")
            return
        }

        guard liveContext.selection.length == 0 else {
            retireSuggestion(reason: "Overlay hidden because text is selected.", clearDiagnostics: true)
            qualityMetricsStore.recordSuppressed(reason: "discardedSelection")
            logStage(
                "selected-text",
                workID: workID,
                generation: result.generation,
                message: "Ignored the suggestion because the current field has selected text.",
                rawOutput: result.rawText,
                normalizedOutput: result.text
            )
            return
        }

        // A regeneration that only re-proposes the just-accepted tail while the field still shows the
        // pre-acceptance text means our insert has not published yet. Drop it so the next accept can't
        // re-insert the same word and spin the final-word loop.
        if let pendingAcceptedTail,
           SuggestionSessionReconciler.isStaleAcceptanceEcho(
               resultText: result.text,
               acceptedChunk: pendingAcceptedTail.text,
               currentPrecedingText: liveContext.precedingText,
               acceptedPrecedingText: pendingAcceptedTail.precedingText
           ) {
            retireSuggestion(
                reason: "Overlay hidden because the regeneration only echoed the just-accepted text before the host published it."
            )
            qualityMetricsStore.recordSuppressed(reason: "discardedAcceptEcho")
            logStage(
                "stale-accept-echo",
                workID: workID,
                generation: result.generation,
                message: "Dropped a regeneration that re-proposed the just-accepted tail before the host published the insert.",
                rawOutput: result.rawText,
                normalizedOutput: result.text
            )
            return
        }

        presentFreshResult(result, workID: workID, liveContext: liveContext, rawContext: rawContext)
    }

    /// Only a result that passed the focus, selection, and acceptance-echo guards reaches here.
    /// This stage chooses a safe visible completion and publishes its session and overlay together.
    private func presentFreshResult(
        _ result: SuggestionResult,
        workID: UInt64,
        liveContext: FocusedInputContext,
        rawContext: FocusedInputSnapshot
    ) {
        // A completion that attaches to a word the user has since ended with a space is stale
        // (see `GhostSpaceBoundary.isStaleAfterTypedSpace`).
        if GhostSpaceBoundary.isStaleAfterTypedSpace(result.text, precedingText: liveContext.precedingText) {
            retireSuggestion(reason: "Overlay hidden because the completion attached to a word the user had already ended.")
            qualityMetricsStore.recordSuppressed(reason: "punctuationAfterTypedSpace")
            logStage(
                "stale-punctuation",
                workID: workID,
                generation: result.generation,
                message: "Dropped a completion that opened with punctuation after the user typed a space.",
                rawOutput: result.rawText,
                normalizedOutput: result.text
            )
            return
        }
        // The leading space is decided here, against the text that is in the field now, not against
        // the snapshot the request was built from: the user keeps typing while the model runs, so a
        // space that arrived meanwhile would otherwise leave the ghost a space too far right (and
        // insert two), and a completion the model returned without one would glue to the last word.
        let spacedText = GhostSpaceBoundary.liveAdjusted(
            result.text,
            precedingText: liveContext.precedingText,
            requestPrecedingText: result.spacingIsExact ? latestRequestPrecedingText : nil
        )
        let decision = completionPresentation(text: spacedText, context: liveContext, isFinal: true)
        let visibleText: String
        let prediction: String
        let wordEndingOnly: Bool
        switch decision {
        case let .show(text, wordOnly):
            visibleText = text
            prediction = spacedText
            wordEndingOnly = wordOnly
        case .wait, .suppress:
            if let fallback = localWordCompletion(context: liveContext) {
                visibleText = fallback
                prediction = fallback
                wordEndingOnly = true
                logStage("word-completion-fallback", workID: workID, generation: result.generation,
                         message: "Offered a local exact-prefix word ending.", normalizedOutput: fallback)
            } else {
                if case let .suppress(verdict) = decision {
                    retireSuggestion(reason: "Overlay hidden because the completion failed the seam guard.")
                    qualityMetricsStore.recordSuppressed(reason: Self.seamSuppressionReason(for: verdict))
                    logStage("seam-suppressed", workID: workID, generation: result.generation,
                             message: "Suppressed completion at the caret seam: \(verdict).",
                             rawOutput: result.rawText, normalizedOutput: result.text)
                } else {
                    discardEmptyResult(result, workID: workID)
                }
                return
            }
        }
        guard !wasDismissed(visibleText, context: liveContext) else {
            retireSuggestion(reason: "Overlay hidden because this suggestion was explicitly dismissed.")
            qualityMetricsStore.recordSuppressed(reason: "explicitDismissal")
            return
        }

        latestGenerationNumber = liveContext.generation
        // One shown event per suggestion: this is the only place a fresh generation becomes
        // visible (re-presentations after partial accepts reuse the same session).
        qualityMetricsStore.recordShown(recoveringSuppression: result.suppressionReason)
        let session = startCompletionSession(prediction: prediction, visibleText: visibleText,
            context: liveContext, latency: result.latency, isFinal: true, wordEndingOnly: wordEndingOnly)
        dropCachedSuggestionsIfKeyboardLanguageChanged()
        suggestionAnchorCache.record(
            identityKey: liveContext.suggestionSessionIdentityKey,
            precedingText: liveContext.precedingText,
            fullText: session.fullText
        )
        hasPrefetchedContinuation = false
        state = .ready

        presentFreshSession(session, liveContext: liveContext)
        logStage(
            "ready",
            workID: workID,
            generation: result.generation,
            message: "Accepted a non-empty normalized suggestion.",
            rawOutput: result.rawText,
            normalizedOutput: visibleText
        )

        // A fresh suggestion ends any post-exhaustion Tab window. A Tab swallowed during that window
        // is dropped rather than accepting this continuation, which did not exist when it was pressed.
        prepareContinuation(after: session, rawContext: rawContext)
        endPostExhaustionWindowForFreshSuggestion()
    }

    /// Shows a fresh session's ghost. A host prediction that appeared while the model was thinking
    /// owns the spot right now; the session is then kept and shows itself once the host span clears.
    private func presentFreshSession(_ session: ActiveSuggestionSession, liveContext: FocusedInputContext) {
        if liveContext.hasHostMarkedText {
            holdForHostMarkedText()
        } else {
            presentSessionOverlay(session, context: liveContext)
        }
    }

    /// Converts a runtime or engine failure into visible coordinator state and clears stale UI.
    func applyFailure(_ message: String, workID: UInt64) {
        guard workController.isCurrent(workID) else {
            return
        }

        clearSuggestion()
        hideOverlay(reason: "Overlay hidden because generation failed.")
        state = .failed
        logStage("failed", workID: workID, generation: latestGenerationNumber, message: message)
    }

    // MARK: - Coordinator State Reset

    /// Recomputes whether prediction should be enabled based on current permissions and focus support.
    func reconcileWithCurrentEnvironment() {
        if let disabledReason = currentDisabledReason(focusSnapshot: focusModel.snapshot) {
            disablePredictions(reason: disabledReason)
        } else {
            state.reenable()
        }
    }

    /// Reconciles the active suggestion session with the latest live AX context.
    /// This is the heart of partial acceptance: a text change is not automatically "stale" anymore.
    /// It may instead mean "the user consumed the next expected part of the suggestion."
    func reconcileActiveSession(with snapshot: FocusSnapshot) {
        guard let activeSession = interactionState.activeSession else {
            if overlayState.isVisible {
                hideOverlay(reason: "Overlay hidden because no ready suggestion remains.")
            }
            return
        }

        // Corrections are accept-or-dismiss, never partially consumed: the corrected word is not a
        // continuation of the preceding text, so the normal reconciler would mis-advance it the
        // moment the user types a character that happens to match the fix. Keep the offer only while
        // the field is unchanged; any edit drops it and the next prediction re-evaluates the new word.
        if activeSession.kind.isCorrection {
            reconcileCorrectionSession(activeSession, with: snapshot)
            return
        }

        guard case .supported = snapshot.capability, let rawContext = snapshot.context else {
            // Browser-based editors can transiently report "no usable text field" for a single AX
            // poll right after we synthesize accepted text. During that narrow post-insertion sync
            // window, keep the active session alive and wait for the next settled snapshot.
            if interactionState.isAwaitingPostInsertionSync {
                return
            }
            invalidateActiveSuggestion(reason: snapshot.capability.summary)
            return
        }

        guard let reconciliation = interactionState.reconcileActiveSession(with: rawContext) else {
            invalidateActiveSuggestion(reason: "Overlay hidden because no ready suggestion remains.")
            return
        }

        switch reconciliation {
        case let .valid(liveContext, reconciledSession, advancement):
            applyValidReconciliation(
                liveContext: liveContext,
                reconciledSession: reconciledSession,
                advancement: advancement
            )

        case let .invalid(reason):
            logReconciliationMismatch(session: activeSession, rawContext: rawContext, reason: reason)
            invalidateActiveSuggestion(reason: reason)
        }
    }

    /// Debug-only evidence for a reconciliation that killed the session: the exact text on both
    /// sides of the comparison, escaped so invisible differences (non-breaking spaces, line breaks,
    /// zero-width characters) are readable in the log. Type-through bugs are invisible without it.
    private func logReconciliationMismatch(
        session: ActiveSuggestionSession,
        rawContext: FocusedInputSnapshot,
        reason: String
    ) {
        func escaped(_ text: Substring) -> String {
            text.unicodeScalars.map { scalar in
                scalar.isASCII && !CharacterSet.controlCharacters.contains(scalar)
                    ? String(scalar)
                    : "\\u{\(String(scalar.value, radix: 16))}"
            }.joined()
        }
        CotabbyLogger.suggestion.debug(
            "Reconciliation invalidated the session",
            metadata: [
                "stage": .string("reconcile-mismatch"),
                "reason": .string(reason),
                "base_preceding_tail": .string(escaped(session.baseContext.precedingText.suffix(24))),
                "live_preceding_tail": .string(escaped(rawContext.precedingText.suffix(24))),
                "base_trailing_head": .string(escaped(session.baseContext.trailingText.prefix(16))),
                "live_trailing_head": .string(escaped(rawContext.trailingText.prefix(16))),
                "base_preceding_count": .stringConvertible(session.baseContext.precedingText.count),
                "live_preceding_count": .stringConvertible(rawContext.precedingText.count),
                "full_text": .string(escaped(session.fullText.prefix(24))),
                "consumed": .stringConvertible(session.consumedCharacterCount),
                "selection": .string("\(rawContext.selection.location)+\(rawContext.selection.length)"),
                "awaiting_insert_sync": .stringConvertible(interactionState.isAwaitingPostInsertionSync)
            ]
        )
    }

    /// Applies a `.valid` reconciliation result: completes an exhausted session, or re-renders the
    /// remaining tail (subject to the stability gate).
    private func applyValidReconciliation(
        liveContext: FocusedInputContext,
        reconciledSession: ActiveSuggestionSession,
        advancement: SuggestionSessionAdvancement?
    ) {
        latestGenerationNumber = liveContext.generation

        if reconciledSession.isExhausted {
            markPreparedContinuationCommitted(after: reconciledSession)
            completeActiveSuggestion(
                reason: "Overlay hidden because the active suggestion was fully consumed.",
                stage: "session-exhausted",
                message: advancement == nil
                    ? "The active suggestion was fully consumed."
                    : "The live field state fully consumed the active suggestion."
            )
            return
        }

        state = .ready
        // Reconciliation runs both for legitimate context changes (window drag, field switch,
        // user typing through the tail) and for the +30ms post-insertion AX refresh that fires
        // after every Tab accept. In the post-insertion case the underlying state has not
        // meaningfully changed (the overlay already shows the right tail at the predicted
        // caret), but AX commonly returns a slightly different `caretRect` / `observedCharWidth`
        // than the predicted pair. Re-rendering against those drifted measurements is what
        // causes the visible one-frame "shift left and down then snap back" on accept. Hold the
        // existing geometry whenever the field, text, and on-screen field bounds have not
        // materially moved; the gate below still re-anchors on legitimate context changes.
        if SuggestionOverlayStabilityGate.shouldRePresent(
            currentOverlay: overlayState,
            newText: reconciledSession.remainingText,
            newCaretRect: liveContext.caretRect,
            newInputFrameRect: liveContext.inputFrameRect,
            newFocusChangeSequence: liveContext.focusChangeSequence,
            // While the host has not published our own synthetic insert, this snapshot's caret is
            // the pre-insertion one; re-anchoring to it is the left-then-right accept jitter.
            isAwaitingPostInsertionSync: interactionState.isAwaitingPostInsertionSync,
            millisecondsSinceLastAcceptance: lastAcceptanceAt.map {
                Int((ProcessInfo.processInfo.systemUptime - $0) * 1000)
            }
        ) {
            presentSessionOverlay(reconciledSession, context: liveContext)
        }
        if let advancement {
            logStage(
                "session-reconciled",
                workID: currentWorkID,
                generation: liveContext.generation,
                message: "The live field state consumed \(advancement.advancedBy) additional suggestion characters.",
                normalizedOutput: reconciledSession.remainingText
            )
        }
    }

    /// Keeps a native correction offer on screen only while the field is unchanged. A correction is
    /// a snapshot in time: the instant the user edits (or switches apps/fields), the offer is stale,
    /// so we drop it and let the next prediction re-run the typo gate against the new current word.
    /// We deliberately do not advance or re-anchor it, because a corrected word is not a continuation
    /// of the preceding text.
    private func reconcileCorrectionSession(_ session: ActiveSuggestionSession, with snapshot: FocusSnapshot) {
        guard case .supported = snapshot.capability, let rawContext = snapshot.context else {
            // Tolerate the transient post-insertion AX-sync gap the same way the continuation path
            // does, so a single empty poll right after our own edit does not flap the overlay.
            if interactionState.isAwaitingPostInsertionSync {
                return
            }
            invalidateActiveSuggestion(reason: snapshot.capability.summary)
            return
        }

        guard case let .correction(typoWord) = session.kind else {
            invalidateActiveSuggestion(reason: "Overlay hidden because the correction session was invalid.")
            return
        }

        // Keep the offer only while the same typo remains committed at the caret. The boundary
        // policy tolerates a space after punctuation; further typing, a second space, or deleting
        // the delimiter makes the old correction ineligible and lets the next cycle reassess it.
        let liveWord = CaretWordContext.committedWord(in: rawContext.precedingText)?.word
        if liveWord == typoWord, correctionSessionMatches(session, rawContext: rawContext) {
            return
        }
        invalidateActiveSuggestion(
            reason: "Overlay hidden because the field changed after a correction was offered."
        )
    }

    /// A replacement must refer to the exact offered edit. Matching spelling alone cannot authorize
    /// deleting text in another field of the same app or on the other side of a moved caret.
    func correctionSessionMatches(_ session: ActiveSuggestionSession, rawContext: FocusedInputSnapshot) -> Bool {
        // Chromium can recycle AX node identifiers while this same field remains focused.
        // The shared field rule tolerates that only with a stable web frame and focus sequence.
        SuggestionContinuationPlan.sameFocusedField(rawContext, context: session.baseContext)
            && rawContext.contentSignature == session.baseContext.contentSignature
            && rawContext.selection.length == 0 && !rawContext.isSecure
    }

    /// The single marshalling point for `SuggestionAvailabilityEvaluator.disabledReason`: every gate
    /// in the input and prediction paths shares the same settings, permission, and per-domain inputs,
    /// and varies only by which focus snapshot it is checking. Returns the user-facing disable reason,
    /// or nil when predictions are allowed for `focusSnapshot`.
    func currentDisabledReason(focusSnapshot: FocusSnapshot) -> String? {
        SuggestionAvailabilityEvaluator.disabledReason(
            globallyEnabled: settingsSnapshot.isGloballyEnabled,
            temporarilyPaused: settingsSnapshot.isTemporarilyPaused,
            isLowPowerModeActive: lowPowerModeProvider.isLowPowerModeEnabled,
            isLowPowerModeAutoDisableEnabled: settingsSnapshot.isLowPowerModeAutoDisableEnabled,
            disabledAppBundleIdentifiers: settingsSnapshot.disabledAppBundleIdentifiers,
            disabledDomains: PerDomainDisableSettings.disabledDomains(),
            suggestInIntegratedTerminals: settingsSnapshot.suggestInIntegratedTerminals,
            accessibilityGranted: permissionManager.accessibilityGranted,
            focusSnapshot: focusSnapshot
        )
    }

    /// Whether visual-context capture may run for `focusSnapshot` under the current settings and
    /// permissions; see `SuggestionAvailabilityEvaluator.shouldCaptureVisualContext`.
    func shouldCaptureVisualContext(for focusSnapshot: FocusSnapshot) -> Bool {
        SuggestionAvailabilityEvaluator.shouldCaptureVisualContext(
            globallyEnabled: settingsSnapshot.isGloballyEnabled,
            temporarilyPaused: settingsSnapshot.isTemporarilyPaused,
            isLowPowerModeActive: lowPowerModeProvider.isLowPowerModeEnabled,
            isLowPowerModeAutoDisableEnabled: settingsSnapshot.isLowPowerModeAutoDisableEnabled,
            disabledAppBundleIdentifiers: settingsSnapshot.disabledAppBundleIdentifiers,
            disabledDomains: PerDomainDisableSettings.disabledDomains(),
            suggestInIntegratedTerminals: settingsSnapshot.suggestInIntegratedTerminals,
            accessibilityGranted: permissionManager.accessibilityGranted,
            screenRecordingGranted: permissionManager.screenRecordingGranted,
            focusSnapshot: focusSnapshot,
            isFastModeEnabled: settingsSnapshot.isFastModeEnabled
        )
    }

    /// Starts the field's visual-context session when capture is allowed for `focusSnapshot`.
    func startVisualContextIfAllowed(for context: FocusedInputSnapshot, focusSnapshot: FocusSnapshot) {
        guard shouldCaptureVisualContext(for: focusSnapshot) else { return }
        visualContextCoordinator.startSessionIfNeeded(
            for: context, configuration: .forEngine(settingsSnapshot.selectedEngine)
        )
    }

    /// Whether disabling predictions for `reason` should keep `focusSnapshot`'s visual-context
    /// session; see `SuggestionAvailabilityEvaluator.shouldKeepVisualContextWhileDisabled`.
    func shouldKeepVisualContextWhileDisabled(reason: String, focusSnapshot: FocusSnapshot) -> Bool {
        SuggestionAvailabilityEvaluator.shouldKeepVisualContextWhileDisabled(
            disabledReason: reason,
            globallyEnabled: settingsSnapshot.isGloballyEnabled,
            temporarilyPaused: settingsSnapshot.isTemporarilyPaused,
            isLowPowerModeActive: lowPowerModeProvider.isLowPowerModeEnabled,
            isLowPowerModeAutoDisableEnabled: settingsSnapshot.isLowPowerModeAutoDisableEnabled,
            disabledAppBundleIdentifiers: settingsSnapshot.disabledAppBundleIdentifiers,
            disabledDomains: PerDomainDisableSettings.disabledDomains(),
            suggestInIntegratedTerminals: settingsSnapshot.suggestInIntegratedTerminals,
            accessibilityGranted: permissionManager.accessibilityGranted,
            screenRecordingGranted: permissionManager.screenRecordingGranted,
            focusSnapshot: focusSnapshot,
            isFastModeEnabled: settingsSnapshot.isFastModeEnabled
        )
    }

    /// Fully disables prediction, clears cached context, and updates UI messaging with the cause.
    ///
    /// The visual-context session is field-scoped and outlives individual prediction cycles, so a
    /// transient state of a field still in focus must not end it: that would cancel an in-progress
    /// OCR pipeline and force a redundant re-capture on the next keystroke. The focus-change path
    /// passes `preservingVisualContext` for exactly those states ("text is selected", a brief "no
    /// focused element" between field switches); every other caller decides by the current
    /// snapshot (see `shouldKeepVisualContextWhileDisabled`) so both agree on when it survives.
    ///
    /// `focusSnapshot` is the snapshot `reason` was read from, for callers handed one that may be
    /// newer than the focus model's.
    func disablePredictions(
        reason: String, preservingVisualContext: Bool = false, focusSnapshot: FocusSnapshot? = nil
    ) {
        suggestionPresentationTiming.clear()
        let keepsPrompt = SuggestionAvailabilityEvaluator.shouldKeepPromptWhileDisabled(
            disabledReason: reason,
            disabledDomains: PerDomainDisableSettings.disabledDomains(),
            focusSnapshot: focusSnapshot ?? focusModel.snapshot
        )
        // In a field that stays blocked (capability, per-app, per-domain), every keystroke routes
        // here. Once the pipeline is already torn down for this exact reason there is nothing
        // left to cancel or hide; re-running the teardown only spawns a redundant engine-reset
        // task and republishes identical UI state on each key.
        if isAlreadyDisabled(for: reason) {
            // The same words can describe another field: a button and a password box may both be
            // "Missing caret bounds.". A prompt kept for the first must still go for the second.
            if lastCacheResetKeptPrompt, !keepsPrompt {
                resetCachedGenerationContext()
            }
            return
        }

        CotabbyLogger.suggestion.debug("Predictions disabled: \(reason)")
        cancelPredictionWork()
        resetCachedGenerationContext(keepingPrompt: keepsPrompt)
        if !preservingVisualContext,
           !shouldKeepVisualContextWhileDisabled(reason: reason, focusSnapshot: focusModel.snapshot) {
            visualContextCoordinator.cancel()
        }
        interactionState.resetAll()
        clearSuggestion(clearDiagnostics: true)
        hideOverlay(reason: reason)
        state = .disabled(reason)
    }

    /// True when a previous teardown already disabled the pipeline for this exact reason and
    /// nothing visible or session-shaped has appeared since. The overlay and session checks are
    /// defensive: any path that shows ghost text or starts a session also moves `state` away from
    /// `.disabled`, but re-running the teardown is cheap insurance if that invariant ever slips.
    private func isAlreadyDisabled(for reason: String) -> Bool {
        state == .disabled(reason) && !overlayState.isVisible && interactionState.activeSession == nil
    }

    /// True when the no-session clear path still has anything to tear down. With no active
    /// session, most keystrokes arrive with the overlay already hidden and the pipeline settled.
    var hasSuggestionArtifactsToClear: Bool {
        overlayState.isVisible || interactionState.activeSession != nil || !state.isSettled
    }

    /// Ends the suggestion on screen and returns the pipeline to idle: drops the session, hides
    /// the ghost, and leaves in-flight work alone. Paths that must also retire the generation call
    /// `cancelPredictionWork()` first.
    func retireSuggestion(reason: String, clearDiagnostics: Bool = false, preservingContinuation: Bool = false) {
        clearSuggestion(clearDiagnostics: clearDiagnostics, preservingContinuation: preservingContinuation)
        hideOverlay(reason: reason)
        state = .idle
    }

    /// Clears the active suggestion and optionally preserves or drops diagnostic breadcrumbs.
    func clearSuggestion(clearDiagnostics: Bool = false, preservingContinuation: Bool = false) {
        hasPrefetchedContinuation = false
        if !preservingContinuation { cancelPreparedContinuation() }
        cancelDelayedStreamPresentation()
        // Drop any pending accepted-tail guard whenever the suggestion state is torn down (user
        // typed, focus changed, predictions disabled). The final-chunk accept re-sets it afterward.
        lastAcceptedTail = nil
        // Stream bookkeeping follows the session it was rendering for.
        suggestionStreamingState.clearSession()
        interactionState.clearSuggestion()

        if clearDiagnostics {
            latestGenerationNumber = nil
            // Clear so the next session's terminal logStage doesn't carry the previous
            // request_id forward. `+Acceptance.logStage` falls back to "req_none" on nil,
            // preserving the join-key contract documented on `latestRequestID`.
            latestRequestID = nil
        }
    }

    /// Cancels debounce/generation tasks and advances the work id so late completions are ignored.
    func cancelPredictionWork(preservingContinuation: Bool = false) {
        if !preservingContinuation { cancelPreparedContinuation() }
        clearTypingPrediction()
        cancelDelayedStreamPresentation()
        speculativeBet.clear()
        cancelHostPublishPoll()
        workController.cancelAll()
    }

    /// A partial held back for the typing-pause delay belongs to the caret it was measured at;
    /// anything that moves the caret or ends the stream must drop it before it can paint.
    func cancelDelayedStreamPresentation() {
        delayedStreamPresentation?.cancel()
        delayedStreamPresentation = nil
    }

    /// Drops the memory scoped to one field and its surroundings: suggestions cached for re-show
    /// and the pinned clipboard verdict. Both were judged against the context that just went away.
    func dropFieldScopedCaches() {
        suggestionAnchorCache = SuggestionAnchorCache()
        clipboardPrefaceMemo = nil
    }

    /// A word ending can come from the dictionary the keyboard layout picked, and the cache knows
    /// only the field and its text, so a layout switch empties it. Checked when the cache is used
    /// rather than when the layout changes: the next keystroke after a switch files the suggestion
    /// still on screen, which a reset at the moment of the switch would miss. With a single
    /// dictionary, or a layout whose dictionary is off, the layout decides nothing and nothing is lost.
    func dropCachedSuggestionsIfKeyboardLanguageChanged() {
        let enabled = SpellingDictionaryCatalog.languages(for: settingsSnapshot.enabledSpellingDictionaryCodes)
        let language = keyboardLanguageProvider().flatMap { enabled.count > 1 && enabled.contains($0) ? $0 : nil }
        guard language != anchorCacheKeyboardLanguage else { return }
        anchorCacheKeyboardLanguage = language
        suggestionAnchorCache = SuggestionAnchorCache()
    }

    /// Starts an ordered backend context reset without forcing synchronous input handlers to become
    /// async. `generateFromCurrentFocus` awaits this barrier before it builds the next request, so a
    /// reset caused by focus/settings changes cannot race with the following generation.
    ///
    /// `keepingPrompt` lets the engine hold on to the prompt it already decoded, for changes after
    /// which the same text may come back. A full reset still waiting to run is never downgraded.
    func resetCachedGenerationContext(keepingPrompt: Bool = false) {
        pendingCacheReset?.cancel()
        let suggestionEngine = suggestionEngine
        let dropsPrompt = pendingCacheResetDropsPrompt || !keepingPrompt
        pendingCacheResetDropsPrompt = dropsPrompt
        lastCacheResetKeptPrompt = !dropsPrompt
        pendingCacheReset = Task { @MainActor [weak self] in
            guard !Task.isCancelled else {
                return
            }

            self?.pendingCacheResetDropsPrompt = false
            if dropsPrompt {
                await suggestionEngine.resetCachedGenerationContext()
            } else {
                await suggestionEngine.leaveEditingContext()
            }
        }
    }

    func awaitCachedGenerationContextResetIfNeeded() async {
        guard let awaited = pendingCacheReset else {
            return
        }

        await awaited.value

        // A newer reset may have replaced the barrier while this one was awaited; only the reset
        // that was actually crossed may be retired.
        if pendingCacheReset == awaited {
            pendingCacheReset = nil
        }
    }

    // MARK: - Visual Context

    /// Reacts to a changed screen-context excerpt for `identity`: retires the visible tail and
    /// cached/async work, then regenerates against the new excerpt.
    ///
    /// A host may expose identical URL/title/geometry for two chats, so changed screen text is the
    /// navigation signal there; keeping an old tail stable would let it outlive arbitrarily many
    /// refreshes. Accepting words changes the screen too, though, so within the post-accept hold
    /// the retirement is deferred, not dropped: the excerpt is already stored and a later refresh
    /// of the same text would not fire again, so dropping it would lose a real navigation for good.
    /// The deferred call re-runs this method, which defers again while accepts keep landing and
    /// otherwise retires exactly as an undeferred change would. The identity guard turns a
    /// deferral that outlived its field into a no-op.
    func handleInjectedContextReady(_ identity: FocusedInputIdentity) {
        guard focusModel.snapshot.context?.identity == identity else { return }
        // A terminal screen field (HerdrM, Ghostty) redraws its status line and agent output every
        // few seconds, so its screen text changes without any navigation, and each pane is its own
        // field, so a switch already arrives as a focus change. The new text simply feeds the next
        // request; retiring the visible suggestion here hid it every 2-3 seconds.
        guard !TerminalAppDetector.isTerminalScreenField(bundleIdentifier: focusModel.snapshot.context?.bundleIdentifier)
        else { return }

        let remainingMilliseconds = SuggestionAvailabilityEvaluator.postAcceptanceHoldRemainingMilliseconds(
            lastAcceptanceUptime: lastAcceptanceAt,
            nowUptime: ProcessInfo.processInfo.systemUptime,
            holdMilliseconds: postAcceptHoldMilliseconds
        )
        deferredScreenContextRetirement?.cancel()
        deferredScreenContextRetirement = nil
        if remainingMilliseconds > 0 {
            logStage(
                "screen-context-held",
                workID: currentWorkID,
                generation: latestGenerationNumber,
                message: "Deferred a screen-context change for \(remainingMilliseconds)ms after an accept."
            )
            // `Task` inherits the coordinator's main actor; cancellation (a newer change, or stop)
            // wakes the sleep early, and the `isCancelled` check keeps that wake from acting.
            deferredScreenContextRetirement = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(remainingMilliseconds) * 1_000_000)
                guard !Task.isCancelled else { return }
                self?.handleInjectedContextReady(identity)
            }
            return
        }

        dropFieldScopedCaches()
        cancelPredictionWork()
        clearSuggestion()
        hideOverlay(reason: "Overlay hidden because screen context changed.")
        schedulePredictionForCurrentFocusIfPossible(matching: identity)
    }

    /// Resolves a deferred screen-context change without predicting. The deferral exists to retire
    /// the tail the user was accepting, so anything that ends or completes that tail settles it:
    /// invalidation (a caret move, dismissal, mismatched typing, shortcut), typing through it,
    /// input with no session, the emoji picker, and a settings change, model switch, or stop. Each
    /// of those already decides whether to predict, and a deferral waking later would either show
    /// a suggestion nobody typed for or cancel the newer request. Only a keystroke that matches,
    /// and so keeps the tail alive, leaves it pending. The caches the change would have retired
    /// are still dropped, so a navigation it stood for cannot resurface through a rollback or a
    /// pinned preface.
    func settleDeferredScreenContextChange() {
        guard let deferred = deferredScreenContextRetirement else { return }
        deferred.cancel()
        deferredScreenContextRetirement = nil
        dropFieldScopedCaches()
    }

    /// Once screenshot context becomes ready, regenerate only if the user is still in the same
    /// field and there is enough typed text for a real inline completion request.
    func schedulePredictionForCurrentFocusIfPossible(matching identity: FocusedInputIdentity) {
        focusModel.refreshNow()
        let snapshot = focusModel.snapshot

        guard SuggestionAvailabilityEvaluator.shouldSchedulePredictionWhenVisualContextBecomesReady(
            focusSnapshot: snapshot,
            matching: identity
        ) else {
            return
        }

        schedulePrediction()
    }
}
