import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation
import Logging

/// File overview:
/// Commits accepted suggestions back into the host app by synthesizing Unicode keyboard events.
/// This keeps acceptance simple and app-agnostic, while pairing with suppression to avoid loops.
///
/// `insert(_:into:)` types a continuation. `replace(deletingUTF16Count:with:in:)` first deletes a run
/// of already-typed characters and then types the replacement: the emoji picker swaps `:smile` for
/// its glyph this way, and the coordinator swaps a misspelled word for its correction.
///
/// Both take the `InsertionTarget` the caller validated and re-check it immediately before posting
/// (see `InsertionTargetRevalidation`): the events go to whatever app has keyboard focus when they
/// are delivered, so a focus change after validation would otherwise send them somewhere else.
@MainActor
final class SuggestionInserter {
    private let suppressionController: InputSuppressionController

    private(set) var lastErrorMessage: String?

    /// Reads whether a composing IME (Japanese kana, Chinese pinyin, Korean hangul, ...) is currently
    /// active. Wired to `KeyboardInputSourceMonitor` in `CotabbyAppEnvironment`. When true,
    /// `insert(_:into:)` commits through an IME-safe channel (Accessibility write, then clipboard
    /// paste) instead of a synthetic keystroke, which an active input method would otherwise re-absorb
    /// into composition so the accept silently fails. Defaults to "no IME" so tests and previews need
    /// no wiring.
    var isComposingIMEActiveProvider: @MainActor () -> Bool = { false }

    /// Reads the live focus facts `InsertionTargetRevalidation` judges, immediately before any event
    /// is posted. Injectable so tests and previews never touch Accessibility.
    var insertionTargetObservationProvider: @MainActor () -> InsertionTargetObservation = {
        SuggestionInserter.observeLiveInsertionTarget()
    }

    /// In-flight state for the opt-in paste path. The user's real clipboard is snapshotted once and
    /// restored after the paste lands. While a restore is pending, a second paste must NOT re-snapshot
    /// (the pasteboard then holds OUR completion, which would leak back to the user), so overlapping
    /// pastes coalesce onto this single saved clipboard and reschedule the one pending restore.
    private var pendingPasteboardRestore: DispatchWorkItem?
    private var savedClipboardForRestore: [PasteboardItemSnapshot]?

    /// One pasteboard item's representations in the order its writer declared them. Order matters: a
    /// reader takes the first type it understands, so the writer lists its richest form first, and a
    /// restore that reorders them can paste plain text where the user copied rich text.
    private typealias PasteboardItemSnapshot = [(type: NSPasteboard.PasteboardType, data: Data)]

    /// Paste menu items located by `AXHelper.pasteMenuItem(forApplicationPID:)`, cached per app so
    /// repeat accepts skip the menu-bar walk. A cached item is validated by its `AXPress` result;
    /// a failure (menu rebuilt, app quit) evicts and re-walks once.
    private var cachedPasteMenuItems: [pid_t: AXUIElement] = [:]

    /// Virtual key code for Delete/Backspace. Posting these at the HID level deletes one UTF-16 unit
    /// of already-typed text per pair, which is how the picker removes the literal `:query` run.
    private static let backspaceKeyCode: CGKeyCode = 0x33

    /// Virtual key code for the `V` key, used to synthesize Cmd-V in the paste insertion path.
    private static let vKeyCode: CGKeyCode = 0x09

    /// UserDefaults key (no UI) that routes long or multi-line completions through a clipboard paste
    /// instead of a synthetic Unicode keystroke. Default-off: paste touches the user's clipboard and
    /// its restore timing needs on-device validation, so it stays a hidden dogfood toggle until then.
    private static let pasteInsertionDefaultsKey = "cotabbyPasteInsertionEnabled"
    private static var isPasteInsertionEnabled: Bool {
        UserDefaults.standard.bool(forKey: pasteInsertionDefaultsKey)
    }

    /// How long to leave the completion on the pasteboard before restoring the user's clipboard. Long
    /// enough for the host to service Cmd-V (a busy Chromium page can take a couple hundred ms),
    /// short enough that the user's clipboard is theirs again almost immediately. Catalogued in
    /// `docs/POLLING_AND_DELAYS.md`; tune on device.
    private static let pasteboardRestoreDelay: TimeInterval = 0.3

    /// Source of the typed text and Backspaces `insert` and `replace` post. The accept key is still
    /// physically down when they run, and so are its modifiers when the user rebound it to a chord
    /// such as Control-F. See `makeKeyEventSource()` for why that needs a source of our own.
    private let keyEventSource = SuggestionInserter.makeKeyEventSource()

    init(suppressionController: InputSuppressionController) {
        self.suppressionController = suppressionController
    }

    /// A source with a private state table, so keys the user is holding are not part of its state.
    ///
    /// Without a source, an event belongs to the login session's shared state, and Apple documents
    /// that modifiers held on the keyboard are by default ORed into an event as it is posted. That
    /// turned Cotabby's own keys into shortcuts: with Control down, the inserted text (virtual key 0,
    /// the A key) reached the app as Control-A, "go to the start of the line", and with Option down
    /// each Backspace deleted a whole word. Clearing the event's flags alone may not survive the
    /// post: at this same tap the system was seen rewriting the flags of a source-less Command-V
    /// (see `insertViaPaste`).
    static func makeKeyEventSource() -> CGEventSource? {
        let source = CGEventSource(stateID: .privateState)
        // A source can hold back the user's real keys for a moment after each post. Apple says it does
        // not by default, yet a new source reports an empty "let through" mask, so ask for it: someone
        // typing on right after an accept must not lose a letter.
        source?.setLocalEventsFilterDuringSuppressionState(
            [.permitLocalMouseEvents, .permitLocalKeyboardEvents, .permitSystemDefinedEvents],
            state: .eventSuppressionStateSuppressionInterval
        )
        return source
    }

    /// Builds one key event that carries no modifiers. Every key `insert` and `replace` post comes from
    /// here, so none can go out with the flags it happened to be created with.
    static func makeUnmodifiedKeyEvent(
        virtualKey: CGKeyCode,
        keyDown: Bool,
        source: CGEventSource?
    ) -> CGEvent? {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: virtualKey, keyDown: keyDown) else {
            return nil
        }
        event.flags = []
        return event
    }

    /// Posts a Unicode keydown/keyup pair for the accepted suggestion and reports any insertion failure.
    /// Posts nothing, and returns false, when keyboard focus no longer belongs to `target`'s app.
    func insert(_ suggestion: String, into target: InsertionTarget) -> Bool {
        let normalized = suggestion.replacingOccurrences(of: "\r", with: "")
        guard !normalized.isEmpty else {
            lastErrorMessage = "Suggestion was empty."
            CotabbyLogger.suggestion.warning("Insertion skipped: suggestion was empty after normalization")
            return false
        }

        // The one place every accepted text passes, so it holds however the text was made.
        guard !InsertionSafetyGate.wouldRunInTerminal(normalized, bundleIdentifier: target.bundleIdentifier) else {
            lastErrorMessage = "Suggestion had a line break, which a terminal would run."
            CotabbyLogger.suggestion.warning("Insertion skipped: a line break would run the line in a terminal")
            return false
        }

        // Last check before anything leaves the process. Every path below (paste, menu press,
        // keystroke) delivers to the current keyboard focus, so this one gate covers all of them.
        guard isStillFocused(target, operation: "insert") else {
            return false
        }

        // A composing IME (Japanese kana, Chinese pinyin, Korean hangul, ...) is active. A synthetic
        // Unicode keystroke would be re-absorbed into composition by the input method (the placeholder
        // keycode-0 event re-enters the IME) instead of landing as literal text, so the accepted
        // suggestion never commits and the session desyncs against the live field, which surfaced as
        // "Tab regenerates instead of accepting" for Japanese users. Commit via a clipboard paste:
        // Cmd-V is a command shortcut the app services directly, so the input method never touches it.
        // (An Accessibility `AXSelectedText` write was tried first and rejected: Chromium contenteditable
        // accepts the set, reports `.success`, then silently no-ops, so the text never lands and the
        // session desyncs exactly as before. Paste actually inserts there.) The clipboard is snapshotted
        // and restored around the paste; only the last-resort keystroke below can still be swallowed.
        if isComposingIMEActiveProvider() {
            if insertViaPaste(normalized) {
                lastErrorMessage = nil
                CotabbyLogger.suggestion.debug("Inserted \(normalized.count) characters via paste (IME active)")
                return true
            }
            let fallbackMessage = "IME-safe paste failed for \(normalized.count) characters; "
                + "falling back to a synthetic keystroke the input method may swallow"
            CotabbyLogger.suggestion.warning("\(fallbackMessage)")
        }

        // Paste path (opt-in): a long or multi-line completion is steadier as a clipboard paste in
        // apps that mishandle a big synthetic Unicode string. On any failure we fall through to the
        // reliable keystroke path below, so paste is never worse than the default keystroke insert.
        if InsertionStrategySelector.strategy(
            forChunk: normalized,
            pasteEnabled: Self.isPasteInsertionEnabled
        ) == .paste, insertViaPaste(normalized) {
            lastErrorMessage = nil
            CotabbyLogger.suggestion.debug("Inserted \(normalized.count) characters via clipboard paste")
            return true
        }

        guard let keyDownEvent = Self.makeUnmodifiedKeyEvent(virtualKey: 0, keyDown: true, source: keyEventSource),
              let keyUpEvent = Self.makeUnmodifiedKeyEvent(virtualKey: 0, keyDown: false, source: keyEventSource) else {
            lastErrorMessage = "Unable to create a synthetic keyboard event."
            CotabbyLogger.suggestion.error("Failed to create synthetic keyboard events for insertion")
            return false
        }

        let utf16CodeUnits = Array(normalized.utf16)
        suppressionController.registerSyntheticInsertion(expectedKeyDownCount: 1)
        // Tag the synthetic events so both taps ignore them by identity. The observer also has a
        // countdown, but the consuming accept tap relies on this marker because these events arrive
        // with the placeholder `virtualKey: 0`, which would otherwise match an accept key bound to
        // keyCode 0.
        suppressionController.markSynthetic(keyDownEvent)
        suppressionController.markSynthetic(keyUpEvent)
        keyDownEvent.keyboardSetUnicodeString(stringLength: utf16CodeUnits.count, unicodeString: utf16CodeUnits)
        keyUpEvent.keyboardSetUnicodeString(stringLength: utf16CodeUnits.count, unicodeString: utf16CodeUnits)
        keyDownEvent.post(tap: .cghidEventTap)
        keyUpEvent.post(tap: .cghidEventTap)
        lastErrorMessage = nil
        CotabbyLogger.suggestion.debug("Inserted \(normalized.count) characters via synthetic keystroke")
        return true
    }

    /// Deletes `deletingUTF16Count` already-typed UTF-16 units, then types `text`. Used by the emoji
    /// picker to replace the literal `:query` (or `:query:`) run with the chosen glyph, and by typo
    /// corrections to replace the misspelled word.
    ///
    /// All synthetic events are built first, then registered for suppression in a single call, then
    /// posted. Building before registering means a failed event allocation never leaves a phantom
    /// suppression token that would swallow the user's next real keystroke. Registering the whole
    /// burst once means every backspace and the insertion keydown fall inside one suppression window,
    /// so none of our own deletes are re-observed as user typing.
    ///
    /// Posts nothing, and returns false, when keyboard focus no longer belongs to `target`'s app. The
    /// emoji picker and macros call this a run-loop turn after the commit key, and a backspace burst
    /// sent to the wrong field deletes the user's text there.
    func replace(deletingUTF16Count: Int, with text: String, in target: InsertionTarget) -> Bool {
        let plan = SyntheticReplacePlanner.plan(deletingUTF16Count: deletingUTF16Count, text: text)
        guard !plan.isNoop else {
            lastErrorMessage = nil
            return true
        }

        guard isStillFocused(target, operation: "replace") else {
            return false
        }

        var events: [CGEvent] = []
        events.reserveCapacity(plan.backspaceCount * 2 + 2)

        for _ in 0..<plan.backspaceCount {
            let key = Self.backspaceKeyCode
            guard let down = Self.makeUnmodifiedKeyEvent(virtualKey: key, keyDown: true, source: keyEventSource),
                  let up = Self.makeUnmodifiedKeyEvent(virtualKey: key, keyDown: false, source: keyEventSource) else {
                lastErrorMessage = "Unable to create a synthetic delete event."
                CotabbyLogger.suggestion.error("Replace failed: could not create delete events")
                return false
            }
            events.append(down)
            events.append(up)
        }

        if !plan.insertUTF16.isEmpty {
            guard let down = Self.makeUnmodifiedKeyEvent(virtualKey: 0, keyDown: true, source: keyEventSource),
                  let up = Self.makeUnmodifiedKeyEvent(virtualKey: 0, keyDown: false, source: keyEventSource) else {
                lastErrorMessage = "Unable to create a synthetic keyboard event."
                CotabbyLogger.suggestion.error("Replace failed: could not create insertion events")
                return false
            }
            down.keyboardSetUnicodeString(stringLength: plan.insertUTF16.count, unicodeString: plan.insertUTF16)
            up.keyboardSetUnicodeString(stringLength: plan.insertUTF16.count, unicodeString: plan.insertUTF16)
            events.append(down)
            events.append(up)
        }

        // Tag every synthetic event so the consuming accept tap ignores them by identity, the same way
        // `insert(_:into:)` does. The insertion event uses the placeholder `virtualKey: 0`, which would
        // otherwise match an accept key bound to keyCode 0 and make the tap swallow our own glyph.
        for event in events {
            suppressionController.markSynthetic(event)
        }
        suppressionController.registerSyntheticInsertion(expectedKeyDownCount: plan.totalKeyDownCount)
        for event in events {
            event.post(tap: .cghidEventTap)
        }

        lastErrorMessage = nil
        CotabbyLogger.suggestion.debug(
            "Replaced \(plan.backspaceCount) unit(s) with \(plan.insertUTF16.count)-unit text via synthetic keystrokes"
        )
        return true
    }

    /// Runs `InsertionTargetRevalidation` against a fresh observation, recording why when it refuses.
    /// The observation costs one system-wide focused-element read (bounded by AXHelper's poll
    /// messaging timeout), which is small next to the full capture `refreshIfStale` already runs on
    /// accept, and it is the only read that can see a focus change the snapshot predates.
    private func isStillFocused(_ target: InsertionTarget, operation: String) -> Bool {
        let observation = insertionTargetObservationProvider()
        switch InsertionTargetRevalidation.verdict(target: target, observation: observation) {
        case .proceed:
            return true
        case let .abort(reason):
            lastErrorMessage = reason
            CotabbyLogger.suggestion.info(
                "Synthetic \(operation) aborted before posting",
                metadata: [
                    "reason": .string(reason),
                    "target_bundle_id": .string(target.bundleIdentifier),
                    "focused_bundle_id": .string(observation.focusedBundleIdentifier ?? "unknown"),
                    "secure_input": .stringConvertible(observation.isSecureEventInputEnabled)
                ]
            )
            return false
        }
    }

    /// Live inputs for `InsertionTargetRevalidation`. The focused element comes from the same
    /// system-wide query `FocusTracker` starts from, and its owner pid is read the same way
    /// (`AXUIElementGetPid`), so a field the tracker validated compares equal to itself here.
    static func observeLiveInsertionTarget() -> InsertionTargetObservation {
        let frontmost = NSWorkspace.shared.frontmostApplication
        var focusedProcessIdentifier: pid_t?
        if let element = AXHelper.focusedElement() {
            var pid: pid_t = 0
            if AXUIElementGetPid(element, &pid) == .success, pid > 0 {
                focusedProcessIdentifier = pid
            }
        }
        return InsertionTargetObservation(
            isSecureEventInputEnabled: IsSecureEventInputEnabled(),
            focusedProcessIdentifier: focusedProcessIdentifier,
            focusedBundleIdentifier: focusedProcessIdentifier.flatMap {
                NSRunningApplication(processIdentifier: $0)?.bundleIdentifier
            },
            frontmostProcessIdentifier: frontmost?.processIdentifier,
            frontmostBundleIdentifier: frontmost?.bundleIdentifier,
            keyDownCount: KeyboardStateReader.keyDownCount
        )
    }

    /// Commits `text` by placing it on the pasteboard and synthesizing Cmd-V, then restoring the
    /// user's clipboard shortly after. Returns false (having already restored the clipboard) if any
    /// synthetic event could not be created, so the caller falls back to keystroke insertion. The
    /// Cmd-V is tagged synthetic the same way `insert(_:into:)` tags its keydown so the consuming tap
    /// ignores it.
    private func insertViaPaste(_ text: String) -> Bool {
        let pasteboard = NSPasteboard.general
        // Snapshot the user's clipboard only when no restore is already pending. If one is (an
        // overlapping paste), the pasteboard currently holds our previous completion, so re-snapshotting
        // would save that and leak it back to the user; reuse the already-saved real clipboard.
        if pendingPasteboardRestore == nil {
            savedClipboardForRestore = Self.snapshotPasteboard(pasteboard)
        }
        let saved = savedClipboardForRestore ?? []

        pasteboard.clearContents()
        guard pasteboard.writeObjects([Self.completionPasteboardItem(for: text)]) else {
            pendingPasteboardRestore?.cancel()
            Self.restorePasteboard(saved, to: pasteboard)
            clearPendingPasteboardRestore()
            return false
        }
        let expectedChangeCount = pasteboard.changeCount

        // Preferred trigger: press the host's real Edit > Paste menu item via Accessibility. No key
        // event exists, so neither an active IME nor the HID modifier state machine can interfere.
        // Synthetic Cmd-V is the fallback, and it has a real failure mode this path avoids: observed
        // on-device, Cmd-V posted source-nil at the HID tap had its Command flag stripped (only Tab is
        // physically down during an accept), and re-posting at the annotated session tap with a
        // session source still never pasted in Chrome. The menu press drives the same paste command
        // those key events would have reached, one IPC hop earlier.
        if pressPasteMenuItem() {
            CotabbyLogger.suggestion.debug("Paste committed via Edit > Paste menu press")
        } else {
            // Fallback synthetic Cmd-V: session source + annotated session tap so the event's own
            // `.maskCommand` flag survives (the HID tap merges flags with live hardware state). The
            // suppression filter keeps the physically held accept key from interleaving during the post.
            let source = CGEventSource(stateID: .combinedSessionState)
            source?.setLocalEventsFilterDuringSuppressionState(
                [.permitLocalMouseEvents, .permitSystemDefinedEvents],
                state: .eventSuppressionStateSuppressionInterval
            )
            guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: Self.vKeyCode, keyDown: true),
                  let keyUp = CGEvent(keyboardEventSource: source, virtualKey: Self.vKeyCode, keyDown: false) else {
                pendingPasteboardRestore?.cancel()
                Self.restorePasteboard(saved, to: pasteboard)
                clearPendingPasteboardRestore()
                return false
            }
            keyDown.flags = .maskCommand
            keyUp.flags = .maskCommand
            suppressionController.markSynthetic(keyDown)
            suppressionController.markSynthetic(keyUp)
            suppressionController.registerSyntheticInsertion(expectedKeyDownCount: 1)
            keyDown.post(tap: .cgAnnotatedSessionEventTap)
            keyUp.post(tap: .cgAnnotatedSessionEventTap)
            CotabbyLogger.suggestion.debug("Paste committed via synthetic Cmd-V (no Paste menu item found)")
        }

        // Give the host time to service Cmd-V, then hand the clipboard back, but only if our completion
        // is still the thing on it. If the user copied something during the window, `changeCount`
        // advanced and we leave their new clipboard alone. An overlapping paste cancels this restore
        // and reschedules one for the same saved clipboard.
        pendingPasteboardRestore?.cancel()
        let restore = DispatchWorkItem { [weak self] in
            if NSPasteboard.general.changeCount == expectedChangeCount {
                Self.restorePasteboard(saved, to: NSPasteboard.general)
            }
            self?.clearPendingPasteboardRestore()
        }
        pendingPasteboardRestore = restore
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pasteboardRestoreDelay, execute: restore)
        return true
    }

    /// Presses the focused app's Edit > Paste menu item via Accessibility. The owning app is resolved
    /// from the focused element (not the frontmost app) so accessory panels that hold focus without
    /// frontmost status still target the right process. The located item is cached per pid; a cached
    /// press that fails (menu rebuilt, app relaunched into the same pid) evicts and re-walks once.
    private func pressPasteMenuItem() -> Bool {
        guard let focusedElement = AXHelper.focusedElement(),
              let application = AXHelper.owningApplication(of: focusedElement) else {
            return false
        }
        let pid = application.processIdentifier
        if let cached = cachedPasteMenuItems[pid] {
            if AXUIElementPerformAction(cached, kAXPressAction as CFString) == .success {
                return true
            }
            cachedPasteMenuItems[pid] = nil
        }
        guard let item = AXHelper.pasteMenuItem(forApplicationPID: pid),
              AXUIElementPerformAction(item, kAXPressAction as CFString) == .success else {
            return false
        }
        cachedPasteMenuItems[pid] = item
        return true
    }

    /// Clears the in-flight paste-restore bookkeeping once a restore has run (or been abandoned on a
    /// failure path), so the next paste snapshots the user's real clipboard afresh.
    private func clearPendingPasteboardRestore() {
        pendingPasteboardRestore = nil
        savedClipboardForRestore = nil
    }

    /// The pasteboard item that carries a completion for the paste insert. Besides the text it carries
    /// the nspasteboard.org transient and concealed markers, so clipboard managers do not record the
    /// completion into their history during the restore window, and Cotabby's own clipboard context
    /// (`ClipboardContextProvider`) never reads its completion back as something the user copied.
    static func completionPasteboardItem(for text: String) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        // Readers test for the marker's presence; its data is ignored, so an empty value is enough.
        for marker in ClipboardPrivacyPolicy.markersForCotabbyPasteWrites {
            item.setData(Data(), forType: NSPasteboard.PasteboardType(marker))
        }
        return item
    }

    /// Captures every representation of every pasteboard item, in declared order, so the user's
    /// clipboard can be restored exactly, not just its plain-text form.
    private static func snapshotPasteboard(_ pasteboard: NSPasteboard) -> [PasteboardItemSnapshot] {
        (pasteboard.pasteboardItems ?? []).map { item in
            // One read per type: a promised (lazy) representation can be costly for the owning app
            // to produce, so it is not asked for twice.
            item.types.compactMap { type in
                item.data(forType: type).map { (type: type, data: $0) }
            }
        }
    }

    private static func restorePasteboard(
        _ snapshot: [PasteboardItemSnapshot],
        to pasteboard: NSPasteboard
    ) {
        pasteboard.clearContents()
        guard !snapshot.isEmpty else { return }
        let items = snapshot.map { representations -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for representation in representations {
                item.setData(representation.data, forType: representation.type)
            }
            return item
        }
        pasteboard.writeObjects(items)
    }
}

/// The synthetic key plan for a replace operation, kept pure so the accounting (how many backspaces,
/// how many suppression tokens) is unit testable without allocating CoreGraphics events. App-hosted
/// macOS tests can crash in CGEvent allocation/teardown, so the value-level math lives here.
struct SyntheticReplacePlan: Equatable {
    let backspaceCount: Int
    let insertUTF16: [UInt16]

    /// Number of keydown events the observer tap will see, and therefore the number of suppression
    /// tokens to arm. The Unicode insertion is a single keydown regardless of how many UTF-16 units
    /// it carries; keyups are a different event type and are not counted.
    var totalKeyDownCount: Int {
        backspaceCount + (insertUTF16.isEmpty ? 0 : 1)
    }

    var isNoop: Bool {
        backspaceCount == 0 && insertUTF16.isEmpty
    }
}

enum SyntheticReplacePlanner {
    static func plan(deletingUTF16Count: Int, text: String) -> SyntheticReplacePlan {
        let normalized = text.replacingOccurrences(of: "\r", with: "")
        return SyntheticReplacePlan(
            backspaceCount: max(deletingUTF16Count, 0),
            insertUTF16: Array(normalized.utf16)
        )
    }
}

extension SuggestionInserter: SuggestionInserting {}
extension SuggestionInserter: InlineCommandTextInserting {}
