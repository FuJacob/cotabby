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

        undo.noteKey(.backspace, at: 1)
        XCTAssertTrue(undo.isWaitingForApp)
        observe("I use cottony ", &undo)
        XCTAssertNil(restoration(&undo, "I use cottony "), "the app has not deleted the space yet")

        observe("I use cottony", &undo)
        XCTAssertNil(restoration(&undo, "I use cottony"), "one look could miss a key still on its way")
        XCTAssertEqual(restoration(&undo, "I use cottony"), restoring)
    }

    func test_aSpaceShownBehindTheRestoredWordKeepsIt() {
        var undo = restoredFix()
        XCTAssertFalse(undo.isWaitingForApp)
        undo.noteKey(.text, at: 2)
        XCTAssertNil(observe("I use cottaby", &undo), "the key alone does not show what the app made of it")
        XCTAssertEqual(observe("I use cottaby ", &undo), "cottaby")
        XCTAssertNil(observe("I use cottaby ", &undo), "handed over once")
    }

    /// Space also picks an input method's candidate and accepts the app's own prediction.
    func test_aSpaceThatChangesTheWordDoesNotKeepIt() {
        for text in ["I use cottabys ", "I use cottage ", "I use cottaby\u{4F60}\u{597D}", "I use \u{4F60}\u{597D} "] {
            var undo = restoredFix()
            undo.noteKey(.text, at: 2)
            XCTAssertNil(observe(text, &undo), text)
        }
        var undo = restoredFix()
        undo.noteKey(.text, at: 2)
        XCTAssertNil(undo.observe(field("I use cottaby ", marked: NSRange(location: 6, length: 8))), "still composing")
        XCTAssertNil(observe("I use \u{4F60}\u{597D} ", &undo))
    }

    /// `.other` includes punctuation, so Backspace and a comma never make a typo permanent.
    func test_punctuationBehindTheRestoredWordDoesNotKeepIt() {
        var undo = restoredFix()
        undo.noteKey(.other, at: 2)
        undo.noteKey(.text, at: 2)
        XCTAssertNil(observe("I use cottaby ", &undo))
    }

    /// Someone who types the space before the app has shown the restored word still means it. The
    /// field has to confirm it, because nothing has shown so far that the app accepted the edit.
    func test_aSpaceBeforeTheRestoredWordShowsLeavesTheDecisionToTheField() {
        var undo = deletedSpace()
        _ = restoration(&undo, "I use cottony")
        XCTAssertNotNil(restoration(&undo, "I use cottony"))
        undo.recordRestoration()

        undo.noteKey(.text, at: 2)
        XCTAssertNil(observe("I use cottony ", &undo))
        XCTAssertEqual(observe("I use cottaby ", &undo), "cottaby")
    }

    /// A slow app is still deleting the word or typing the fix when Backspace comes.
    func test_backspaceBeforeASlowAppShowsTheFixStillTakesItBack() {
        var undo = appliedFix()
        undo.noteKey(.backspace, at: 1)
        XCTAssertTrue(undo.isWaitingForApp)
        for text in ["I use cottaby ", "I use cotta", "I use "] {
            observe(text, &undo)
            for _ in 0..<2 { XCTAssertNil(restoration(&undo, text), text) }
        }
        observe("I use cottony ", &undo)
        XCTAssertNil(restoration(&undo, "I use cottony "))
        observe("I use cottony", &undo)
        XCTAssertNil(restoration(&undo, "I use cottony"))
        XCTAssertEqual(restoration(&undo, "I use cottony"), restoring)
    }

    /// macOS shows its inline prediction behind the caret in most native text fields.
    func test_theAppsOwnPredictionBehindTheCaretDoesNotHideTheText() {
        var undo = appliedFix()
        XCTAssertNil(undo.observe(field("I use cottony ", marked: NSRange(location: 14, length: 5))))
        undo.noteKey(.backspace, at: 1)
        observe("I use cottony", &undo)
        _ = restoration(&undo, "I use cottony")
        XCTAssertEqual(restoration(&undo, "I use cottony"), restoring)
        undo.recordRestoration()
        undo.noteKey(.text, at: 2)
        XCTAssertEqual(undo.observe(field("I use cottaby ", marked: NSRange(location: 14, length: 5))), "cottaby")
    }

    // MARK: - Leaving the text alone

    func test_anyOtherKeyAfterTheFixDisarmsIt() {
        for key in [Undo.Key.text, .other] {
            var undo = shownFix()
            undo.noteKey(key, at: 1)
            undo.noteKey(.backspace, at: 1)
            XCTAssertFalse(undo.isWaitingForApp, "\(key)")
        }
    }

    func test_modifiedBackspaceAndCommandZAreLeftToTheApp() {
        var undo = shownFix()
        undo.noteKey(.otherEdit, at: 1)
        XCTAssertFalse(undo.isWaitingForApp)
        for _ in 0..<2 { XCTAssertNil(restoration(&undo, "I use cottony")) }
    }

    /// Without the fix and its space in the field, nothing proves that the app applied it.
    func test_aFixTheAppNeverShowedIsNeverTakenBack() {
        for text in ["I use cottaby", "I use ", "I use cottony"] {
            var undo = appliedFix()
            observe("I use cottaby ", &undo)
            undo.noteKey(.backspace, at: 1)
            for _ in 0..<3 {
                observe(text, &undo)
                XCTAssertNil(restoration(&undo, text), text)
            }
        }
    }

    func test_aHeldBackspaceKeepsDeleting() {
        var undo = deletedSpace()
        for _ in 0..<5 {
            XCTAssertNil(restoration(&undo, "I use cottony", isBackspaceHeld: true))
        }
        // The key starts to repeat, which arrives as another Backspace.
        undo.noteKey(.backspace, at: 1.2)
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
        for key in [Undo.Key.backspace, .otherEdit, .text, .other] {
            var undo = deletedSpace()
            _ = restoration(&undo, "I use cottony")
            undo.noteKey(key, at: 1.1)
            XCTAssertNil(restoration(&undo, "I use cottony"), "\(key)")
        }
    }

    func test_aKeyThatHasOnlyReachedTheCounterHoldsTheEditBack() {
        var undo = deletedSpace()
        XCTAssertNil(restoration(&undo, "I use cottony", keyDownCount: 10))
        XCTAssertNil(restoration(&undo, "I use cottony", keyDownCount: 11))
        undo.noteKey(.text, at: 1.1)
        XCTAssertNil(restoration(&undo, "I use cottony", keyDownCount: 11))
    }

    func test_onlyTheExactFieldTextIsEdited() {
        for text in ["I use cotton", "I use cottony.", "I use Cottony", "I use", "I used cottony", "cottony"] {
            var undo = deletedSpace()
            XCTAssertNil(restoration(&undo, text))
            XCTAssertNil(restoration(&undo, text), text)
            observe(text, &undo)
            for _ in 0..<2 { XCTAssertNil(restoration(&undo, "I use cottony"), "\(text) already showed another edit") }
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
        undo.noteKey(.backspace, at: 1)
        for _ in 0..<2 { XCTAssertNil(restoration(&undo, "A cafe\u{301}")) }
        _ = restoration(&undo, "A caf\u{E9}")
        XCTAssertEqual(restoration(&undo, "A caf\u{E9}"),
                       TypoCorrectionReplacement(deletingUTF16Count: 4, replacementText: "cafv"))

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
            XCTAssertNil(undo.observe(snapshot), name)
            // Coming back does not arm it again.
            observe("I use cottony ", &undo)
            undo.noteKey(.backspace, at: 1)
            XCTAssertFalse(undo.isWaitingForApp, name)
        }
    }

    func test_nothingIsEditedWhileTheAppShowsUncommittedText() {
        var undo = deletedSpace()
        for marked in [NSRange(location: 13, length: 2), NSRange(location: 6, length: 7)] {
            let uncommitted = field("I use cottony", marked: marked)
            for _ in 0..<3 {
                XCTAssertNil(undo.observe(uncommitted))
                XCTAssertNil(undo.restoration(in: uncommitted, keyboard: keyboard(), at: 1.1))
            }
        }
    }

    func test_waitingTooLongDisarmsIt() {
        var undo = shownFix()
        undo.noteKey(.backspace, at: 11)
        XCTAssertFalse(undo.isWaitingForApp, "Backspace long after the fix is ordinary editing")

        undo = deletedSpace()
        _ = restoration(&undo, "I use cottony", at: 1.5)
        XCTAssertNil(restoration(&undo, "I use cottony", at: 2.5), "the app took too long")
    }

    func test_forgettingDisarmsIt() {
        var undo = shownFix()
        undo.forget()
        undo.noteKey(.backspace, at: 1)
        XCTAssertFalse(undo.isWaitingForApp)
    }

    func test_anUnusableFixIsNotFollowedAndReplacesTheEarlierOne() {
        var undo = shownFix()
        undo.recordFix(of: "nmae", with: .init(deletingUTF16Count: 5, replacementText: "name,"), in: field("My nmae,"), at: 0)
        observe("I use cottony ", &undo)
        undo.noteKey(.backspace, at: 1)
        XCTAssertFalse(undo.isWaitingForApp)
    }

    // MARK: - Putting the word back by hand

    func test_commandZThatBringsTheWordBackKeepsIt() {
        var undo = shownFix()
        undo.noteKey(.otherEdit, at: 1)
        XCTAssertNil(observe("I use ", &undo), "a first Command-Z may undo only half of the fix")
        undo.noteKey(.otherEdit, at: 1)
        XCTAssertEqual(observe("I use cottaby ", &undo), "cottaby")
    }

    func test_deletingTheFixAndTypingTheWordAgainKeepsIt() {
        for deletions in [[Undo.Key.otherEdit], Array(repeating: .backspace, count: 8)] {
            var undo = shownFix()
            for key in deletions { undo.noteKey(key, at: 1) }
            for _ in "cottaby " { undo.noteKey(.text, at: 1) }
            XCTAssertNil(observe("I use cottaby", &undo), "the word is not finished")
            XCTAssertNil(observe("I use cotton ", &undo))
            XCTAssertEqual(observe("I use Cottaby ", &undo), "cottaby")
        }
    }

    /// At normal typing speed the next word has begun before a slower app publishes the space.
    func test_typingOnBeforeTheSpaceShowsStillKeepsTheWord() {
        var retyped = shownFix()
        retyped.noteKey(.otherEdit, at: 1)
        for (name, start) in [("Space after Backspace", restoredFix()), ("typed again", retyped)] {
            var undo = start
            for _ in "cottaby it" { undo.noteKey(.text, at: 2) }
            XCTAssertEqual(observe("I use cottaby it", &undo), "cottaby", name)
        }
    }

    func test_theWordInAnotherPlaceOrFieldIsNotPutBack() {
        for elsewhere in [field("I used cottaby "), field("I use wool and cottaby "), field("I use cottaby ", element: "other")] {
            var undo = shownFix()
            undo.noteKey(.otherEdit, at: 1)
            XCTAssertNil(undo.observe(elsewhere), elsewhere.precedingText)
        }
    }

    /// The text after a rejected fix equals the text after an undone one. Only the user's keys differ.
    func test_anAppThatRejectsTheFixNeverLooksLikeAnUndo() {
        for keys in [[], [.text], [.otherEdit], [.backspace], [.backspace, .backspace, .text, .text]] as [[Undo.Key]] {
            var undo = appliedFix()
            XCTAssertNil(observe("I use cottaby ", &undo))
            for key in keys {
                undo.noteKey(key, at: 1)
                XCTAssertNil(observe("I use cottaby ", &undo), "\(keys)")
            }
        }
        // Shown for a moment, then reverted by the app.
        var undo = shownFix()
        XCTAssertNil(observe("I use cottaby ", &undo))
        undo.noteKey(.otherEdit, at: 1)
        XCTAssertNil(observe("I use cottaby ", &undo))
    }

    func test_theSameTypoInALaterMessageIsNotAnUndo() {
        var undo = shownFix()
        undo.noteKey(.other, at: 1)
        for _ in "cottaby " { undo.noteKey(.text, at: 2) }
        XCTAssertNil(observe("I use cottaby ", &undo))
    }

    /// Cotabby deletes one UTF-16 unit per Backspace and an app may delete a whole character, so here
    /// only the user's own keys may put the word back.
    func test_aCorrectionWithAMultiUnitCharacterIsOnlyFollowed() {
        func shown() -> Undo {
            var undo = Undo()
            undo.recordFix(of: "cafv", with: .init(deletingUTF16Count: 5, replacementText: "cafe\u{301} "), in: field("A cafv "), at: 0)
            observe("A cafe\u{301} ", &undo)
            return undo
        }
        var undo = shown()
        undo.noteKey(.backspace, at: 1)
        XCTAssertFalse(undo.isWaitingForApp)
        observe("A cafe\u{301}", &undo)
        for _ in 0..<2 { XCTAssertNil(restoration(&undo, "A cafe\u{301}")) }

        undo = shown()
        undo.noteKey(.otherEdit, at: 1)
        XCTAssertEqual(observe("A cafv ", &undo), "cafv")
    }

    /// macOS turns a straight apostrophe into a curly one as the word is typed again.
    func test_aCurlyApostropheIsTheSameWord() {
        var undo = Undo()
        undo.recordFix(of: "could'nt", with: .init(deletingUTF16Count: 9, replacementText: "couldn't "), in: field("I could'nt "), at: 0)
        observe("I couldn't ", &undo)
        undo.noteKey(.otherEdit, at: 1)
        XCTAssertEqual(observe("I could\u{2019}nt ", &undo), "could'nt")
    }

    // MARK: - Long documents

    /// A long field reports only the text near the caret, and the start of that window moves.
    func test_aLongFieldIsFollowedThroughItsShiftingWindow() {
        let long = String(repeating: "word ", count: 2_000)
        var undo = Undo()
        undo.recordFix(of: "cottaby", with: fix, in: field(long + "cottaby "), at: 0)
        observe(long.dropFirst(5) + "cottony ", &undo)
        undo.noteKey(.backspace, at: 1)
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
        undo.noteKey(.backspace, at: 1)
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
            (event(.textMutation, 51, flags: .maskAlternate), .otherEdit),
            (event(.textMutation, 51, flags: .maskCommand), .otherEdit),
            (event(.textMutation, 117), .otherEdit),
            (event(.textMutation, 49, " "), .text),
            (event(.textMutation, 43, ","), .other),
            (event(.textMutation, 44, "?", flags: .maskShift), .other),
            (event(.textMutation, 49, "\u{A0}", flags: .maskAlternate), .other),
            (event(.textMutation, 0, "a"), .text),
            (event(.textMutation, 18, "1"), .text),
            (event(.textMutation, 39, "'"), .text),
            (event(.textMutation, 27, "-"), .text),
            (event(.textMutation, 6, "z"), .text),
            (event(.shortcutMutation, 6, "z", flags: .maskCommand), .otherEdit),
            (event(.shortcutMutation, 6, "Z", flags: [.maskCommand, .maskAlphaShift]), .otherEdit),
            (event(.shortcutMutation, 6, "z", flags: [.maskCommand, .maskShift]), .other),
            (event(.shortcutMutation, 9, "v", flags: .maskCommand), .other),
            // A German keyboard: Command-Z is key 16, and key 6 is Command-Y.
            (event(.dismissal, 16, "z", flags: .maskCommand), .otherEdit),
            (event(.shortcutMutation, 6, "y", flags: .maskCommand), .other),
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
        undo.noteKey(.backspace, at: 1)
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

    private func field(_ text: String, element: String = "field", marked: NSRange? = nil) -> FocusedInputSnapshot {
        CotabbyTestFixtures.focusedInputSnapshot(elementIdentifier: element, precedingText: text, hostMarkedTextRange: marked)
    }

    @discardableResult
    private func observe(_ text: String, _ undo: inout Undo) -> String? {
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
