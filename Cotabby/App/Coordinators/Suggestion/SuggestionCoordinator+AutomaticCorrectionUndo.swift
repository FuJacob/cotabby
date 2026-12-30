import Foundation

/// File overview:
/// Connects `AutomaticCorrectionUndo`, which decides, to the keys, field snapshots, and inserter the
/// coordinator already owns. The rest of the pipeline calls in at one point per event: a fix was
/// applied, a key was pressed, the field changed, or a poll found text that may be ready.
///
/// Taking a fix back lets Backspace reach the app as usual and edits the field only after the app has
/// deleted the space. The observer tap is listen-only and could not hold the key back anyway. Working
/// after the fact also means the edit is checked against the text it is about to replace, with the
/// same `SuggestionInserter.replace` that applied the fix.
extension SuggestionCoordinator {
    func noteAutomaticCorrectionKey(_ event: CapturedInputEvent) {
        let uptime = ProcessInfo.processInfo.systemUptime
        if let word = automaticCorrectionUndo.noteKey(.init(event), at: uptime) {
            suggestionSettings.keepSpelling(word)
        }
    }

    /// Called on every step of the poll that follows a key. Returns true when it put the original word
    /// back, in which case that poll is over and a new one waits for the restored text.
    func restoreAutomaticallyCorrectedWordIfReady() -> Bool {
        guard automaticCorrectionUndo.isWaitingForApp else { return false }
        let keyboard = keyboardStateProvider()
        guard let rawContext = focusModel.snapshot.context,
              let edit = automaticCorrectionUndo.restoration(
                  in: rawContext, keyboard: keyboard, at: ProcessInfo.processInfo.systemUptime
              ),
              currentDisabledReason(focusSnapshot: focusModel.snapshot) == nil else {
            return false
        }

        var target = InsertionTarget(snapshot: rawContext)
        target.keyDownCount = keyboard.keyDownCount
        guard suggestionInserter.replace(
            deletingUTF16Count: edit.deletingUTF16Count, with: edit.replacementText, in: target
        ) else {
            automaticCorrectionUndo.forget()
            logStage(
                "typo-auto-correction-restore-failed",
                workID: currentWorkID,
                message: suggestionInserter.lastErrorMessage ?? "Could not put the original word back."
            )
            return false
        }

        automaticCorrectionUndo.recordRestoration()
        focusModel.invalidateTransientCaretCaches()
        cancelPredictionWork()
        retireSuggestion(reason: "Overlay hidden because Cotabby took back an automatic correction.")
        // The word itself stays out of the log: the user may have kept a name or a private term.
        logStage(
            "typo-auto-correction-restored",
            workID: currentWorkID,
            message: "Put the original word back after Backspace followed an automatic correction."
        )
        schedulePredictionAfterHostPublishDelay(requiresTextChange: true)
        return true
    }

    /// Remembers a word the user put back with Command-Z or by typing it again. Runs before the typo
    /// gate judges that word, so the gate already counts it as spelled correctly.
    func keepSpellingIfPutBack(in rawContext: FocusedInputSnapshot) {
        guard let word = automaticCorrectionUndo.wordPutBack(in: rawContext),
              automaticCorrectionMemory.alreadyCorrected(
                  precedingText: rawContext.precedingText, bundleIdentifier: rawContext.bundleIdentifier
              ) else { return }
        automaticCorrectionUndo.forget()
        suggestionSettings.keepSpelling(word)
    }

    /// A click can move the caret away and back between two focus polls, which would then see nothing.
    func handlePointerDown() {
        automaticCorrectionUndo.forget()
    }
}
