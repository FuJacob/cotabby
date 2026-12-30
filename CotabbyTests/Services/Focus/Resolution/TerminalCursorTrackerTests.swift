import CoreGraphics
import XCTest
@testable import Cotabby

/// `TerminalCursorTracker` against a scripted terminal that behaves like Ghostty: its screen changes
/// with every key, its Accessibility text is a copy up to half a second old, and time passes only when
/// the tracker waits or a test says so. The tracker is `@MainActor`, so instances are kept through
/// `TestLifetime`.
@MainActor
final class TerminalCursorTrackerTests: XCTestCase {
    private static let ghostty = "com.mitchellh.ghostty"

    @MainActor
    private final class Terminal {
        var now: TimeInterval = 100
        /// What is on screen and what the shell has on its line; the cursor is at its end.
        var screen = "TOKEN=abc123\n$ "
        var textArea = TerminalTextArea(processIdentifier: 42, elementIdentity: "tab-1", frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        var isTurnedOn = true
        var hasFocus = true
        var isSecureInputOn = false
        var lastPointerInputAt: TimeInterval = 0
        /// What the capture shows; nil is a cursor blinked off or not found.
        var cursorColumn: (Terminal) -> Int? = { $0.currentLine.count % 80 }

        /// Run while the window to capture is looked up, and right after the picture was taken.
        var duringCapture: (Terminal) -> Void = { _ in }
        var afterCapture: (Terminal) -> Void = { _ in }

        var captures: [TimeInterval] = []
        var textReads = 0
        var otherQueries = 0
        var confirmations = 0
        /// The caret of the last resolve, as the snapshot would carry it.
        var caret: TerminalCaret?
        var carets: [String] = []
        /// Things that happen while the tracker waits, in order of time.
        var script: [(at: TimeInterval, action: @MainActor () -> Void)] = []
        unowned var tracker: TerminalCursorTracker!

        var currentLine: String { screen.components(separatedBy: "\n").last ?? "" }

        /// Ghostty's `cachedScreenContents`: made on a read, good for 500 ms.
        private var copy: (text: String, madeAt: TimeInterval)?
        private var accessibilityText: String {
            textReads += 1
            if let copy, now - copy.madeAt < 0.5 { return copy.text }
            copy = (screen, now)
            return screen
        }

        func resolve() {
            guard hasFocus, tracker.isEnabled else { return }
            caret = tracker.caret(in: textArea, text: TerminalTextReader(
                characterCount: { [unowned self] in accessibilityText.count },
                string: { [unowned self] range in
                    let text = accessibilityText
                    return Range(range, in: text).map { String(text[$0]) }
                }
            ))
            guard let caret else { return }
            carets.append(caret.text)
            // The one promise everything else rests on: a caret is never on text the screen has left.
            XCTAssertEqual("$ " + caret.text, currentLine, "a caret on a stale line at \(now)")
        }

        func pass(_ seconds: TimeInterval) {
            let end = now + seconds
            while let next = script.first, next.at <= end {
                script.removeFirst()
                now = max(now, next.at)
                next.action()
            }
            now = max(now, end)
        }

        func type(_ text: String, into bundleIdentifier: String = TerminalCursorTrackerTests.ghostty) {
            for character in text {
                tracker.noteKey(
                    CapturedInputEvent(kind: .textMutation, keyCode: 0, characters: String(character), flags: []),
                    bundleIdentifier: bundleIdentifier
                )
                screen.append(character)
            }
        }

        func press(_ kind: CapturedInputEvent.Kind, keyCode: CGKeyCode) {
            tracker.noteKey(
                CapturedInputEvent(kind: kind, keyCode: keyCode, characters: "", flags: []),
                bundleIdentifier: TerminalCursorTrackerTests.ghostty
            )
        }
    }

    private func makeTerminal() -> Terminal {
        let terminal = TestLifetime.retain(Terminal())
        let tracker = TestLifetime.retain(TerminalCursorTracker(
            isTurnedOn: { terminal.isTurnedOn },
            now: { terminal.now },
            wait: { seconds in
                terminal.pass(seconds)
                await Task.yield()
            },
            isSecureInputOn: { terminal.otherQueries += 1; return terminal.isSecureInputOn },
            secondsSincePointerInput: { terminal.otherQueries += 1; return terminal.now - terminal.lastPointerInputAt },
            measure: { textArea, isWanted in
                terminal.duringCapture(terminal)
                guard isWanted() else { return .failure(.init(reason: "no-longer-wanted", isLasting: true)) }
                terminal.captures.append(terminal.now)
                terminal.afterCapture(terminal)
                guard let column = terminal.cursorColumn(terminal) else { return .failure(.init(reason: "cursor-not-found")) }
                return .success(TerminalCursorSighting(
                    cell: TerminalCursorCell(column: column, columns: 80, rowsAboveLastInk: 0),
                    caretRect: CGRect(x: textArea.frame.minX + CGFloat(column) * 8, y: 20, width: 0, height: 18), cellWidth: 8
                ))
            }
        ))
        terminal.tracker = tracker
        tracker.refreshFocus = { terminal.resolve() }
        tracker.onCaretConfirmed = { terminal.confirmations += 1 }
        return terminal
    }

    /// Lets the tracker's task run until it has nothing left to do. Its waits return at once here, so a
    /// fixed number of turns of the main actor is plenty.
    private func settle() async {
        for _ in 0..<60 { await Task.yield() }
    }

    // MARK: - Finding the caret

    func test_aPauseInTypingGivesWhatWasTypedAndNothingElse() async throws {
        let terminal = makeTerminal()
        terminal.type("git che")
        await settle()

        let caret = try XCTUnwrap(terminal.caret)
        XCTAssertEqual(caret.text, "git che")
        XCTAssertEqual(caret.caretRect.minX, 72)
        XCTAssertEqual(terminal.confirmations, 1)
        XCTAssertEqual(terminal.captures.count, 1)
        XCTAssertLessThan(terminal.now, 100.8, "a short pause")
    }

    func test_aBlinkedOffCursorIsLookedForOnceMore() async {
        let terminal = makeTerminal()
        terminal.cursorColumn = { $0.captures.count == 1 ? nil : $0.currentLine.count }
        terminal.type("git che")
        await settle()
        XCTAssertEqual(terminal.caret?.text, "git che")
        XCTAssertEqual(terminal.captures.count, 2)
    }

    func test_aCursorInTheWrongPlaceIsNotBelieved() async {
        for wrongColumn in [0, 1, 8, 10, 40] {
            let terminal = makeTerminal()
            terminal.cursorColumn = { _ in wrongColumn }
            terminal.type("git che")
            await settle()
            XCTAssertNil(terminal.caret, "column \(wrongColumn)")
            XCTAssertEqual(terminal.confirmations, 0)
        }
    }

    // MARK: - Stale text

    /// `git |s` read as "git " must never be completed: "status" would make it `git sstatus`.
    func test_gitSIsNeverReadAsGit() async {
        let terminal = makeTerminal()
        terminal.type("git ")
        await settle()
        XCTAssertEqual(terminal.caret?.text, "git ")

        // A poll makes the terminal copy its text as "git ", then the key lands. Every resolve in the
        // next half second would still read that copy.
        terminal.pass(1)
        terminal.resolve()
        terminal.carets = []
        for delay in stride(from: 0.02, to: 0.5, by: 0.04) {
            terminal.script.append((terminal.now + delay, { [unowned terminal] in
                terminal.resolve()
                XCTAssertNil(terminal.caret, "\(delay) s after the key")
            }))
        }
        terminal.type("s")
        terminal.resolve()
        XCTAssertNil(terminal.caret, "withdrawn with the key itself")
        await settle()
        XCTAssertEqual(Set(terminal.carets), ["git s"])
    }

    /// The two event taps are served in no fixed order, so the accept tap may handle Tab while the `s`
    /// before it still waits at the observer. The accept tap saw that `s` too, and that is enough.
    func test_aKeyKnownOnlyToTheAcceptTapAlreadyWithdrawsTheCaret() async {
        let terminal = makeTerminal()
        terminal.type("git ")
        await settle()
        XCTAssertEqual(terminal.caret?.text, "git ")

        terminal.tracker.noteKeyArriving()
        terminal.resolve()
        XCTAssertNil(terminal.caret, "an accept now reads the line again and finds no caret")

        terminal.type("s")
        await settle()
        XCTAssertEqual(terminal.caret?.text, "git s", "the key is counted once")
    }

    /// Any rhythm of typing, with the resolver polling all along. `Terminal.resolve` checks the promise.
    func test_noCaretIsEverOnAnOldLineHoweverTheUserTypes() async {
        for seed in UInt64(1)...20 {
            var random = seed &* 6_364_136_223_846_793_005 &+ 1
            func next(_ range: ClosedRange<Double>) -> Double {
                random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return range.lowerBound + Double(random >> 40) / Double(UInt64(1) << 24) * (range.upperBound - range.lowerBound)
            }
            let terminal = makeTerminal()
            var key = terminal.now
            var events: [(at: TimeInterval, action: @MainActor () -> Void)] = []
            for character in "git status --short" {
                key += next(0.03...1.4)
                events.append((key, { [unowned terminal] in terminal.type(String(character)) }))
            }
            for poll in stride(from: terminal.now, to: key + 2, by: 0.08) {
                events.append((poll, { [unowned terminal] in terminal.resolve() }))
            }
            terminal.script = events.sorted { $0.at < $1.at }
            while let next = terminal.script.first {
                terminal.pass(max(0, next.at - terminal.now))
                await settle()
            }
            await settle()
            XCTAssertEqual(terminal.caret?.text, "git status --short", "seed \(seed)")
        }
    }

    // MARK: - Withdrawing

    func test_anyChangeWithdrawsTheCaret() async {
        let changes: [(String, @MainActor (Terminal) -> Void)] = [
            ("a letter", { $0.type("x") }),
            ("an arrow key", { $0.press(.navigation, keyCode: 123) }),
            ("Return", { $0.press(.dismissal, keyCode: 36) }),
            ("a click", { $0.lastPointerInputAt = $0.now }),
            ("output", { $0.screen += "\nBuild finished"; $0.pass(0.6) }),
            ("a line rewritten to the same length", { $0.screen = "TOKEN=abc123\n$ git log"; $0.pass(0.6) }),
            ("another tab", { terminal in
                terminal.textArea = TerminalTextArea(
                    processIdentifier: 42, elementIdentity: "tab-2", frame: terminal.textArea.frame
                )
            }),
            ("a resized window", { terminal in
                terminal.textArea = TerminalTextArea(
                    processIdentifier: 42, elementIdentity: "tab-1", frame: CGRect(x: 0, y: 0, width: 700, height: 600)
                )
            }),
            ("a password prompt", { $0.isSecureInputOn = true }),
            ("a key typed under another app's name", { $0.type("x", into: "com.apple.Safari") })
        ]
        for (name, change) in changes {
            let terminal = makeTerminal()
            terminal.type("git che")
            await settle()
            XCTAssertNotNil(terminal.caret, name)
            terminal.pass(1)
            change(terminal)
            terminal.caret = nil
            terminal.resolve()
            XCTAssertNil(terminal.caret, name)
        }
    }

    func test_anInsertedSuggestionHasToBeReadBackFirst() async {
        let terminal = makeTerminal()
        terminal.type("git ")
        await settle()
        terminal.pass(1)
        terminal.resolve()

        terminal.tracker.noteInserted("status")
        terminal.resolve()
        XCTAssertNil(terminal.caret, "the text still ends in \"git \"")
        terminal.screen += "status"
        await settle()
        XCTAssertEqual(terminal.caret?.text, "git status")
        XCTAssertEqual(terminal.confirmations, 2)
    }

    // MARK: - Cost

    func test_turningItOffDropsWhatWasTypedBefore() async {
        let terminal = makeTerminal()
        terminal.type("git")
        await settle()
        XCTAssertEqual(terminal.captures.count, 1)

        terminal.isTurnedOn = false
        terminal.type("x")
        terminal.isTurnedOn = true
        terminal.type("s")
        await settle()
        XCTAssertEqual(terminal.captures.count, 1, "one letter identifies no line, and the older ones are gone")
    }

    /// Suggestions are paused, the user goes back one character, and suggestions resume. The text is the
    /// same as before, so only the forgotten line keeps the old caret from being used again.
    func test_aCaretDoesNotSurviveAKeyWhilePaused() async {
        let terminal = makeTerminal()
        terminal.type("git che")
        await settle()
        XCTAssertNotNil(terminal.caret)

        terminal.isTurnedOn = false
        terminal.press(.other, keyCode: 0)
        terminal.isTurnedOn = true
        terminal.caret = nil
        terminal.resolve()
        XCTAssertNil(terminal.caret)
        terminal.type("ck")
        await settle()
        XCTAssertNil(terminal.caret, "what was typed before the pause no longer counts")
    }

    func test_turnedOffNothingRuns() async {
        let terminal = makeTerminal()
        terminal.isTurnedOn = false
        terminal.type("git che")
        terminal.tracker.noteInserted("ckout")
        await settle()
        XCTAssertFalse(terminal.tracker.isEnabled)
        XCTAssertEqual([terminal.captures.count, terminal.textReads, terminal.otherQueries], [0, 0, 0])
        XCTAssertEqual(terminal.now, 100, "nothing even waits")
    }

    func test_focusAndOutputWithoutTypingAreNeverCaptured() async {
        let terminal = makeTerminal()
        for index in 0..<600 {
            terminal.screen += "\nagent output \(index)"
            terminal.pass(0.1)
            terminal.resolve()
            await Task.yield()
        }
        await settle()
        XCTAssertEqual(terminal.captures.count, 0)
        XCTAssertNil(terminal.caret)
    }

    func test_typingWithoutPausesIsNeverCaptured() async {
        let terminal = makeTerminal()
        for _ in 0..<100 {
            terminal.type("ab ")
            terminal.pass(0.1)
            // The pause's task is replaced before it gets to run its first wait to the end.
        }
        await settle()
        XCTAssertLessThanOrEqual(terminal.captures.count, 1, "one, for the pause at the end")
    }

    func test_leavingTheTerminalBeforeTheCaptureTakesNone() async {
        let terminal = makeTerminal()
        // The tracker has to know the text area, or it takes no picture whether or not the user left.
        terminal.resolve()
        terminal.type("git che")
        terminal.hasFocus = false
        await settle()
        XCTAssertEqual(terminal.captures.count, 0)
    }

    /// Looking up the window takes a while, and so does the picture.
    func test_aCaptureInFlightIsDroppedWhenItIsNoLongerWanted() async {
        let ends: [(String, (Terminal) -> Void)] = [
            ("turned off", { $0.isTurnedOn = false }), ("a password prompt", { $0.isSecureInputOn = true }),
            ("another app", { $0.hasFocus = false }),
            ("another tab", { $0.textArea = TerminalTextArea(processIdentifier: 42, elementIdentity: "tab-2", frame: $0.textArea.frame) })
        ]
        for (name, end) in ends {
            let early = makeTerminal()
            early.duringCapture = end
            early.type("git che")
            await settle()
            XCTAssertEqual(early.captures.count, 0, name)

            let late = makeTerminal()
            late.afterCapture = end
            late.type("git che")
            await settle()
            XCTAssertEqual(late.captures.count, 1, name)
            XCTAssertEqual(late.confirmations, 0, name)
            XCTAssertNil(late.caret, name)
        }
    }

    /// An emoji or macro capture was open when the caret was found, and has closed by itself since.
    func test_aCaretIsAnnouncedAgainOnlyWhileItIsGood() async {
        let terminal = makeTerminal()
        terminal.tracker.announceCaretAgain()
        XCTAssertEqual(terminal.confirmations, 0, "there is none yet")

        terminal.type("git che")
        await settle()
        terminal.pass(1)
        terminal.tracker.announceCaretAgain()
        XCTAssertEqual(terminal.confirmations, 2)

        terminal.screen += "\nBuild finished"
        terminal.pass(0.6)
        terminal.tracker.announceCaretAgain()
        XCTAssertEqual(terminal.confirmations, 2, "the line has moved")
    }

    func test_noCaptureAtAPasswordPrompt() async {
        let terminal = makeTerminal()
        terminal.isSecureInputOn = true
        terminal.type("secret")
        await settle()
        XCTAssertEqual(terminal.captures.count, 0)
        XCTAssertNil(terminal.caret)
    }
}
