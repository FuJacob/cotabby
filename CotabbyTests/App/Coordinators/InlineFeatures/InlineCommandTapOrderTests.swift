import CoreGraphics
import XCTest
// `@preconcurrency`: see `InlineFeatureTestDoubles.swift`.
@preconcurrency @testable import Cotabby

/// Types inline commands into a pretend field through the real input monitor, coordinator, and
/// controllers, and checks the text that is left.
///
/// Every key reaches Cotabby twice: the listen-only observer reads it and the accept tap decides
/// whether the app gets it. macOS does not promise which one runs first, and on macOS 26 the accept
/// tap does. These tests run both orders. No event tap is installed and no event is posted.
@MainActor
final class InlineCommandTapOrderTests: XCTestCase {
    private enum TapOrder: CaseIterable {
        case observerFirst
        case acceptTapFirst
    }

    private struct Key {
        let code: CGKeyCode
        let characters: String

        static let tab = Key(code: 48, characters: "\t")
        static let backtick = Key(code: 50, characters: "`")
        static let backspace = Key(code: 51, characters: "\u{7F}")
        static let escape = Key(code: 53, characters: "\u{1B}")
        static let right = Key(code: 124, characters: "")

        /// US key codes for the characters these tests type.
        private static let codes: [Character: CGKeyCode] = [
            "/": 44, ":": 41, " ": 49, "a": 0, "s": 1, "d": 2, "e": 14, "t": 17, "i": 34, "l": 37, "m": 46
        ]

        static func typing(_ text: String) -> [Key] {
            text.map { Key(code: codes[$0]!, characters: String($0)) }
        }
    }

    // MARK: - Commit

    /// Issue #990: `/time` became `/16:12`. The accept key reached the field first, so one of the five
    /// Backspaces went to that key and the `/` stayed.
    func test_acceptingAMacroReplacesTheWholeCommand() {
        for order in TapOrder.allCases {
            for acceptKey in [Key.tab, .backtick] {
                for (command, result) in [("/time", "16:12"), ("/date", "11 Dec 2026")] {
                    let rig = Rig(acceptKey: acceptKey.code)
                    rig.press(Key.typing("at " + command), order)

                    rig.press([acceptKey], order)
                    drainInlineFeatureMainQueue()

                    XCTAssertEqual(rig.field.text, "at " + result, "\(command), \(order), key \(acceptKey.code)")
                }
            }
        }
    }

    func test_acceptingAnEmojiReplacesTheWholeQuery() {
        for order in TapOrder.allCases {
            let rig = Rig()
            rig.press(Key.typing("a :smile"), order)

            XCTAssertEqual(rig.press([.right], order), [.consume], "\(order): the arrow belongs to the picker")
            rig.press([.tab], order)
            drainInlineFeatureMainQueue()

            XCTAssertEqual(rig.field.text, "a 😄", "\(order)")
        }
    }

    // MARK: - One press, one verdict

    /// A verdict nobody asked for must not wait for the next press of the same key.
    func test_theSameKeyReachesTheAppAgainOnceTheCaptureIsOver() {
        for order in TapOrder.allCases {
            for key in [Key.tab, .escape] {
                let rig = Rig()
                rig.press(Key.typing("/time"), order)

                XCTAssertEqual(rig.press([key], order), [.consume], "\(order), key \(key.code)")
                drainInlineFeatureMainQueue()

                XCTAssertNotEqual(rig.press([key], order), [.consume], "\(order), key \(key.code)")
            }
        }
    }

    func test_acceptKeyWithNothingToInsertReachesTheApp() {
        for order in TapOrder.allCases {
            let rig = Rig()
            rig.press(Key.typing("/tim"), order)

            XCTAssertEqual(rig.press([.tab], order), [.passThrough], "\(order)")
            drainInlineFeatureMainQueue()

            XCTAssertEqual(rig.field.text, "/tim\t", "\(order)")
        }
    }

    /// The accept tap can be a key ahead. It then lets Tab through, because without the last letter
    /// there is nothing to insert yet. The observer must not commit on that Tab afterwards: the
    /// Backspaces would start from a field that already holds it.
    func test_anAcceptKeyThatAlreadyReachedTheAppDoesNotCommit() {
        let rig = Rig()
        rig.press(Key.typing("/tim"), .acceptTapFirst)

        for letter in Key.typing("e") { rig.askAcceptTap(letter) }
        XCTAssertEqual(rig.askAcceptTap(.tab), .passThrough)
        for letter in Key.typing("e") { rig.observe(letter) }
        rig.observe(.tab)
        drainInlineFeatureMainQueue()

        XCTAssertEqual(rig.field.text, "/time\t")
        XCTAssertFalse(rig.coordinator.isCapturing)
    }

    // MARK: - Several keys ahead

    /// Keys that come quickly can all pass the accept tap before the observer sees the first. Cotabby then
    /// leaves the field alone: nothing is replaced, and only the key that would have accepted may be lost.
    func test_aBurstTheAcceptTapSeesFirstNeverDeletesTheWrongText() {
        let letter = { (text: String) in Key.typing(text)[0] }
        let bursts: [(typed: String, burst: [Key], accept: Key, left: String)] = [
            ("/tim", [letter("e"), .tab, letter("a")], .tab, "/time\ta"),
            ("/tim", [letter("e"), .backtick, letter("a")], .backtick, "/time`a"),
            ("/time", [.tab, letter("a")], .tab, "/timea"),
            ("/time", [.tab, .tab], .tab, "/time\t"),
            ("/time", [.escape, .tab], .tab, "/time\t"),
            ("/time", [.backspace, .tab], .tab, "/tim\t"),
            ("/time", [letter(" "), .tab], .tab, "/time \t"),
            (":smile", [.tab, letter("a")], .tab, ":smilea"),
            (":smile", [letter(" "), .tab], .tab, ":smile \t"),
            (":smile", [letter(":"), letter("a")], .tab, ":smile:a")
        ]
        for (typed, burst, accept, left) in bursts {
            let rig = Rig(acceptKey: accept.code)
            rig.press(Key.typing(typed), .acceptTapFirst)

            for key in burst { rig.askAcceptTap(key) }
            for key in burst { rig.observe(key) }
            drainInlineFeatureMainQueue()

            XCTAssertEqual(rig.field.text, left, "\(typed) then \(burst.map(\.code))")
            XCTAssertFalse(rig.coordinator.isCapturing, typed)
        }
    }

    /// Arrows neither change the query nor close the picker, so a quick one before Tab costs nothing.
    func test_quickArrowsStillBelongToThePicker() {
        let rig = Rig()
        rig.press(Key.typing("a :smile"), .acceptTapFirst)

        let burst = [Key.right, .right, .tab]
        XCTAssertEqual(burst.map { rig.askAcceptTap($0) }, [.consume, .consume, .consume])
        for key in burst { rig.observe(key) }
        drainInlineFeatureMainQueue()

        XCTAssertEqual(rig.field.text, "a 😄")
    }

    /// Every burst of three keys after `/tim`, with the observer falling behind in every possible way.
    /// A replacement may only ever take out the whole command.
    func test_noOrderOfTheTwoTapsDeletesAnythingButTheCommand() {
        let keys = Key.typing("ea") + [.tab, .backspace]
        // "T" asks the accept tap about its next key, "O" shows the observer its next one.
        let orders = ["TTTOOO", "TTOTOO", "TTOOTO", "TOTTOO", "TOTOTO"]
        var replacements = 0
        for first in keys {
            for second in keys {
                for third in keys {
                    for order in orders {
                        let burst = [first, second, third]
                        let rig = Rig()
                        rig.press(Key.typing("/tim"), .acceptTapFirst)
                        var asked = 0
                        var observed = 0
                        for step in order {
                            if step == "T" {
                                rig.askAcceptTap(burst[asked])
                                asked += 1
                            } else {
                                rig.observe(burst[observed])
                                observed += 1
                                // One pass runs what the commit queued. `drainInlineFeatureMainQueue` does the
                                // same through an expectation, which is too slow for a thousand calls.
                                CFRunLoopRunInMode(.defaultMode, 0, false)
                            }
                        }
                        replacements += rig.field.removed.count
                        XCTAssertTrue(
                            rig.field.removed.allSatisfy { $0 == "/time" },
                            "\(burst.map(\.code)) \(order) deleted \(rig.field.removed)"
                        )
                    }
                }
            }
        }
        // `e` then Tab, whatever comes third, and only when the observer never falls behind.
        XCTAssertEqual(replacements, keys.count)
    }

    // MARK: - Rig

    /// A field that holds what reached it: keys the accept tap let through, and replacements made the
    /// way `SuggestionInserter` posts them, as a run of Backspaces followed by the text.
    @MainActor
    private final class Field: InlineCommandTextInserting {
        private(set) var text = ""
        /// What each replacement deleted.
        private(set) var removed: [String] = []

        func receive(_ key: Key) {
            if key.code == Key.backspace.code {
                text = String(text.dropLast())
            } else {
                text += key.characters
            }
        }

        func replace(deletingUTF16Count: Int, with text: String, in target: InsertionTarget) -> Bool {
            let plan = SyntheticReplacePlanner.plan(deletingUTF16Count: deletingUTF16Count, text: text)
            let kept = Array(self.text.utf16).dropLast(plan.backspaceCount)
            removed.append(String(decoding: Array(self.text.utf16).suffix(plan.backspaceCount), as: UTF16.self))
            self.text = String(decoding: kept + plan.insertUTF16, as: UTF16.self)
            return true
        }
    }

    @MainActor
    private final class Rig {
        let field: Field
        let coordinator: InlineCommandCoordinator
        private let monitor: InputMonitor

        init(acceptKey: CGKeyCode = Key.tab.code) {
            let field = Field()
            let focus = TestLifetime.retain(InlineFeatureFocusStub())
            // Without permission the monitor installs no tap, and its decisions work all the same.
            let monitor = TestLifetime.retain(InputMonitor(
                permissionProvider: { false },
                suppressionController: InputSuppressionController()
            ))
            monitor.acceptanceBindingProvider = { (acceptKey, []) }
            let smile = EmojiEntry(glyph: "😄", name: "smiling face", aliases: ["smile"], keywords: [])
            let emoji = TestLifetime.retain(EmojiPickerController(
                matcherProvider: { EmojiMatcher(catalog: EmojiCatalog(entries: [smile])) },
                panel: InlineFeatureEmojiPanelStub(),
                focusModel: focus,
                inputMonitor: monitor,
                inserter: field,
                isEnabled: { true },
                emojiPreferences: { EmojiVariantPreferences(skinTone: .neutral, gender: .neutral) },
                emojiUsage: { EmojiUsageSnapshot.empty },
                recordEmojiUsage: { _ in }
            ))
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC")!
            let macro = TestLifetime.retain(MacroController(
                engine: MacroEngine.standard(
                    now: { Date(timeIntervalSince1970: 1_797_005_520) },   // 2026-12-11 16:12 UTC
                    calendar: calendar,
                    locale: Locale(identifier: "en_GB")
                ),
                panel: InlineFeaturePreviewPanelStub(),
                focusModel: focus,
                inputMonitor: monitor,
                inserter: field,
                isEnabled: { true },
                acceptKeyLabel: { nil }
            ))
            let coordinator = TestLifetime.retain(
                InlineCommandCoordinator(emoji: emoji, macro: macro, inputMonitor: monitor)
            )
            coordinator.start()
            monitor.onEvent = { [weak coordinator] event in
                _ = coordinator?.observe(event)
                return false
            }
            self.field = field
            self.monitor = monitor
            self.coordinator = coordinator
        }

        /// Presses each key and shows it to both taps in `order`. Returns what the accept tap decided.
        @discardableResult
        func press(_ keys: some Sequence<Key>, _ order: TapOrder) -> [InputMonitorAcceptTapDecision] {
            keys.map { key in
                switch order {
                case .observerFirst:
                    observe(key)
                    return askAcceptTap(key)
                case .acceptTapFirst:
                    let decision = askAcceptTap(key)
                    observe(key)
                    return decision
                }
            }
        }

        func observe(_ key: Key) {
            _ = monitor.handleObserverKeyDown(InputMonitorKeyEvent(keyCode: key.code, characters: key.characters))
        }

        /// The accept tap is not told the characters, as in `InputMonitor.handleAcceptTap`.
        @discardableResult
        func askAcceptTap(_ key: Key) -> InputMonitorAcceptTapDecision {
            let decision = monitor.resolveAcceptKeyDown(InputMonitorKeyEvent(keyCode: key.code))
            if decision != .consume { field.receive(key) }
            return decision
        }
    }
}
