import CoreGraphics
import Foundation

/// File overview:
/// The sample sentence on setup's "Try it" page, as plain rules. It is scripted so the page works at once
/// for everyone, even while a model is still downloading. The text view that shows it only reports keys and
/// edits here and draws what is left.

/// The keys that accept a suggestion, as the user has set them.
struct SetupTryItKeys: Equatable {
    enum Action: Equatable {
        case acceptNext
        case acceptAll
    }

    var shortcuts = AcceptanceShortcuts(
        acceptWord: .defaultAcceptWord, acceptEntireSuggestion: .key(.defaultAcceptEntireSuggestion)
    )
    var granularity = AcceptanceGranularity.word
    /// "Add a space after accepting" is on.
    var addsSpace = false

    /// Nil without a key.
    var acceptLabel: String? { shortcuts.acceptWord.isBound ? shortcuts.acceptWord.label : nil }

    /// Nil without a key. "Tab Tab" for a double tap.
    var acceptAllLabel: String? {
        shortcuts.hasAcceptEntireSuggestionShortcut ? shortcuts.acceptEntireSuggestionDisplayLabel : nil
    }

    var isDoubleTap: Bool { shortcuts.isDoubleTapActive }

    /// The key shown beside a suggestion.
    var hintLabel: String? { acceptLabel ?? acceptAllLabel }

    func action(keyCode: CGKeyCode, modifiers: ShortcutModifierMask) -> Action? {
        if shortcuts.acceptWord.matches(keyCode: keyCode, modifiers: modifiers) { return .acceptNext }
        let all = shortcuts.acceptEntireSuggestion.keyBinding
        return all.matches(keyCode: keyCode, modifiers: modifiers) ? .acceptAll : nil
    }
}

struct SetupTryItScript: Equatable {
    static let opening = "Thanks for the update. I'll"
    static let suggestion = " have the draft ready by Friday"

    private(set) var typed = Self.opening
    private(set) var remaining = Self.suggestion
    /// The user has pressed a key that accepts, so they know how it works.
    private(set) var hasAccepted = false
    /// The user wrote something of their own instead.
    private(set) var hasDeparted = false
    private var doubleTap = DoubleTapAcceptanceState()

    /// Once this is false it stays false, and the field belongs to real suggestions.
    var isRunning: Bool { !hasDeparted && !remaining.isEmpty }

    /// One press of the accept key. Returns the text to insert, nil once the script has ended.
    /// - Parameters:
    ///   - time: when the key went down, on any steady clock.
    ///   - isRepeat: the key is held. That keeps accepting, but is never the second half of a double tap.
    ///   - addsSpace: a space follows what is accepted, so the user can type the next word at once.
    mutating func acceptNext(
        _ granularity: AcceptanceGranularity, at time: TimeInterval, isRepeat: Bool, doubleTapTakesAll: Bool,
        addsSpace: Bool = false
    ) -> String? {
        guard isRunning else { return nil }
        let session = DoubleTapAcceptanceState.SessionToken(generation: 0, fullText: Self.suggestion)
        let countsAsTap = doubleTapTakesAll && !isRepeat
        if countsAsTap, doubleTap.consumeDoubleTap(of: session, at: time) { return acceptAll(addsSpace: addsSpace) }
        // The same rules real suggestions follow for where a word or a phrase ends.
        let next = switch granularity {
        case .word: SuggestionSessionReconciler.nextAcceptanceChunk(from: remaining)
        case .phrase: SuggestionSessionReconciler.nextAcceptancePhrase(from: remaining)
        }
        if countsAsTap {
            doubleTap.recordWordAccept(of: session, at: time)
        } else {
            doubleTap.reset()
        }
        return accept(addsSpace
            ? SuggestionSessionReconciler.acceptanceChunkConsumingTrailingSpace(next, remainingText: remaining)
            : next, addsSpace: addsSpace)
    }

    mutating func acceptAll(addsSpace: Bool = false) -> String? {
        guard isRunning else { return nil }
        return accept(remaining, addsSpace: addsSpace)
    }

    /// Another key was pressed, so two presses around it are not a double tap.
    mutating func otherKeyPressed() { doubleTap.reset() }

    /// Any change to the field that was not an accept. Typing the suggestion itself moves it along, as it
    /// does with a real one. Anything else ends the script.
    mutating func textChanged(to text: String) {
        guard isRunning, text != typed else { return }
        doubleTap.reset()
        let added = text.dropFirst(typed.count)
        if text.hasPrefix(typed), remaining.hasPrefix(added) {
            advance(by: String(added))
        } else {
            hasDeparted = true
        }
    }

    private mutating func accept(_ text: String, addsSpace: Bool) -> String {
        hasAccepted = true
        advance(by: text)
        // Nothing is left to take the last space from, so it is added, as a real accept does.
        guard addsSpace, remaining.isEmpty else { return text }
        let spaced = SuggestionSessionReconciler.insertionChunkAppendingTrailingSpace(text)
        typed += spaced.dropFirst(text.count)
        return spaced
    }

    private mutating func advance(by text: String) {
        typed += text
        remaining.removeFirst(text.count)
    }
}
