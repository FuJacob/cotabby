import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Logging

/// File overview:
/// Finds the caret of a terminal whose Accessibility element reports none (Ghostty, see
/// `TerminalAppDetector.reportsNoCursor`), and publishes it only while it is certain.
///
/// The terminal gives two half answers. Its pixels show the cursor but not the text's offsets, and its
/// Accessibility text holds the line but not the cursor, in a copy up to half a second old. A caret is
/// one capture matched to one read of the text, both made after the last key, and confirmed by what
/// the user typed:
///
///     key ──► withdraw ──► pause ──► capture ──► text is current ──► read, match, confirm ──► publish
///      ▲                                                                                         │
///      └──────────────────── any key, click, scroll or change of the text ◄──────────────────────┘
///
/// The rules are pure values this type only drives: `TerminalCursorSchedule` says when,
/// `TerminalTypedRun` is the proof, `TerminalScreenTextMapper` finds the line. What is left here is
/// the waiting and the state between two polls.
///
/// Why a service of its own: the resolver is a synchronous, value-typed reduction of one AX poll,
/// while a measurement is async and must outlive the poll that made it possible.
///
/// Owned by `CotabbyAppEnvironment` for the app's lifetime and handed to `FocusSnapshotResolver`
/// through `FocusTrackingModel`/`FocusTracker` as a `TerminalCaretProviding`. With the setting off it
/// keeps nothing and does nothing. Neither pixels nor typed text are stored or logged.
@MainActor
final class TerminalCursorTracker: TerminalCaretProviding {
    /// Asks focus tracking to resolve again, which calls `caret(in:text:)` if the terminal has focus.
    var refreshFocus: () -> Void = {}
    /// A caret was just published. A caret appearing is not an edit, so nothing else would tell the
    /// suggestion pipeline that there is now a line to complete.
    var onCaretConfirmed: () -> Void = {}

    /// The second argument says whether the picture is still wanted, to be asked right before it is taken.
    typealias Measure = @MainActor (TerminalTextArea, @MainActor () -> Bool) async
        -> Result<TerminalCursorSighting, TerminalCursorFailure>

    private let isTurnedOn: () -> Bool
    /// Monotonic seconds (system uptime).
    private let now: () -> TimeInterval
    private let wait: @MainActor (TimeInterval) async -> Void
    /// Whether an app holds secure event input. Ghostty turns it on while a local program waits for a
    /// password (`macos-auto-secure-input`, on by default). A local query, no Accessibility call.
    private let isSecureInputOn: () -> Bool
    /// Seconds since the last click or scroll anywhere. Clicks can move the cursor or paste, scrolling
    /// moves the screen under the caret, and neither passes through the keyboard path.
    private let secondsSincePointerInput: () -> TimeInterval
    /// Captures one text area and finds its cursor. Injected so tests can answer without a screen.
    private let measure: Measure

    private var textArea: TerminalTextArea?
    private var typedRun = TerminalTypedRun()
    private var schedule = TerminalCursorSchedule()
    /// A cursor found since the last input, waiting for text that is certain to be as new.
    private var sighting: TerminalCursorSighting?
    private var published: Published?
    /// Whether the last answer given to the resolver was a caret, so a withdrawn one is taken out of
    /// the published snapshot without waiting for the next poll.
    private var snapshotHoldsCaret = false
    private var wasAsked = false
    private var pause: Task<Void, Never>?

    /// A caret together with the text it was confirmed on, from the line's start to the end of the
    /// screen. The caret is good for exactly this text.
    private struct Published {
        let caret: TerminalCaret
        let characterCount: Int
        let range: NSRange
        let text: String
    }

    init(
        isTurnedOn: @escaping () -> Bool,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        wait: @escaping @MainActor (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
        isSecureInputOn: @escaping () -> Bool = { IsSecureEventInputEnabled() },
        secondsSincePointerInput: @escaping () -> TimeInterval = { TerminalCursorTracker.systemSecondsSincePointerInput() },
        measure: @escaping Measure = { await TerminalCursorCapture.measure($0, isWanted: $1) }
    ) {
        self.isTurnedOn = isTurnedOn
        self.now = now
        self.wait = wait
        self.isSecureInputOn = isSecureInputOn
        self.secondsSincePointerInput = secondsSincePointerInput
        self.measure = measure
    }

    // MARK: - Input

    /// A key the focused app is about to receive. Called before the suggestion pipeline sees it, so
    /// from here on nothing can be accepted against the line as it was.
    ///
    /// `bundleIdentifier` is the focused app as of the last poll. A key seen under another app ends
    /// everything known: focus may already be back in the terminal with the poll still to come.
    func noteKey(_ event: CapturedInputEvent, bundleIdentifier: String?) {
        // Also when the setting was just turned off: nothing typed before that is kept.
        guard isEnabled, TerminalAppDetector.reportsNoCursor(bundleIdentifier: bundleIdentifier) else { return forget() }
        noteInput(TerminalTypedRun.edit(
            isTextMutation: event.kind == .textMutation, keyCode: event.keyCode,
            characters: event.characters, flags: event.flags
        ))
    }

    /// A key is on its way to the terminal, but what it was arrives separately through `noteKey`,
    /// possibly after the next accept. The caret goes now; the typed run is left for `noteKey`.
    func noteKeyArriving() {
        withdraw()
    }

    /// Text Cotabby itself put on the line. It moved the cursor like typing does, so the next caret
    /// needs its own capture, and the line must then end with this text.
    func noteInserted(_ text: String) {
        guard isEnabled else { return }
        noteInput(TerminalTypedRun.edit(inserting: text))
    }

    private func noteInput(_ edit: TerminalTypedRun.Edit) {
        forgetIfPointerWasUsed()
        withdraw()
        typedRun.apply(edit)
        schedule.noteInput(at: now(), owesCapture: typedRun.identifiesLine)
        pause?.cancel()
        // `Task { }` inherits this type's main-actor isolation; only the waits and the capture leave it.
        pause = Task { [weak self] in await self?.followPause() }
    }

    /// Announces a caret that is still good once more, for when nobody could act on it the first time.
    func announceCaretAgain() {
        guard published != nil else { return }
        refreshFocus()
        if published != nil { onCaretConfirmed() }
    }

    // MARK: - Resolver

    var isEnabled: Bool { isTurnedOn() }

    func caret(in textArea: TerminalTextArea, text: TerminalTextReader) -> TerminalCaret? {
        wasAsked = true
        let caret = currentCaret(in: textArea, text: text)
        snapshotHoldsCaret = caret != nil
        return caret
    }

    private func currentCaret(in textArea: TerminalTextArea, text: TerminalTextReader) -> TerminalCaret? {
        // At a password prompt neither look at the screen nor offer a caret to complete at.
        guard isEnabled, !isSecureInputOn() else {
            forget()
            return nil
        }
        if let known = self.textArea, known != textArea { forget() }
        self.textArea = textArea
        forgetIfPointerWasUsed()

        if let published {
            // Output can arrive with nobody typing. The caret was right for the old text only, and no
            // capture replaces it: the next key does that.
            guard text.characterCount() == published.characterCount,
                  text.string(published.range) == published.text
            else {
                withdraw()
                return nil
            }
            return published.caret
        }
        if let sighting, let textIsCurrentFrom = schedule.textIsCurrentFrom, now() >= textIsCurrentFrom {
            self.sighting = nil
            published = confirm(sighting, text: text)
        }
        return published?.caret
    }

    /// Matches a sighting to the terminal's text. The caller made sure both are newer than the last key.
    private func confirm(_ sighting: TerminalCursorSighting, text: TerminalTextReader) -> Published? {
        guard let count = text.characterCount(),
              let tail = TerminalTextTail.read(characterCount: count, now: now, string: text.string)
        else {
            log("Terminal caret not confirmed", reason: "text-unreadable")
            return nil
        }
        switch TerminalScreenTextMapper.typedText(
            in: tail.text, isCompleteText: tail.isComplete, cursor: sighting.cell, typedRun: typedRun.text
        ) {
        case let .failure(refusal):
            log("Terminal caret not confirmed", reason: refusal.rawValue)
            return nil
        case let .success(found):
            let range = NSRange(location: tail.range.location + found.lineStart, length: tail.range.length - found.lineStart)
            let lineToEnd = (tail.text as NSString).substring(from: found.lineStart)
            // The terminal may have renewed its copy of the text between the reads above.
            guard text.characterCount() == count, text.string(range) == lineToEnd else {
                log("Terminal caret not confirmed", reason: "text-changed")
                return nil
            }
            return Published(
                caret: TerminalCaret(text: found.text, caretRect: sighting.caretRect, cellWidth: sighting.cellWidth),
                characterCount: count, range: range, text: lineToEnd
            )
        }
    }

    // MARK: - Measuring

    /// Follows one pause in typing to a caret or to nothing. Every input replaces the task running
    /// this, so past each `await` a cancelled task means the user has moved on.
    private func followPause() async {
        if snapshotHoldsCaret { refreshFocus() }
        while let captureAt = schedule.nextCaptureAt {
            await wait(max(0, captureAt - now()))
            guard !Task.isCancelled, let textArea = textAreaStillFocused() else { return }

            schedule.noteCapture(at: now())
            // A password prompt, another app or tab, or the setting being turned off can fall into the
            // capture itself. One that comes after the picture is noticed by the refresh before anything
            // is published.
            let isWanted = { [weak self] in
                guard let self, !Task.isCancelled, self.isEnabled, !self.isSecureInputOn() else { return false }
                return self.textAreaStillFocused() != nil
            }
            let outcome = await measure(textArea, isWanted)
            guard !Task.isCancelled else { return }
            switch outcome {
            case let .success(found):
                if await publishOnceTextIsCurrent(found) { return }
            case let .failure(failure):
                log("Terminal cursor not found", reason: failure.reason)
                if failure.isLasting { return }
            }
        }
    }

    /// Resolving again right before the capture says whether the terminal still has focus, and forgets
    /// the line if a password prompt or a click came in between.
    private func textAreaStillFocused() -> TerminalTextArea? {
        wasAsked = false
        refreshFocus()
        if !wasAsked { forget() }
        // `forget()`, here or in the resolver's call, also cancels the task asking.
        return Task.isCancelled ? nil : textArea
    }

    /// True when a caret was published, or when the user moved on while this waited.
    private func publishOnceTextIsCurrent(_ found: TerminalCursorSighting) async -> Bool {
        sighting = found
        await wait(max(0, (schedule.textIsCurrentFrom ?? 0) - now()))
        guard !Task.isCancelled else { return true }
        // Resolving calls `caret(in:text:)`, which confirms the sighting now that the time has come.
        refreshFocus()
        guard !Task.isCancelled else { return true }
        guard published != nil else { return false }
        onCaretConfirmed()
        return true
    }

    // MARK: - Forgetting

    /// The caret no longer holds, but the typed text still describes the line.
    private func withdraw() {
        published = nil
        sighting = nil
    }

    /// Nothing known about the line holds any more.
    private func forget() {
        withdraw()
        typedRun = TerminalTypedRun()
        schedule.cancel()
        pause?.cancel()
        textArea = nil
    }

    private func forgetIfPointerWasUsed() {
        guard let lastInputAt = schedule.lastInputAt, now() - secondsSincePointerInput() > lastInputAt else { return }
        let area = textArea
        forget()
        textArea = area
    }

    private func log(_ message: Logger.Message, reason: String) {
        CotabbyLogger.focus.debug(message, metadata: ["stage": .string("terminal-cursor"), "reason": .string(reason)])
    }

    /// `CGEventSource` reports the session's idle times without any extra permission.
    private nonisolated static func systemSecondsSincePointerInput() -> TimeInterval {
        [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
            .map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }
            .min() ?? .infinity
    }
}
