import XCTest
@testable import Cotabby

/// Pins when Backspace takes an automatic fix back, and everything that must leave the text alone.
/// Each test plays the keys and field contents of one situation against the pure rules.
final class AutomaticCorrectionUndoTests: XCTestCase {
    private typealias Undo = AutomaticCorrectionUndo

    private let restoring = TypoCorrectionReplacement(deletingUTF16Count: 7, replacementText: "cottaby")

    // MARK: - Taking the fix back

    func test_backspaceRightAfterTheFixPutsTheOriginalBack() {
        var undo = shownFix()
        XCTAssertFalse(undo.isWaitingForApp)

        XCTAssertNil(undo.noteKey(.backspace, at: 1))
        XCTAssertTrue(undo.isWaitingForApp)
        observe("I use cottony ", &undo)
        XCTAssertNil(restoration(&undo, "I use cottony "), "the app has not deleted the space yet")

        observe("I use cottony", &undo)
        XCTAssertNil(restoration(&undo, "I use cottony"), "one look could miss a key still on its way")
        XCTAssertEqual(restoration(&undo, "I use cottony"), restoring)
    }

    func test_spaceBehindTheRestoredWordKeepsIt() {
        var undo = restoredFix()
        XCTAssertFalse(undo.isWaitingForApp)
        XCTAssertEqual(undo.noteKey(.space, at: 2), "cottaby")
        XCTAssertNil(undo.noteKey(.space, at: 2), "handed over once")
    }

    /// `.other` includes punctuation, so Backspace and a comma never make a typo permanent.
    func test_anyOtherKeyBehindTheRestoredWordDoesNotKeepIt() {
        for key in [Undo.Key.backspace, .otherDeletion, .text, .other, .commandZ] {
            var undo = restoredFix()
            XCTAssertNil(undo.noteKey(key, at: 2), "\(key)")
            XCTAssertNil(undo.noteKey(.space, at: 2), "\(key)")
        }
    }

    /// Someone who types the space before the app has shown the restored word still means it. The
    /// field has to confirm it, because nothing has shown so far that the app accepted the edit.
    func test_aSpaceBeforeTheRestoredWordShowsLeavesTheDecisionToTheField() {
        var undo = deletedSpace()
        _ = restoration(&undo, "I use cottony")
        XCTAssertNotNil(restoration(&undo, "I use cottony"))
        undo.recordRestoration()

        XCTAssertNil(undo.noteKey(.space, at: 2))
        XCTAssertNil(undo.wordPutBack(in: field("I use cottony ")))
        XCTAssertEqual(undo.wordPutBack(in: field("I use cottaby ")), "cottaby")
    }

    // MARK: - Leaving the text alone

    func test_anyOtherKeyAfterTheFixDisarmsIt() {
        for key in [Undo.Key.space, .text, .other] {
            var undo = shownFix()
            XCTAssertNil(undo.noteKey(key, at: 1))
            XCTAssertNil(undo.noteKey(.backspace, at: 1))
            XCTAssertFalse(undo.isWaitingForApp, "\(key)")
        }
    }

    func test_modifiedBackspaceAndCommandZAreLeftToTheApp() {
        for key in [Undo.Key.otherDeletion, .commandZ] {
            var undo = shownFix()
            XCTAssertNil(undo.noteKey(key, at: 1))
            XCTAssertFalse(undo.isWaitingForApp)
            XCTAssertNil(restoration(&undo, "I use cottony"), "\(key)")
            XCTAssertNil(restoration(&undo, "I use cottony"), "\(key)")
        }
    }

    func test_aFixTheAppHasNotShownIsNeverTakenBack() {
        // Too fast, a late app, and an app that rejected the fix all look like this.
        for text in ["I use cottaby ", "I use ", "I use cotto"] {
            var undo = appliedFix()
            observe(text, &undo)
            XCTAssertNil(undo.noteKey(.backspace, at: 1))
            observe("I use cottony", &undo)
            XCTAssertNil(restoration(&undo, "I use cottony"))
            XCTAssertNil(restoration(&undo, "I use cottony"), text)
        }
    }

    func test_aHeldBackspaceKeepsDeleting() {
        var undo = deletedSpace()
        for _ in 0..<5 {
            XCTAssertNil(restoration(&undo, "I use cottony", isBackspaceHeld: true))
        }
        // The key starts to repeat, which arrives as another Backspace.
        XCTAssertNil(undo.noteKey(.backspace, at: 1.2))
        XCTAssertFalse(undo.isWaitingForApp)
        XCTAssertNil(restoration(&undo, "I use cottony"))
        XCTAssertNil(restoration(&undo, "I use cottony"))
    }

    func test_releasingBackspaceBeforeItRepeatsPutsTheOriginalBack() {
        var undo = deletedSpace()
        XCTAssertNil(restoration(&undo, "I use cottony", isBackspaceHeld: true))
        XCTAssertNil(restoration(&undo, "I use cottony", isBackspaceHeld: true))
        XCTAssertEqual(restoration(&undo, "I use cottony"), restoring)
    }

    func test_aKeyPressedWhileWaitingCancelsTheEdit() {
        for key in [Undo.Key.backspace, .otherDeletion, .commandZ, .space, .text, .other] {
            var undo = deletedSpace()
            _ = restoration(&undo, "I use cottony")
            XCTAssertNil(undo.noteKey(key, at: 1.1))
            XCTAssertNil(restoration(&undo, "I use cottony"), "\(key)")
        }
    }

    func test_aKeyThatHasOnlyReachedTheCounterHoldsTheEditBack() {
        var undo = deletedSpace()
        XCTAssertNil(restoration(&undo, "I use cottony", keyDownCount: 10))
        XCTAssertNil(restoration(&undo, "I use cottony", keyDownCount: 11))
        XCTAssertNil(undo.noteKey(.text, at: 1.1))
        XCTAssertNil(restoration(&undo, "I use cottony", keyDownCount: 11))
    }

    func test_onlyTheExactFieldTextIsEdited() {
        for text in ["I use cotton", "I use cottony.", "I use Cottony", "I use", "I used cottony", "cottony"] {
            var undo = deletedSpace()
            XCTAssertNil(restoration(&undo, text))
            XCTAssertNil(restoration(&undo, text), text)
            observe(text, &undo)
            XCTAssertNil(restoration(&undo, "I use cottony"), "\(text) already showed another edit")
        }
        var undo = deletedSpace()
        _ = restoration(&undo, "I use cottony", trailing: " daily")
        XCTAssertNil(restoration(&undo, "I use cottony", trailing: " daily"))
    }

    /// Swift calls these two spellings equal, but Cotabby would delete one unit too few.
    func test_aDecomposedAccentIsNotTheWordCotabbyInserted() {
        let replacement = TypoCorrectionReplacement(deletingUTF16Count: 5, replacementText: "caf\u{E9} ")
        var undo = Undo()
        undo.recordFix(of: "cafv", with: replacement, in: field("A cafv "), at: 0)
        observe("A caf\u{E9} ", &undo)
        _ = undo.noteKey(.backspace, at: 1)
        for _ in 0..<2 { XCTAssertNil(restoration(&undo, "A cafe\u{301}")) }
        _ = restoration(&undo, "A caf\u{E9}")
        XCTAssertEqual(restoration(&undo, "A caf\u{E9}"),
                       TypoCorrectionReplacement(deletingUTF16Count: 4, replacementText: "cafv"))

        // A correction that itself needs more units than characters is not followed at all.
        undo.recordFix(of: "cafv", with: .init(deletingUTF16Count: 5, replacementText: "cafe\u{301} "), in: field("A cafv "), at: 0)
        observe("A cafe\u{301} ", &undo)
        _ = undo.noteKey(.backspace, at: 1)
        XCTAssertFalse(undo.isWaitingForApp)
    }

    func test_movingTheCaretSelectingOrLeavingTheFieldDisarmsIt() {
        let elsewhere: [(String, FocusedInputSnapshot?)] = [
            ("caret moved", CotabbyTestFixtures.focusedInputSnapshot(precedingText: "I use cotton", trailingText: "y ")),
            ("selection", CotabbyTestFixtures.focusedInputSnapshot(
                precedingText: "I use cottony ", selection: NSRange(location: 6, length: 8))),
            ("another field", field("I use cottony ", element: "other")),
            ("another focus", CotabbyTestFixtures.focusedInputSnapshot(precedingText: "I use cottony ", focusChangeSequence: 2)),
            ("another app", CotabbyTestFixtures.focusedInputSnapshot(
                bundleIdentifier: "com.example.Other", processIdentifier: 9, precedingText: "I use cottony ")),
            ("password field", CotabbyTestFixtures.focusedInputSnapshot(precedingText: "I use cottony ", isSecure: true)),
            ("no field", nil)
        ]
        for (name, snapshot) in elsewhere {
            var undo = shownFix()
            undo.observe(snapshot)
            // Coming back does not arm it again.
            observe("I use cottony ", &undo)
            XCTAssertNil(undo.noteKey(.backspace, at: 1))
            XCTAssertFalse(undo.isWaitingForApp, name)
        }
    }

    func test_nothingIsEditedWhileTheAppShowsUncommittedText() {
        var undo = deletedSpace()
        let composing = CotabbyTestFixtures.focusedInputSnapshot(
            precedingText: "I use cottony", hostMarkedTextRange: NSRange(location: 13, length: 2)
        )
        for _ in 0..<3 {
            undo.observe(composing)
            XCTAssertNil(undo.restoration(in: composing, keyboard: keyboard(), at: 1.1))
        }
    }

    func test_waitingTooLongDisarmsIt() {
        var undo = shownFix()
        XCTAssertNil(undo.noteKey(.backspace, at: 11))
        XCTAssertFalse(undo.isWaitingForApp, "Backspace long after the fix is ordinary editing")

        undo = deletedSpace()
        _ = restoration(&undo, "I use cottony", at: 1.5)
        XCTAssertNil(restoration(&undo, "I use cottony", at: 2.5), "the app took too long")
    }

    func test_forgettingDisarmsIt() {
        var undo = shownFix()
        undo.forget()
        XCTAssertNil(undo.noteKey(.backspace, at: 1))
        XCTAssertFalse(undo.isWaitingForApp)
    }

    func test_anUnusableFixIsNotFollowedAndReplacesTheEarlierOne() {
        var undo = shownFix()
        undo.recordFix(of: "nmae", with: .init(deletingUTF16Count: 5, replacementText: "name,"), in: field("My nmae,"), at: 0)
        observe("I use cottony ", &undo)
        XCTAssertNil(undo.noteKey(.backspace, at: 1))
        XCTAssertFalse(undo.isWaitingForApp)
    }

    // MARK: - Putting the word back by hand

    func test_commandZThatBringsTheWordBackKeepsIt() {
        var undo = shownFix()
        XCTAssertNil(undo.noteKey(.commandZ, at: 1))
        observe("I use ", &undo)
        XCTAssertNil(undo.wordPutBack(in: field("I use ")), "a first Command-Z may undo only half of the fix")
        XCTAssertNil(undo.noteKey(.commandZ, at: 1))
        XCTAssertEqual(undo.wordPutBack(in: field("I use cottaby ")), "cottaby")
        XCTAssertNil(undo.wordPutBack(in: field("I use cottaby ", element: "other")))
    }

    func test_deletingTheFixAndTypingTheWordAgainKeepsIt() {
        for deletions in [[Undo.Key.otherDeletion], Array(repeating: .backspace, count: 8)] {
            var undo = shownFix()
            for key in deletions { _ = undo.noteKey(key, at: 1) }
            for _ in "cottaby" { _ = undo.noteKey(.text, at: 1) }
            XCTAssertNil(undo.wordPutBack(in: field("I use cottaby")), "the word is not finished")
            _ = undo.noteKey(.space, at: 1)
            XCTAssertEqual(undo.wordPutBack(in: field("I use Cottaby ")), "cottaby")
            XCTAssertNil(undo.wordPutBack(in: field("I use cotton ")))
        }
    }

    /// The text after a rejected fix equals the text after an undone one. Only the user's keys differ.
    func test_anAppThatRejectsTheFixNeverLooksLikeAnUndo() {
        var undo = appliedFix()
        for key in [Undo.Key.text, .backspace, .space] {
            observe("I use cottaby ", &undo)
            XCTAssertNil(undo.wordPutBack(in: field("I use cottaby ")))
            XCTAssertNil(undo.noteKey(key, at: 1))
        }
        // Shown for a moment, then reverted by the app.
        undo = shownFix()
        observe("I use cottaby ", &undo)
        XCTAssertNil(undo.wordPutBack(in: field("I use cottaby ")))
        XCTAssertNil(undo.noteKey(.space, at: 1))
        XCTAssertNil(undo.wordPutBack(in: field("I use cottaby ")))
    }

    func test_theSameTypoInALaterMessageIsNotAnUndo() {
        var undo = shownFix()
        _ = undo.noteKey(.other, at: 1)
        for _ in "cottaby" { _ = undo.noteKey(.text, at: 2) }
        _ = undo.noteKey(.space, at: 2)
        XCTAssertNil(undo.wordPutBack(in: field("I use cottaby ")))
    }

    // MARK: - Long documents

    /// A long field reports only the text near the caret, and the start of that window moves.
    func test_aLongFieldIsFollowedThroughItsShiftingWindow() {
        let long = String(repeating: "word ", count: 2_000)
        var undo = Undo()
        undo.recordFix(of: "cottaby", with: fix, in: field(long + "cottaby "), at: 0)
        observe(long.dropFirst(5) + "cottony ", &undo)
        _ = undo.noteKey(.backspace, at: 1)
        _ = restoration(&undo, long + "cottony")
        XCTAssertEqual(restoration(&undo, long + "cottony"), restoring)
        XCTAssertNil(restoration(&undo, long + "cotton"))
    }

    /// In a long field the caret's position is not compared, so only the exact units of the word can
    /// tell a decomposed accent from the composed one Cotabby inserted.
    func test_aDecomposedAccentIsRecognizedInALongFieldToo() {
        let long = String(repeating: "word ", count: 2_000)
        var undo = Undo()
        undo.recordFix(of: "cafv", with: .init(deletingUTF16Count: 5, replacementText: "caf\u{E9} "), in: field(long + "cafv "), at: 0)
        observe(long + "caf\u{E9} ", &undo)
        _ = undo.noteKey(.backspace, at: 1)
        for _ in 0..<2 { XCTAssertNil(restoration(&undo, long + "cafe\u{301}")) }
        _ = restoration(&undo, long + "caf\u{E9}")
        XCTAssertNotNil(restoration(&undo, long + "caf\u{E9}"))
    }

    // MARK: - Reading keys

    @MainActor
    func test_keysAreReadFromInputEvents() {
        let expected: [(CapturedInputEvent, Undo.Key)] = [
            (event(.textMutation, 51), .backspace),
            (event(.textMutation, 51, flags: .maskAlphaShift), .backspace),
            (event(.textMutation, 51, flags: .maskAlternate), .otherDeletion),
            (event(.textMutation, 51, flags: .maskCommand), .otherDeletion),
            (event(.textMutation, 117), .otherDeletion),
            (event(.textMutation, 49, " "), .space),
            (event(.textMutation, 43, ","), .other),
            (event(.textMutation, 44, "?", flags: .maskShift), .other),
            (event(.textMutation, 49, "\u{A0}", flags: .maskAlternate), .other),
            (event(.textMutation, 0, "a"), .text),
            (event(.textMutation, 18, "1"), .text),
            (event(.textMutation, 39, "'"), .text),
            (event(.textMutation, 27, "-"), .text),
            (event(.shortcutMutation, 6, flags: .maskCommand), .commandZ),
            (event(.shortcutMutation, 6, flags: [.maskCommand, .maskShift]), .other),
            (event(.shortcutMutation, 9, flags: .maskCommand), .other),
            (event(.dismissal, 36), .other),
            (event(.dismissal, 53), .other),
            (event(.navigation, 123), .other),
            (event(.acceptance, 48), .other)
        ]
        for (event, key) in expected {
            XCTAssertEqual(Undo.Key(event), key, "\(event.kind) \(event.keyCode) \(event.characters)")
        }
    }

    // MARK: - Helpers

    private let fix = TypoCorrectionReplacement(deletingUTF16Count: 8, replacementText: "cottony ")

    private func appliedFix() -> Undo {
        var undo = Undo()
        undo.recordFix(of: "cottaby", with: fix, in: field("I use cottaby "), at: 0)
        return undo
    }

    private func shownFix() -> Undo {
        var undo = appliedFix()
        observe("I use cottony ", &undo)
        return undo
    }

    private func deletedSpace() -> Undo {
        var undo = shownFix()
        _ = undo.noteKey(.backspace, at: 1)
        observe("I use cottony", &undo)
        return undo
    }

    private func restoredFix() -> Undo {
        var undo = deletedSpace()
        _ = restoration(&undo, "I use cottony")
        XCTAssertNotNil(restoration(&undo, "I use cottony"))
        undo.recordRestoration()
        observe("I use cott", &undo)
        observe("I use cottaby", &undo)
        return undo
    }

    private func field(_ text: String, element: String = "field") -> FocusedInputSnapshot {
        CotabbyTestFixtures.focusedInputSnapshot(elementIdentifier: element, precedingText: text)
    }

    private func observe(_ text: String, _ undo: inout Undo) {
        undo.observe(field(text))
    }

    private func keyboard(isBackspaceHeld: Bool = false, keyDownCount: UInt32 = 10) -> Undo.Keyboard {
        Undo.Keyboard(isBackspaceHeld: isBackspaceHeld, keyDownCount: keyDownCount)
    }

    private func restoration(
        _ undo: inout Undo, _ text: String, trailing: String = "", isBackspaceHeld: Bool = false,
        keyDownCount: UInt32 = 10, at uptime: TimeInterval = 1.1
    ) -> TypoCorrectionReplacement? {
        undo.restoration(
            in: CotabbyTestFixtures.focusedInputSnapshot(precedingText: text, trailingText: trailing),
            keyboard: keyboard(isBackspaceHeld: isBackspaceHeld, keyDownCount: keyDownCount), at: uptime
        )
    }

    @MainActor
    private func event(
        _ kind: CapturedInputEvent.Kind, _ keyCode: CGKeyCode, _ characters: String = "", flags: CGEventFlags = []
    ) -> CapturedInputEvent {
        CapturedInputEvent(kind: kind, keyCode: keyCode, characters: characters, flags: flags)
    }
}
