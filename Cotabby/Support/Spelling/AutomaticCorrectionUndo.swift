import Foundation

/// Decides whether the key pressed after an automatic fix takes that fix back.
///
/// Cotabby turns `cottaby ` into `cottony `. If the very next key is Backspace, the user wants the
/// word they typed, so once the app has deleted the space this asks for one edit: the fixed word out,
/// the original in. A Space behind the original then says that the user means it, and the word is
/// handed back to be remembered.
///
/// `AutomaticCorrectionMemory` answers a different question: "did I already fix this word in this
/// place?", for the last few places. This value knows only the latest fix, but follows it key by key.
/// The two meet when the user puts the word back some other way (Command-Z, or deleting and typing
/// it again). The memory alone cannot tell that from an app that never applied the fix, because the
/// text looks the same. This value can: it saw the fix in the field and then the user's own keys.
///
/// Everything here fails closed. Any key, caret move, field change or text it did not expect makes
/// it forget the fix, and Cotabby then behaves as if this type did not exist.
///
/// Owned by `SuggestionCoordinator`, which reports keys and field contents and performs the edit.
/// Synthetic keys never reach it because `InputMonitor` filters them out by their marker. It holds
/// words the user typed, in memory only; never log them.
nonisolated struct AutomaticCorrectionUndo {
    /// What a key press means for a fix. The mapping from real key events is at the end of the file.
    enum Key: Equatable {
        /// Backspace without modifiers, which deletes exactly one character.
        case backspace
        /// Any other deletion, such as Option-Backspace, whose extent only the app knows.
        case otherDeletion
        case commandZ
        case space
        /// A character that may belong to a word.
        case text
        /// Everything else. Punctuation is here on purpose: Backspace and then a comma is how people
        /// attach punctuation to a word that was fixed correctly, and must not make its typo permanent.
        case other
    }

    /// The physical keyboard at one moment, read when an edit is about to be made.
    struct Keyboard: Equatable, Sendable {
        let isBackspaceHeld: Bool
        /// Counts key presses since login, without the repeats of a held key. Only a change matters.
        let keyDownCount: UInt32
    }

    private enum Phase: Equatable {
        /// The fix was sent to the app, which has not shown it yet. An app that rejects or delays the
        /// fix stays here, where every key makes this value forget it.
        case applied
        /// The field shows the fixed word, the space, and the caret behind them. Backspace counts now.
        case fixShown
        /// Backspace was pressed. `keyDownCount` is nil until the space has been seen gone.
        case deletingSpace(until: TimeInterval, keyDownCount: UInt32?)
        /// Cotabby sent the original word back; the app has not shown it yet.
        case restoring
        case originalShown
        /// The user is deleting or rewriting the word by hand.
        case editing
        /// The user's own keys may have put the original back. The field's text decides.
        case maybePutBack
    }

    /// A state of the field to compare later snapshots with, and the exact text before its caret.
    private struct Expectation {
        let plan: SuggestionContinuationPlan
        let textBeforeCaret: String

        /// The plan compares the field and all its text. The suffix is compared again as UTF-16
        /// because Swift treats `é` and `e` plus a combining accent as equal, while Cotabby deletes
        /// with one Backspace per UTF-16 unit.
        func matches(_ snapshot: FocusedInputSnapshot) -> Bool {
            plan.matchesTarget(snapshot)
                && snapshot.precedingText.utf16.suffix(textBeforeCaret.utf16.count).elementsEqual(textBeforeCaret.utf16)
        }
    }

    private struct Fix {
        let original: String
        let correction: String
        let appliedAt: TimeInterval
        let fixedWithSpace: Expectation
        let fixedWithoutSpace: Expectation
        let originalRestored: Expectation
        var phase = Phase.applied

        /// What the field may show in this phase, or nil while its text decides nothing.
        var expectedText: [Expectation]? {
            switch phase {
            case .fixShown: return [fixedWithSpace]
            // The app may still show the space it is about to delete.
            case .deletingSpace: return [fixedWithSpace, fixedWithoutSpace]
            case .originalShown: return [originalRestored]
            case .applied, .restoring, .editing, .maybePutBack: return nil
            }
        }
    }

    /// Long enough to look at the result and react. Later, Backspace more likely starts new editing.
    private static let armedDuration: TimeInterval = 10
    /// How long the app may take to delete the space. The poll that waits for it is shorter still.
    private static let deletionDuration: TimeInterval = 1

    private var fix: Fix?

    /// True while an edit is on its way through the app, so text in between is not the final result.
    var isWaitingForApp: Bool {
        switch fix?.phase {
        case .deletingSpace, .restoring: return true
        default: return false
        }
    }

    /// Starts following a fix that was just sent to the app. `snapshot` is the field before the fix
    /// and `replacement` the edit that was made there.
    mutating func recordFix(
        of original: String, with replacement: TypoCorrectionReplacement, in snapshot: FocusedInputSnapshot, at uptime: TimeInterval
    ) {
        fix = nil
        let correction = String(replacement.replacementText.dropLast())
        // Outside this shape one Backspace per UTF-16 unit could delete more or less than the word.
        guard replacement.replacementText.last == " ", correction.utf16.count == correction.count else { return }

        func expectation(_ text: String) -> Expectation? {
            SuggestionContinuationPlan.correcting(
                TypoCorrectionReplacement(deletingUTF16Count: replacement.deletingUTF16Count, replacementText: text), in: snapshot
            ).map { Expectation(plan: $0, textBeforeCaret: text) }
        }
        guard let fixedWithSpace = expectation(correction + " "), let fixedWithoutSpace = expectation(correction),
              let originalRestored = expectation(original) else { return }
        fix = Fix(original: original, correction: correction, appliedAt: uptime, fixedWithSpace: fixedWithSpace,
                  fixedWithoutSpace: fixedWithoutSpace, originalRestored: originalRestored)
    }

    /// Follows one key the user pressed. Returns the original word when the key shows that the user is
    /// keeping it: it was put back, and they pressed Space behind it as it stands.
    mutating func noteKey(_ key: Key, at uptime: TimeInterval) -> String? {
        guard let current = fix else { return nil }
        if current.phase == .originalShown, key == .space {
            fix = nil
            return current.original
        }
        if current.phase == .fixShown, key == .backspace, uptime - current.appliedAt <= Self.armedDuration {
            fix?.phase = .deletingSpace(until: uptime + Self.deletionDuration, keyDownCount: nil)
        } else if let next = Self.phase(after: current.phase, editingWith: key) {
            fix?.phase = next
        } else {
            fix = nil
        }
        return nil
    }

    /// Where a key leads when the user changes the word by hand, or nil when it ends the matter.
    private static func phase(after phase: Phase, editingWith key: Key) -> Phase? {
        let deletions: Set<Key> = [.backspace, .otherDeletion]
        // Per phase, the keys that lead to `.editing` and to `.maybePutBack`.
        let (editing, puttingBack): (Set<Key>, Set<Key>) = switch phase {
        case .applied: ([], [])
        case .fixShown: (deletions, [.commandZ])
        // The repeats of a held Backspace: the user is deleting, not taking a fix back.
        case .deletingSpace: (deletions, [])
        case .restoring, .originalShown, .editing: (deletions.union([.text]), [.space])
        // One Command-Z may undo only half of the fix, and Space may follow either.
        case .maybePutBack: ([], [.commandZ, .space])
        }
        if editing.contains(key) { return .editing }
        return puttingBack.contains(key) ? .maybePutBack : nil
    }

    /// Compares the field with what the fix should have left there. `nil` means no usable field.
    mutating func observe(_ snapshot: FocusedInputSnapshot?) {
        guard let current = fix else { return }
        guard let snapshot, !snapshot.isSecure, snapshot.selection.length == 0,
              SuggestionContinuationPlan.sameFocusedField(snapshot, current.fixedWithSpace.plan.sourceSnapshot) else {
            fix = nil
            return
        }
        // The app is composing text or previewing its own; what the field holds is not settled.
        guard !snapshot.hasHostMarkedText else { return }

        // An edit on its way through the app may show the old text or half of the new one for a while.
        if current.phase == .applied, current.fixedWithSpace.matches(snapshot) {
            fix?.phase = .fixShown
        } else if current.phase == .restoring, current.originalRestored.matches(snapshot) {
            fix?.phase = .originalShown
        } else if let expected = current.expectedText, !expected.contains(where: { $0.matches(snapshot) }) {
            fix = nil
        }
    }

    /// The edit that puts the original word back, once the app has deleted the space.
    ///
    /// It needs two calls that agree, with the main run loop turning in between. A key pressed in that
    /// time either reports itself through `noteKey` or shows up as a changed `keyDownCount`; both
    /// cancel the edit. A Backspace that is still held may be about to repeat, so it has to come up.
    mutating func restoration(
        in snapshot: FocusedInputSnapshot?, keyboard: Keyboard, at uptime: TimeInterval
    ) -> TypoCorrectionReplacement? {
        guard let current = fix, case let .deletingSpace(deadline, keyDownCount) = current.phase, uptime <= deadline,
              let snapshot, !snapshot.hasHostMarkedText, current.fixedWithoutSpace.matches(snapshot) else { return nil }
        guard keyDownCount == keyboard.keyDownCount else {
            fix?.phase = .deletingSpace(until: deadline, keyDownCount: keyboard.keyDownCount)
            return nil
        }
        guard !keyboard.isBackspaceHeld else { return nil }
        return TypoCorrectionReplacement(
            deletingUTF16Count: current.correction.utf16.count, replacementText: current.original
        )
    }

    /// The edit from `restoration` was sent to the app.
    mutating func recordRestoration() {
        fix?.phase = .restoring
    }

    /// The original word, when the user's own keys put it back in front of the caret. The caller also
    /// has to know that this is the place of the fix, which `AutomaticCorrectionMemory` remembers.
    func wordPutBack(in snapshot: FocusedInputSnapshot) -> String? {
        guard let fix, fix.phase == .maybePutBack,
              SuggestionContinuationPlan.sameFocusedField(snapshot, fix.fixedWithSpace.plan.sourceSnapshot),
              CaretWordContext.committedWord(in: snapshot.precedingText)?.word.lowercased() == fix.original.lowercased()
        else { return nil }
        return fix.original
    }

    mutating func forget() {
        fix = nil
    }
}

extension AutomaticCorrectionUndo.Key {
    /// `CapturedInputEvent` is main-actor code like the monitor that creates it; the rest of this file
    /// is not, so only this translation needs the actor.
    @MainActor
    init(_ event: CapturedInputEvent) {
        let modifiers = ShortcutModifierMask(eventFlags: event.flags)
        switch event.kind {
        case .textMutation where event.characters.isEmpty:
            self = event.keyCode == 51 && modifiers.isEmpty ? .backspace : .otherDeletion
        case .textMutation where event.characters == " ":
            self = .space
        case .textMutation:
            let continuesWord = event.characters.allSatisfy { $0.isLetter || $0.isNumber || CaretWordContext.isConnector($0) }
            self = continuesWord ? .text : .other
        case .shortcutMutation:
            self = event.keyCode == 6 && modifiers == .command ? .commandZ : .other
        case .acceptance, .fullAcceptance, .navigation, .dismissal, .other:
            self = .other
        }
    }
}
