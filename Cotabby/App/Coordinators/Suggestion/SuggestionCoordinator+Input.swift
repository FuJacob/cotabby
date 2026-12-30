import CoreGraphics
import Foundation
import Logging

/// File overview:
/// Focus, permission, and keyboard-event entry points for `SuggestionCoordinator`.
/// This file answers: "what should happen when the environment changes or the user types?"
extension SuggestionCoordinator {
    /// Virtual key code of Tab (`kVK_Tab`).
    static let tabKeyCode: CGKeyCode = 48

    // MARK: - Environment and Input Handling

    func handlePermissionChange() {
        CotabbyLogger.suggestion.debug("Permission state changed, reconciling")
        reconcileWithCurrentEnvironment()

        // Screen Recording is optional, so revoking it no longer trips `disabledReason` and the
        // `disablePredictions` teardown that used to cancel the session. Cancel it here instead so a
        // cached excerpt can't keep feeding screenshot-derived text into prompts after the user turns
        // the permission off. Granting it falls through to the schedule path below, which restarts
        // capture via `handleSupportedSnapshot`.
        if !permissionManager.screenRecordingGranted {
            visualContextCoordinator.cancel()
        }

        if currentDisabledReason(focusSnapshot: focusModel.snapshot) == nil {
            handleSupportedSnapshot(focusModel.snapshot)
        }
    }

    /// Re-evaluates the pipeline immediately instead of waiting for another input or focus event.
    func handleLowPowerModeChange() {
        CotabbyLogger.suggestion.debug("Low Power Mode state changed, reconciling")
        reconcileWithCurrentEnvironment()

        if currentDisabledReason(focusSnapshot: focusModel.snapshot) == nil {
            handleSupportedSnapshot(focusModel.snapshot)
        }
    }

    func handleFocusSnapshotChange(_ snapshot: FocusSnapshot) {
        switch capabilityFlickerGate.evaluate(snapshot) {
        case .apply:
            break
        case let .suppress(pendingBlockedReadCount: count):
            // Single-poll AX flicker on the same element (see FocusCapabilityFlickerGate). Drop the
            // event so the overlay does not bounce; log it so the suppression is observable.
            let suppressedDetail = snapshot.capability.summary
            CotabbyLogger.suggestion.trace(
                // swiftlint:disable:next line_length
                "Focus snapshot flicker suppressed: app=\(snapshot.applicationName) capability=\(snapshot.capability.shortLabel) detail=\(suppressedDetail) pendingBlockedReads=\(count)"
            )
            return
        }
        noteAutomaticCorrectionText(in: snapshot.context)

        let changedDetail = snapshot.capability.summary
        CotabbyLogger.suggestion.trace(
            "Focus snapshot changed: app=\(snapshot.applicationName) capability=\(snapshot.capability.shortLabel) detail=\(changedDetail)"
        )
        // Start capturing visual context for a newly focused input even when predictions are
        // temporarily disabled by transient field states (e.g., "text is selected"). Skip capture when
        // the subsystem is hard-disabled (globally off, per-app disabled, terminal apps, or missing
        // permissions) to avoid wasted compute, and in fields that are never captured (secure,
        // sign-in, Mail header, search; see `excludesFieldFromVisualContext`).
        if SuggestionAvailabilityEvaluator.excludesFieldFromVisualContext(snapshot) {
            // Drop the previous field's excerpt and any capture still pending or in flight now. The
            // disable below preserves visual context, and leaving it to the next refresh tick would
            // let a screenshot already scheduled for the old field be taken while the user types a
            // code or card number here. Repeating this on each snapshot change in the field is
            // cheap: the session is already gone, so it only republishes the idle state.
            visualContextCoordinator.cancel()
        } else if let context = snapshot.context {
            startVisualContextIfAllowed(for: context, focusSnapshot: snapshot)
        }

        if let disabledReason = currentDisabledReason(focusSnapshot: snapshot) {
            disablePredictions(reason: disabledReason, preservingVisualContext: true)
        } else {
            handleSupportedSnapshot(snapshot)
        }
    }

    func handleSupportedSnapshot(_ snapshot: FocusSnapshot) {
        guard let focusedContext = snapshot.context else {
            disablePredictions(reason: "No focused text input.")
            return
        }

        // The host is showing its own inline prediction or composing text: keep any live session,
        // but neither reconcile against, generate from, nor paint over the host-owned span.
        if updateHostMarkedTextHold(for: snapshot) {
            return
        }

        // After accepting a correction there may be no visible session, but its following words
        // can still be generating. Retire that work on focus changes too; active-tail reconciliation
        // cannot protect this interval because the source offer has already been consumed.
        if let prepared = preparedContinuation,
           !SuggestionContinuationPlan.sameFocusedField(focusedContext, prepared.plan.sourceSnapshot) {
            cancelPreparedContinuation()
        }

        // Start capturing visual context for newly focused input. Gated like the focus-change path
        // (and skipped in fast mode) so this entry point never kicks off screenshot/OCR work that the
        // earlier `shouldCaptureVisualContext` check already declined.
        startVisualContextIfAllowed(for: focusedContext, focusSnapshot: snapshot)

        state.reenable()

        if interactionState.hasFocusedElementChanged(comparedTo: focusedContext) {
            // Resume lookahead only when the writing itself continues (an identity fact such as a
            // title changed around the same text). Another field or conversation is passive focus.
            let shouldRestartTypingPrediction = typingPrediction.map { candidate in
                focusedContext.trailingText == candidate.context.trailingText
                    && [candidate.context.precedingText, candidate.context.precedingText + candidate.typedText]
                        .contains(focusedContext.precedingText)
            } ?? false
            cancelPredictionWork()
            resetCachedGenerationContext()
            dropFieldScopedCaches()
            retireSuggestion(reason: "Overlay hidden because the focused field changed.", clearDiagnostics: true)
            // Adopt the new field now. The comparison above reads the context the last generation
            // materialized, so without this every snapshot in the new process kept reading as a
            // field change and the cancel above killed each pending generation before it could
            // run (measured live: switching from Chrome to Obsidian left Cotabby silent until the
            // next app switch).
            _ = interactionState.materializeContext(from: focusedContext)
            // The user is now on a new editable surface and is likely to type soon. Prime the
            // selected engine in the background so weight loading and instruction tokenization
            // happen before the first real `respond` instead of inside its critical path. The
            // external endpoint also uses this hook to cold-load default local Ollama separately
            // from the aggressively cancellable autocomplete request.
            prewarmEngineForCurrentField(rawContext: focusedContext)
            // Preserve the existing typing-lookahead restart behavior without treating passive
            // focus as new typing (which could trigger automatic typo replacement in the host).
            // Other new fields resume on input or fresh visual context, after all old work is gone.
            if shouldRestartTypingPrediction {
                schedulePrediction()
            }
            return
        }

        // The terminal's caret was withdrawn: a key, a click, or output changed the line.
        if focusedContext.isTerminalCaretLine, focusedContext.precedingText.isEmpty {
            retireTerminalSuggestion(reason: "Overlay hidden because the terminal's cursor is not certain.")
            return
        }

        // Lookahead has stricter field identity than an already visible tail: an unrelated AX
        // edit or focus change must retire the request even before its first result arrives.
        if let candidate = typingPrediction, !candidate.accepts(focusedContext) {
            restartTypingPrediction(reason: "Focus or surrounding text invalidated the typing prediction.")
            return
        }

        if interactionState.activeSession != nil {
            reconcileActiveSession(with: snapshot)
            return
        }

        if overlayState.isVisible {
            hideOverlay(reason: "Overlay hidden because no ready suggestion remains.")
        }
    }

    /// Starts a prediction for a terminal line that was just read. Elsewhere a key starts one; here the
    /// key only began the pause at whose end the line is known. That end can fall into an inline capture
    /// (`cd /usr/loc` opens the macro preview); `TerminalCursorTracker.announceCaretAgain` then calls this
    /// again once it closes.
    func handleTerminalCaretConfirmed() {
        let snapshot = focusModel.snapshot
        guard currentDisabledReason(focusSnapshot: snapshot) == nil,
              let context = snapshot.context, context.isTerminalCaretLine, !context.precedingText.isEmpty,
              interactionState.activeSession == nil, !isInlineCaptureOpen()
        else { return }
        schedulePrediction()
    }

    /// Drops whatever was suggested or is being generated for a terminal line that no longer holds. A
    /// pipeline with nothing to drop is left alone, because hiding an overlay that is already hidden
    /// would end the short time after an accept in which a second Tab is kept from the shell.
    private func retireTerminalSuggestion(reason: String) {
        cancelPredictionWork()
        guard hasSuggestionArtifactsToClear else { return }
        retireSuggestion(reason: reason, clearDiagnostics: true)
    }

    /// Fire-and-forget warmup that builds a minimal request shape for the current focus and asks
    /// the routed engine to prime itself. Generation 0 is intentional — prewarm requests must not
    /// burn real generation numbers, because those drive the stale-result drop logic.
    private func prewarmEngineForCurrentField(rawContext: FocusedInputSnapshot) {
        let settings = settingsSnapshot
        let configuration = configuration
        let suggestionEngine = suggestionEngine
        Task { @MainActor [weak self] in
            // If the coordinator has been torn down (app shutdown), skip prewarm entirely.
            // Using `guard let self` instead of the optional chain prevents prewarm from
            // racing past a missed cache-reset barrier when self has gone away.
            guard let self else { return }
            // Honor the cache-reset barrier so prewarm always runs *after* the engine has dropped
            // the session that belongs to the previous editing context. Otherwise the reset can
            // null the freshly primed session out from under us.
            await self.awaitCachedGenerationContextResetIfNeeded()
            let prewarmContext = FocusedInputContext(snapshot: rawContext, generation: 0)
            // Build the prompt from the same context sources the first real request will read
            // (`SuggestionCoordinator.buildRequest`): the pinned clipboard and any ready screen
            // excerpt. The prefill is only worth its decode if the next request shares its bytes;
            // leaving these out made the first request diverge right after the surface line and
            // re-decode everything the prewarm had already paid for. The settings are the ones
            // captured when the field was focused, which is why this does not call that builder.
            let request = SuggestionRequestFactory.buildRequest(
                context: prewarmContext,
                settings: settings,
                configuration: configuration,
                clipboardContext: self.pinnedClipboardContext(rawContext: rawContext),
                visualContextSummary: self.screenExcerpt(for: prewarmContext),
                historyExamples: self.historyExamples(for: prewarmContext)
            ).request
            await suggestionEngine.prewarm(for: request)
        }
    }

    /// Debug timing follows input routing but owns no suggestion state transitions.
    private func recordInputPresentationTiming(_ event: CapturedInputEvent) {
        if CotabbyDebugOptions.isEnabled {
            if event.shouldSchedulePrediction || event.kind == .acceptance || event.kind == .fullAcceptance,
               let context = focusModel.snapshot.context {
                suggestionPresentationTiming.begin(
                    identity: context.identity,
                    kind: event.kind.rawValue,
                    at: ProcessInfo.processInfo.systemUptime
                )
            } else if event.shouldClearSuggestion || event.kind == .acceptance || event.kind == .fullAcceptance {
                suggestionPresentationTiming.clear()
            }
        }
    }

    func handleInputEvent(_ event: CapturedInputEvent) -> Bool {
        recordInputPresentationTiming(event)
        noteAutomaticCorrectionKey(event)
        // Give the emoji picker first look at every keystroke so it can drive its trigger state
        // machine. When a capture is involved, the picker owns the interaction: the suggestion
        // pipeline stands down and any lingering ghost text is cleared so it does not show behind the
        // panel. Consumption still happens through the active tap's `inlineCommandKeyDecider`.
        if inlineCommandObserver?(event) == true {
            suggestionPresentationTiming.clear()
            if overlayState.isVisible || interactionState.activeSession != nil || preparedContinuation != nil || typingPrediction != nil {
                cancelPredictionWork()
                clearSuggestion(clearDiagnostics: true)
                hideOverlay(reason: "Overlay hidden because the emoji picker is active.")
            }
            // The picker owns input now; a deferred screen-context change must not predict under it.
            settleDeferredScreenContextChange()
            return false
        }

        if let disabledReason = currentDisabledReason(focusSnapshot: focusModel.snapshot) {
            disablePredictions(reason: disabledReason)
            return false
        }

        // A Tab held during post-acceptance regeneration answers the text as it was when pressed.
        // Once the user edits, moves, or dismisses, it must not accept whatever appears next: with
        // no overlay to hide, the usual `.hidden` release never runs on these idle paths.
        if event.shouldClearSuggestion {
            releasePostExhaustionAcceptanceWindow()
        }

        recordTypingEvidence(event)

        if event.kind == .acceptance {
            let isPlainTab = event.keyCode == Self.tabKeyCode
                && ShortcutModifierMask(eventFlags: event.flags).isEmpty
            return acceptForWordAcceptKeyPress(isAutorepeat: event.isAutorepeat, isPlainTab: isPlainTab)
        }

        // Anything between two Accept Word presses (typing, navigation, the full-accept key) means
        // they are not one double tap, even if both land inside the timing window. Modifier-only
        // presses never get here: the observer tap listens for key-downs, not `flagsChanged`.
        doubleTapAcceptanceState.reset()

        if event.kind == .fullAcceptance {
            return acceptEntireSuggestion()
        }

        // A terminal's line is known only after a pause (see `TerminalCursorTracker`). Until it has
        // been read again a key ends the suggestion rather than advancing it, and nothing is predicted
        // from the key itself: the text it would extend may still be the line before it.
        if focusModel.snapshot.context?.isTerminalCaretLine == true {
            releasePostExhaustionAcceptanceWindow()
            settleDeferredScreenContextChange()
            retireTerminalSuggestion(reason: "Overlay hidden because the terminal's line is changing.")
            return false
        }

        if let activeSession = interactionState.activeSession {
            return handleInputEvent(event, with: activeSession)
        }

        if event.kind == .textMutation, event.shouldSchedulePrediction,
           retainTypingPrediction(typing: event.characters) {
            return false
        }

        schedulePredictionForInputWithoutSession(event)
        return false
    }

    /// What later decisions learn from a key: how fast the user types in this field, and which
    /// completion they dismissed at which text.
    private func recordTypingEvidence(_ event: CapturedInputEvent) {
        if event.kind == .textMutation, let raw = focusModel.snapshot.context {
            let context = interactionState.materializeContext(from: raw)
            typingCadence.record(identityKey: context.focusedInputIdentityKey, characters: event.characters,
                                 at: ProcessInfo.processInfo.systemUptime)
        }
        if event.kind == .dismissal, let session = interactionState.activeSession,
           let raw = focusModel.snapshot.context {
            let context = interactionState.materializeContext(from: raw)
            dismissalMemory.record(identityKey: context.suggestionSessionIdentityKey,
                                   precedingText: context.precedingText, trailingText: context.trailingText,
                                   completion: session.remainingText, at: ProcessInfo.processInfo.systemUptime)
        }
    }

    /// With no session left to reconcile, retire obsolete work and wait for the host's text
    /// publication before predicting. This preserves the event-tap versus AX timing boundary.
    private func schedulePredictionForInputWithoutSession(_ event: CapturedInputEvent) {
        if event.shouldClearSuggestion {
            // Always kill pending work: a stale host-publish chain or debounce from the previous
            // keystroke must not fire a prediction this event meant to cancel.
            cancelPredictionWork()
            // Nor may a deferred screen-context change: this input decides whether to predict.
            settleDeferredScreenContextChange()
            if hasSuggestionArtifactsToClear {
                clearSuggestion(clearDiagnostics: true)
                hideOverlay(reason: SuggestionSessionReconciler.overlayHideReason(for: event))
            }
            if !event.shouldSchedulePrediction {
                state = .idle
            }
        }

        if event.shouldSchedulePrediction {
            // Same Chromium AX-publish race as the with-session paths below: the CGEvent tap runs
            // *before* the host app processes the keystroke, so a synchronous `refreshNow()` here
            // reads pre-keystroke text and feeds it into generation. The result is a suggestion
            // that looks like the typed character was ignored — see
            // `schedulePredictionAfterHostPublishDelay` for the full rationale. A plain typed
            // character can still start generating now, against the text the host is about to
            // publish; the poll then validates that bet instead of gating the request.
            speculateOnTypedCharacter(event)
            schedulePredictionAfterHostPublishDelay()
        }
    }

    /// Starts the keystroke-time speculative generation for a plain typed character. The base is
    /// the last captured snapshot, extended by the letters a visible suggestion was typed through
    /// (`session`), which the snapshot may not include yet. When it still misses an unpublished key,
    /// the speculated text simply misses and the publish poll falls back to the ordinary request.
    private func speculateOnTypedCharacter(_ event: CapturedInputEvent, after session: ActiveSuggestionSession? = nil) {
        guard event.kind == .textMutation, let typed = Self.speculatedCharacters(for: event),
              let raw = focusModel.snapshot.context else { return }
        let typedThrough = session.flatMap { session -> String? in
            guard session.baseContext.elementIdentifier == raw.elementIdentifier else { return nil }
            return session.baseContext.precedingText + String(session.fullText.prefix(session.consumedCharacterCount))
        }
        dispatchSpeculativeTypingGeneration(rawContext: raw, typed: typed, knownPrecedingText: typedThrough)
    }

    /// The character the host will most likely insert for `event`, or nil when it cannot be told
    /// from the event alone. A key event's Unicode string does not always carry Shift (synthetic
    /// events report "s" for a shifted S), so a letter follows Shift XOR Caps Lock; uppercasing an
    /// already-capital letter changes nothing. A shifted symbol depends on the keyboard layout
    /// ("/" becomes "?" on US layouts), so it is left to the ordinary publish-gated request.
    static func speculatedCharacters(for event: CapturedInputEvent) -> String? {
        guard event.characters.count == 1, let character = event.characters.first else { return nil }
        let shift = event.flags.contains(.maskShift)
        guard character.isLetter else { return shift ? nil : event.characters }
        return shift != event.flags.contains(.maskAlphaShift) ? event.characters.uppercased() : event.characters
    }

    /// Schedules a fresh prediction once the host app has actually published the new
    /// contenteditable text to AX. The previous fix waited a fixed 150ms — see PR #376 — but the
    /// logs in #381 showed Chromium's publish lag can exceed that ceiling on a busy page, so the
    /// rescheduled generation still read pre-keystroke text and produced a suggestion that looked
    /// like Cotabby swallowed the character.
    ///
    /// We now snapshot the AX state at keystroke time (focused element identity, preceding text,
    /// selection) and poll `focusModel` until the snapshot actually moves on. The poll is capped
    /// at `HostPublishPollSchedule.waitCeilingMilliseconds` so a silent host can't hang the
    /// pipeline. Ordinary input can fall back to the latest snapshot; correction callers require
    /// changed text and abandon the refresh on timeout so stale AX cannot repeatedly correct the
    /// same word.
    /// `schedulePrediction()` internally `replaceDebouncedWork`s, so back-to-back keystrokes
    /// still collapse cleanly. Starting a poll retires the previous one, which adds the missing
    /// outer coalescing layer: only the newest keystroke's polling chain may keep reading AX.
    func schedulePredictionAfterHostPublishDelay(requiresTextChange: Bool = false) {
        cancelHostPublishPoll()
        let pollGeneration = hostPublishPollGeneration
        let baseline = HostPublishBaseline(
            snapshot: focusModel.snapshot.context, requiresTextChange: requiresTextChange
        )
        // Anchor for folding the publish wait into the debounce: `schedulePrediction` subtracts
        // the wall time already spent waiting for AX from the configured debounce, so the debounce
        // window starts at the keystroke instead of stacking on top of the publish delay. Measured
        // from real uptime rather than the scheduled poll intervals because each poll's AX capture
        // adds milliseconds the schedule does not account for.
        let keystrokeUptimeNanoseconds = DispatchTime.now().uptimeNanoseconds

        // The event tap fires before the host processes the key, so an immediate `refreshNow()`
        // almost always reads the pre-keystroke value while still paying the full AX cost. Start at
        // the first retry instead; this keeps fast native fields responsive and removes one
        // guaranteed-stale read from every keypress.
        let firstInterval = HostPublishPollSchedule.firstIntervalMilliseconds
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(firstInterval)) { [weak self] in
            self?.pollForHostPublish(
                baseline: baseline,
                keystrokeUptimeNanoseconds: keystrokeUptimeNanoseconds,
                pollGeneration: pollGeneration,
                elapsedMs: firstInterval
            )
        }
    }

    /// Records why a publish did not match the speculated text, without logging either text: the
    /// lengths, selections, and the first differing UTF-16 offset are enough to tell a lagging base
    /// snapshot from a host transformation (smart punctuation, auto-pairing, a shifted key).
    private func logSpeculationMiss(expected: FocusedInputContext, published: FocusedInputSnapshot) {
        let lhs = Array(expected.precedingText.utf16), rhs = Array(published.precedingText.utf16)
        let shared = zip(lhs, rhs).prefix { $0 == $1 }.count
        CotabbyLogger.suggestion.debug(
            "Speculation missed the published text",
            metadata: [
                "stage": .string("speculation-missed"),
                "same_session": .stringConvertible(expected.sessionIdentity == published.sessionIdentity),
                "expected_utf16": .stringConvertible(lhs.count),
                "published_utf16": .stringConvertible(rhs.count),
                "first_difference": .stringConvertible(shared),
                "expected_selection": .stringConvertible(expected.selection.location),
                "published_selection": .stringConvertible(published.selection.location),
                "trailing_matches": .stringConvertible(expected.trailingText == published.trailingText)
            ]
        )
    }

    /// Drives the snapshot-changed gate. Reads the live focus snapshot, fires `schedulePrediction`
    /// as soon as the host has moved past the baseline, and otherwise calls itself again on the
    /// `HostPublishPollSchedule` cadence until the ceiling is hit. `keystrokeUptimeNanoseconds` is
    /// the anchor for folding the wait into the debounce.
    private func pollForHostPublish(
        baseline: HostPublishBaseline,
        keystrokeUptimeNanoseconds: UInt64,
        pollGeneration: UInt64,
        elapsedMs: Int
    ) {
        guard pollGeneration == hostPublishPollGeneration else {
            return
        }

        focusModel.refreshNow()
        guard pollGeneration == hostPublishPollGeneration else {
            return
        }

        let currentContext = focusModel.snapshot.context

        if restoreAutomaticallyCorrectedWordIfReady() { return }
        if usePreparedContinuationIfPossible() { return }
        if keepTypingPredictionAfterHostPublish() { return }

        // Real user input cancels a prepared continuation before it starts another polling chain,
        // so a plan still awaiting its target here is the replacement's own publication. A fix being
        // taken back waits the same way, for the deleted space and then for the restored word.
        switch baseline.nextStep(
            after: currentContext,
            awaitingPreparedTarget: automaticCorrectionUndo.isWaitingForApp
                || preparedContinuation?.awaitsTarget(in: currentContext) ?? false,
            elapsedMilliseconds: elapsedMs
        ) {
        case .published:
            schedulePredictionForHostPublish(currentContext, keystrokeUptimeNanoseconds: keystrokeUptimeNanoseconds)

        case .generateAtCeiling:
            schedulePrediction(
                consumedDelayMilliseconds: Self.elapsedMilliseconds(since: keystrokeUptimeNanoseconds)
            )

        case .abandonAtCeiling:
            // Release the Tab window now so a later press reaches the host instead of being swallowed.
            releasePostExhaustionAcceptanceWindow()
            cancelPreparedContinuation()

        case let .pollAgain(interval):
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(interval)) { [weak self] in
                self?.pollForHostPublish(
                    baseline: baseline,
                    keystrokeUptimeNanoseconds: keystrokeUptimeNanoseconds,
                    pollGeneration: pollGeneration,
                    elapsedMs: elapsedMs + interval
                )
            }
        }
    }

    /// The publish arrived. When it matches the snapshot a speculative generation was built
    /// against, that generation is already in flight (or applied) for exactly this content:
    /// scheduling another would only retire it and pay the full round-trip the speculation existed
    /// to skip. Stand down and let it land; `apply` validates via the same signature. Any
    /// divergence falls through to the normal reschedule, whose newer work id retires the
    /// speculation automatically.
    private func schedulePredictionForHostPublish(
        _ published: FocusedInputSnapshot?,
        keystrokeUptimeNanoseconds: UInt64
    ) {
        if let published, speculativeBet.isPaidOff(by: published) {
            logStage(
                "speculation-validated",
                workID: currentWorkID,
                generation: latestGenerationNumber,
                message: "Host published exactly the speculated text; keeping the in-flight generation."
            )
            // The generation may already have finished against the unpublished text and been
            // parked by `apply`; now that the text matches, it is exactly current.
            if let parked = speculativeBet.takeParked() {
                Task { [weak self] in await self?.apply(result: parked.result, workID: parked.workID) }
            }
            return
        }
        if let expected = speculativeBet.expected, let published {
            logSpeculationMiss(expected: expected, published: published)
        }
        speculativeBet.clear()
        schedulePrediction(
            consumedDelayMilliseconds: Self.elapsedMilliseconds(since: keystrokeUptimeNanoseconds)
        )
    }

    /// Retires the newest host-publish poll chain, so its next wake returns before reading AX.
    /// Every path that cancels or replaces the prediction the poll would schedule calls this.
    func cancelHostPublishPoll() {
        hostPublishPollGeneration &+= 1
    }

    private static func elapsedMilliseconds(since uptimeNanoseconds: UInt64) -> Int {
        Int((DispatchTime.now().uptimeNanoseconds &- uptimeNanoseconds) / 1_000_000)
    }

    func handleSuppressedSyntheticInput() {
        logStage(
            "suppressed-synthetic-input",
            workID: currentWorkID,
            generation: latestGenerationNumber,
            message: "Ignored Cotabby's own synthetic key event."
        )
    }

    /// While a suggestion tail is active, normal typing is interpreted relative to that tail first.
    /// This is the same idea as reconciling optimistic UI with the eventual live editor state:
    /// keep the existing session only when the user's new input is still consistent with it.
    func handleInputEvent(_ event: CapturedInputEvent, with session: ActiveSuggestionSession) -> Bool {
        switch event.kind {
        case .textMutation:
            // Check trigger suppression before matching against the active tail so typing a
            // suppressed prefix (such as `@`) immediately retires the overlay and releases `Tab`
            // to the host app's popover—even when the ghost text itself started with that prefix.
            if !event.characters.isEmpty {
                let nextPrecedingText = session.baseContext.precedingText
                    + String(session.fullText.prefix(session.consumedCharacterCount))
                    + event.characters
                if TriggerPrefixSuppressionPolicy.isSuppressed(
                    precedingText: nextPrecedingText,
                    prefixes: settingsSnapshot.suppressedTriggerPrefixes
                ) {
                    invalidateActiveSuggestion(
                        reason: "Overlay hidden because the active token starts with a suppressed trigger prefix.",
                        clearDiagnostics: false
                    )
                    return false
                }
            }

            if advanceActiveSessionIfTypedCharactersMatch(event.characters, session: session) {
                return false
            }

            CotabbyLogger.suggestion.debug(
                "Typed text did not match the suggestion",
                metadata: [
                    "stage": .string("typed-mismatch"),
                    "typed": .string(event.characters),
                    "expected": .string(String(session.remainingText.prefix(24))),
                    "consumed": .stringConvertible(session.consumedCharacterCount)
                ]
            )
            invalidateActiveSuggestion(
                reason: SuggestionSessionReconciler.overlayHideReason(for: event),
                clearDiagnostics: false
            )
            if event.shouldSchedulePrediction {
                speculateOnTypedCharacter(event, after: session)
                schedulePredictionAfterHostPublishDelay()
            }
            return false

        case .shortcutMutation:
            invalidateActiveSuggestion(
                reason: "Overlay hidden because a shortcut changed the text and invalidated the current suggestion.",
                clearDiagnostics: false
            )
            if event.shouldSchedulePrediction {
                schedulePredictionAfterHostPublishDelay()
            }
            return false

        case .navigation, .dismissal:
            invalidateActiveSuggestion(
                reason: SuggestionSessionReconciler.overlayHideReason(for: event),
                clearDiagnostics: false
            )
            return false

        case .other, .acceptance, .fullAcceptance:
            return false
        }
    }
}
