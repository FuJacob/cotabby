import Foundation

/// Decides whether the key pressed after an automatic fix takes that fix back.
///
/// Cotabby turns `cottaby ` into `cottony `. If the very next key is Backspace, the user wants the
/// word they typed, so once the app has deleted the space this asks for one edit: the fixed word out,
/// the original in.
///
/// It also notices when the original stands in its place again with a space behind it, which means the
/// user wants to keep it. The field's text decides that, not the key: a Space can also pick an input
/// method's candidate or accept the app's own prediction. One rule covers Space after Backspace,
/// Command-Z, and deleting the word and typing it again.
///
/// `AutomaticCorrectionMemory` answers a different question: "did I already fix this word in this
/// place?", for the last few places. It cannot tell a word that was put back from an app that never
/// applied the fix, because the text looks the same. This value can: it saw the fix in the field and
/// then the user's own keys.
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
        /// Another deletion, such as Option-Backspace, or Command-Z. Only the app knows its extent.
        case otherEdit
        /// A space, or a character that may belong to a word.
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
        /// The fix was sent to the app and no key has followed.
        case applied
        /// Backspace was pressed. `keyDownCount` is nil until the space has been seen gone.
        case deletingSpace(until: TimeInterval, keyDownCount: UInt32?)
        /// Cotabby sent the original word back; the app has not shown it yet.
        case restoring
        /// The word is in the user's hands. The field's text shows whether they put the original back.
        case editing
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
        let place: AutomaticCorrectionMemory.Place
        let appliedAt: TimeInterval
        let fixedWithSpace: Expectation
        let fixedWithoutSpace: Expectation
        let originalRestored: Expectation
        var phase = Phase.applied
        /// Whether the field has shown the fixed word and its space. An app that rejects the fix never
        /// gets there. Until it has, nothing is edited, and an original word in the field proves nothing.
        var wasShown = false

        /// Cotabby deletes with one Backspace per UTF-16 unit, while an app may delete a whole character.
        /// If the two differ, the user can still put the word back, but Cotabby does not do it for them.
        var canRestore: Bool { correction.utf16.count == correction.count }

        /// Whether `key` means that the user is now changing the word by hand.
        func isEdited(by key: Key) -> Bool {
            switch phase {
            case .applied, .deletingSpace: return wasShown && (key == .backspace || key == .otherEdit)
            case .restoring, .editing: return key != .other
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
        guard replacement.replacementText.last == " ", let place = AutomaticCorrectionMemory.Place(
            precedingText: snapshot.precedingText, bundleIdentifier: snapshot.bundleIdentifier
        ) else { return }

        func expectation(_ text: String) -> Expectation? {
            SuggestionContinuationPlan.correcting(
                TypoCorrectionReplacement(deletingUTF16Count: replacement.deletingUTF16Count, replacementText: text), in: snapshot
            ).map { Expectation(plan: $0, textBeforeCaret: text) }
        }
        guard let fixedWithSpace = expectation(correction + " "), let fixedWithoutSpace = expectation(correction),
              let originalRestored = expectation(original) else { return }
        fix = Fix(original: original, correction: correction, place: place, appliedAt: uptime, fixedWithSpace: fixedWithSpace,
                  fixedWithoutSpace: fixedWithoutSpace, originalRestored: originalRestored)
    }

    /// Follows one key the user pressed. The app has not handled it yet.
    mutating func noteKey(_ key: Key, at uptime: TimeInterval) {
        guard let current = fix else { return }
        // A slow app may not have shown the fix by now. Waiting for it is safe: `restoration` still
        // needs to see the fix, and then its space gone.
        if current.phase == .applied, key == .backspace, current.canRestore, uptime - current.appliedAt <= Self.armedDuration {
            fix?.phase = .deletingSpace(until: uptime + Self.deletionDuration, keyDownCount: nil)
        } else if current.isEdited(by: key) {
            fix?.phase = .editing
        } else {
            fix = nil
        }
    }

    /// Compares the field with what the fix should have left there; `nil` means no usable field.
    /// Returns the original word, once, when the user has put it back and wants to keep it.
    mutating func observe(_ snapshot: FocusedInputSnapshot?) -> String? {
        guard let current = fix else { return nil }
        guard let snapshot, !snapshot.isSecure, snapshot.selection.length == 0,
              SuggestionContinuationPlan.sameFocusedField(snapshot, current.fixedWithSpace.plan.sourceSnapshot) else {
            fix = nil
            return nil
        }
        guard !Self.isComposing(snapshot) else { return nil }

        switch current.phase {
        case .applied, .deletingSpace:
            if current.fixedWithSpace.matches(snapshot) {
                fix?.wasShown = true
            } else if current.wasShown, current.phase == .applied || !current.fixedWithoutSpace.matches(snapshot) {
                fix = nil
            }
        case .restoring:
            // The app may show the old text or half of the new one for a while.
            if current.originalRestored.matches(snapshot) { fix?.phase = .editing }
        case .editing:
            // Up to the last space, because a fast typist is already in the next word when the app
            // publishes the space.
            guard let space = snapshot.precedingText.lastIndex(of: " "),
                  current.place == AutomaticCorrectionMemory.Place(
                      precedingText: String(snapshot.precedingText[...space]), bundleIdentifier: snapshot.bundleIdentifier
                  ) else { return nil }
            fix = nil
            return current.original
        }
        return nil
    }

    /// Whether an input method is composing in front of the caret, so that the text there is not final.
    /// macOS's own inline predictions are marked text too, but they stand behind the caret and are
    /// common in native apps, so they must not stop this type from following the user. (Far into a long
    /// document the range counts from the document's start and the caret from the captured text's, which
    /// can only make a composition pass for a prediction.)
    private static func isComposing(_ snapshot: FocusedInputSnapshot) -> Bool {
        guard let marked = snapshot.hostMarkedTextRange, marked.length > 0 else { return false }
        return marked.location < snapshot.selection.location
    }

    /// The edit that puts the original word back, once the app has deleted the space.
    ///
    /// It needs two calls that agree, with the main run loop turning in between. A key pressed in that
    /// time either reports itself through `noteKey` or shows up as a changed `keyDownCount`; both
    /// cancel the edit. A Backspace that is still held may be about to repeat, so it has to come up.
    mutating func restoration(
        in snapshot: FocusedInputSnapshot?, keyboard: Keyboard, at uptime: TimeInterval
    ) -> TypoCorrectionReplacement? {
        guard let current = fix, current.wasShown, case let .deletingSpace(deadline, keyDownCount) = current.phase, uptime <= deadline,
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
        // The character, not the key code: Z is another key on German, French and Dvorak keyboards.
        if modifiers == .command, event.characters.lowercased() == "z" {
            self = .otherEdit
            return
        }
        switch event.kind {
        case .textMutation where event.characters.isEmpty:
            self = event.keyCode == 51 && modifiers.isEmpty ? .backspace : .otherEdit
        case .textMutation:
            let isText = event.characters.allSatisfy {
                $0 == " " || $0.isLetter || $0.isNumber || CaretWordContext.isConnector($0)
            }
            self = isText ? .text : .other
        case .shortcutMutation, .acceptance, .fullAcceptance, .navigation, .dismissal, .other:
            self = .other
        }
    }
}
