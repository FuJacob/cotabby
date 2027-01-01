import XCTest
@testable import Cotabby

@MainActor
final class SetupTryItScriptTests: XCTestCase {
    private let start = "Thanks for the update. I'll"

    // MARK: - Accepting

    func test_eachPressTakesTheNextWord() {
        var script = SetupTryItScript()
        XCTAssertEqual(press(&script, at: 0), " have")
        XCTAssertEqual(script.typed, start + " have")
        XCTAssertEqual(script.remaining, " the draft ready by Friday")
        XCTAssertTrue(script.hasAccepted)
        XCTAssertTrue(script.isRunning)
    }

    func test_pressingToTheEndEndsTheScript() {
        var script = SetupTryItScript()
        var presses = 0
        while press(&script, at: TimeInterval(presses)) != nil { presses += 1 }
        XCTAssertEqual(presses, 6)
        XCTAssertEqual(script.typed, start + " have the draft ready by Friday")
        XCTAssertFalse(script.isRunning)
        XCTAssertFalse(script.hasDeparted)
    }

    func test_acceptAllTakesWhatIsLeft() {
        var script = SetupTryItScript()
        _ = press(&script, at: 0)
        XCTAssertEqual(script.acceptAll(), " the draft ready by Friday")
        XCTAssertFalse(script.isRunning)
        XCTAssertNil(script.acceptAll())
        XCTAssertNil(press(&script, at: 5))
    }

    func test_aPhraseIsTheWholeSuggestion() {
        var script = SetupTryItScript()
        XCTAssertEqual(
            script.acceptNext(.phrase, at: 0, isRepeat: false, doubleTapTakesAll: false), SetupTryItScript.suggestion
        )
        XCTAssertFalse(script.isRunning)
    }

    func test_aSpaceFollowsEachWordWhenThatIsTurnedOn() {
        var script = SetupTryItScript()
        XCTAssertEqual(
            script.acceptNext(.word, at: 0, isRepeat: false, doubleTapTakesAll: false, addsSpace: true), " have "
        )
        // Typing the next word at once goes on with the lesson.
        script.textChanged(to: script.typed + "the")
        XCTAssertTrue(script.isRunning)
        XCTAssertEqual(script.acceptAll(addsSpace: true), " draft ready by Friday ")
        XCTAssertEqual(script.typed, start + SetupTryItScript.suggestion + " ")
        XCTAssertFalse(script.isRunning)
    }

    // MARK: - Double tap

    func test_twoQuickPressesTakeEverythingWhenThatIsTheKey() {
        var script = SetupTryItScript()
        XCTAssertEqual(press(&script, at: 1, doubleTap: true), " have")
        XCTAssertEqual(press(&script, at: 1.2, doubleTap: true), " the draft ready by Friday")
        XCTAssertFalse(script.isRunning)
    }

    func test_twoSlowPressesTakeTwoWords() {
        var script = SetupTryItScript()
        _ = press(&script, at: 1, doubleTap: true)
        XCTAssertEqual(press(&script, at: 1.5, doubleTap: true), " the")
    }

    func test_twoQuickPressesTakeTwoWordsWithoutThatKey() {
        var script = SetupTryItScript()
        _ = press(&script, at: 1)
        XCTAssertEqual(press(&script, at: 1.1), " the")
    }

    func test_holdingTheKeyIsNotADoubleTap() {
        var script = SetupTryItScript()
        _ = press(&script, at: 1, doubleTap: true)
        XCTAssertEqual(press(&script, at: 1.1, isRepeat: true, doubleTap: true), " the")
        XCTAssertEqual(press(&script, at: 1.2, doubleTap: true), " draft")
    }

    func test_typingBetweenTwoPressesIsNotADoubleTap() {
        var script = SetupTryItScript()
        _ = press(&script, at: 1, doubleTap: true)
        script.textChanged(to: script.typed + " ")
        XCTAssertEqual(press(&script, at: 1.1, doubleTap: true), "the")
    }

    // MARK: - Typing

    func test_typingTheSuggestionMovesItAlong() {
        var script = SetupTryItScript()
        script.textChanged(to: start + " h")
        XCTAssertTrue(script.isRunning)
        XCTAssertFalse(script.hasAccepted)
        XCTAssertEqual(script.remaining, "ave the draft ready by Friday")
        XCTAssertEqual(press(&script, at: 0), "ave")
    }

    func test_typingAllOfItEndsTheScript() {
        var script = SetupTryItScript()
        script.textChanged(to: start + SetupTryItScript.suggestion)
        XCTAssertFalse(script.isRunning)
        XCTAssertFalse(script.hasDeparted)
        XCTAssertFalse(script.hasAccepted)
    }

    func test_anythingElseEndsTheScriptForGood() {
        for text in ["", "Hello", start + " be", start + "x", String(start.dropLast()), "x" + start,
                     start + SetupTryItScript.suggestion + "!"] {
            var script = SetupTryItScript()
            script.textChanged(to: text)
            XCTAssertTrue(script.hasDeparted, text)
            XCTAssertFalse(script.isRunning, text)
            script.textChanged(to: start)
            XCTAssertFalse(script.isRunning, text)
            XCTAssertNil(press(&script, at: 0), text)
        }
    }

    func test_anUnchangedTextChangesNothing() {
        var script = SetupTryItScript()
        script.textChanged(to: start)
        XCTAssertEqual(script, SetupTryItScript())
    }

    // MARK: - Keys

    func test_theUsersOwnKeysAccept() {
        let keys = keys(accept: .init(keyCode: 49, modifiers: .command, label: "⌘ Space"), all: .unbound)
        XCTAssertEqual(keys.action(keyCode: 49, modifiers: .command), .acceptNext)
        XCTAssertNil(keys.action(keyCode: 49, modifiers: []))
        XCTAssertNil(keys.action(keyCode: 48, modifiers: []))
        XCTAssertNil(keys.acceptAllLabel)
    }

    func test_withoutKeysNothingAccepts() {
        let keys = keys(accept: .unbound, all: .unbound)
        XCTAssertNil(keys.hintLabel)
        XCTAssertNil(keys.action(keyCode: SuggestionSettingsStore.disabledKeyCode, modifiers: []))
    }

    func test_theOtherKeyIsShownWhenOnlyItIsSet() {
        XCTAssertEqual(keys(accept: .unbound, all: .key(.defaultAcceptEntireSuggestion)).hintLabel, "`")
    }

    // MARK: - Helpers

    private func press(
        _ script: inout SetupTryItScript, at time: TimeInterval, isRepeat: Bool = false, doubleTap: Bool = false
    ) -> String? {
        script.acceptNext(.word, at: time, isRepeat: isRepeat, doubleTapTakesAll: doubleTap)
    }

    private func keys(accept: SuggestionShortcutBindingSettings, all: FullAcceptanceShortcut) -> SetupTryItKeys {
        SetupTryItKeys(shortcuts: .init(acceptWord: accept, acceptEntireSuggestion: all))
    }
}
