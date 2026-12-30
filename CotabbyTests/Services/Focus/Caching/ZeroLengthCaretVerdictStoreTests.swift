import XCTest
@testable import Cotabby

/// What is remembered about a field's zero-length caret box, for how long, and what never is.
@MainActor
final class ZeroLengthCaretVerdictStoreTests: XCTestCase {
    private var now: TimeInterval = 100
    private var calls = 0
    /// How many lines the scripted host's zero-length boxes are off, and how far it is magnified.
    private var lineOffset: CGFloat = -1
    private var scale: CGFloat = 1
    private var answers = true
    /// Whether characters answer with their ink, which starts beside their caret and proves nothing.
    private var inkBoxes = false
    /// An offset the host does not answer for while it answers for the others.
    private var unanswered: Int?

    private lazy var store = ZeroLengthCaretVerdictStore(uptime: { [unowned self] in self.now })

    /// One line of 10pt wide letters with its top at y 200.
    private func probe(_ text: String) -> ZeroLengthCaretProbe {
        ZeroLengthCaretProbe(text: text as NSString, caret: (text as NSString).length, documentOffset: 0) { [unowned self] range in
            self.calls += 1
            guard self.answers, range.location != self.unanswered else { return nil }
            let left = CGFloat(range.location) * 10 * self.scale
            return range.length == 0
                ? CGRect(x: left, y: 200 + self.lineOffset * 20, width: 0, height: 20)
                : CGRect(x: left + (self.inkBoxes ? 3 : 0), y: 200, width: 10 * self.scale, height: 20 * self.scale)
        }
    }

    /// The corrected top of a caret whose reported box ends at y 320, or nil when it is left alone.
    private func correctedTop(
        _ text: String, height: CGFloat = 20, key: String = "field", sequence: UInt64 = 1
    ) -> CGFloat? {
        store.correctedCaretBox(
            CGRect(x: 0, y: 320 - height, width: 0, height: height),
            probe: probe(text), elementKey: key, focusChangeSequence: sequence
        )?.minY
    }

    func test_verdictIsReusedWithoutFurtherCalls() {
        XCTAssertEqual(correctedTop("ab"), 320)
        XCTAssertEqual(calls, 4)

        XCTAssertEqual(correctedTop("ab"), 320)
        XCTAssertEqual(calls, 4)
    }

    /// Several candidates are resolved in one refresh, and one app can hold both kinds of field.
    func test_eachFieldHasItsOwnVerdict() {
        XCTAssertEqual(correctedTop("ab", key: "faulty"), 320)
        lineOffset = 0

        XCTAssertNil(correctedTop("ab", key: "healthy"))
        XCTAssertEqual(correctedTop("ab", key: "faulty"), 320)
    }

    /// Element identities are recycled, so a verdict must not outlive the focus session.
    func test_aNewFocusSessionLooksAgain() {
        XCTAssertEqual(correctedTop("ab"), 320)
        lineOffset = 0

        XCTAssertNil(correctedTop("ab", sequence: 2))
    }

    /// `FocusTracker` resolves a newly focused field twice, before and after it starts the session. The
    /// field must be new to both, or the first look is paid for and thrown away.
    func test_aFieldIsNewOncePerFocusSession() {
        XCTAssertFalse(store.hasMet(elementKey: "field", focusChangeSequence: 1), "resolved in the old session")
        XCTAssertFalse(store.hasMet(elementKey: "field", focusChangeSequence: 2), "and again in its own")

        XCTAssertTrue(store.hasMet(elementKey: "field", focusChangeSequence: 2), "the next poll")
        XCTAssertFalse(store.hasMet(elementKey: "other", focusChangeSequence: 2))
    }

    func test_meetingAFieldAgainKeepsWhatItsCharactersSaid() {
        _ = store.hasMet(elementKey: "field", focusChangeSequence: 1)
        XCTAssertEqual(correctedTop("ab"), 320)

        XCTAssertTrue(store.hasMet(elementKey: "field", focusChangeSequence: 1))
        XCTAssertEqual(correctedTop("ab"), 320)
        XCTAssertEqual(calls, 4)
    }

    /// An honest field keeps the line-query path, so all a second look could do is cost calls.
    func test_anHonestFieldIsAskedAboutOnce() {
        lineOffset = 0
        XCTAssertNil(correctedTop("ab"))
        XCTAssertEqual(calls, 4)

        now += 10 * ZeroLengthCaretVerdictStore.refreshInterval
        XCTAssertNil(correctedTop("ab"))
        XCTAssertEqual(calls, 4)
    }

    /// Zoomed, emptied and zoomed back without leaving the field: nothing is left that could correct the
    /// remembered height, so it may not outlive the look that measured it.
    func test_verdictDoesNotOutliveTheTextThatProvedIt() {
        scale = 1.5
        XCTAssertEqual(correctedTop("ab"), 320)
        scale = 1
        now += ZeroLengthCaretVerdictStore.refreshInterval

        XCTAssertNil(correctedTop(""))
        XCTAssertNil(correctedTop("  "))
        XCTAssertEqual(calls, 4, "and there is nothing to ask about")
    }

    /// A refresh that finds only unusable characters (a paragraph set tighter than its font in TextKit
    /// 1) is not covered by what other characters said a second earlier.
    func test_charactersThatCannotTestifyDropTheVerdict() {
        XCTAssertEqual(correctedTop("ab"), 320)
        now += ZeroLengthCaretVerdictStore.refreshInterval
        inkBoxes = true

        XCTAssertNil(correctedTop("ab"))
        XCTAssertNil(correctedTop("ab"))
        XCTAssertEqual(calls, 8, "still one look per second")
    }

    /// Moving into a paragraph with another line height, or setting one in place, raises no focus change.
    /// What was learned holds for lines like the one it was learned on, at once and without new calls.
    func test_aVerdictDoesNotFollowTheCaretOntoALineOfAnotherHeight() {
        XCTAssertEqual(correctedTop("ab"), 320)

        XCTAssertNil(correctedTop("ab", height: 16))
        XCTAssertNil(correctedTop("ab", height: 16))
        XCTAssertEqual(calls, 6, "one call for each character on the other line")

        XCTAssertEqual(correctedTop("ab"), 320)
        XCTAssertEqual(calls, 6)
    }

    /// The one thing never done is guessing: a wrong shift is as visible as the fault.
    func test_aFieldWithoutWitnessIsLeftAlone_andLooksAgainOnceItHasText() {
        XCTAssertNil(correctedTop(""))
        XCTAssertEqual(calls, 0)

        XCTAssertEqual(correctedTop("ab"), 320, "an empty look costs nothing, so it is not paced")
    }

    func test_aVerdictIsCheckedAgainEverySecond() {
        XCTAssertEqual(correctedTop("ab"), 320)
        scale = 2
        now += ZeroLengthCaretVerdictStore.refreshInterval

        let zoomed = store.correctedCaretBox(
            CGRect(x: 0, y: 300, width: 0, height: 20), probe: probe("ab"), elementKey: "field", focusChangeSequence: 1
        )

        XCTAssertEqual(zoomed, CGRect(x: 0, y: 320, width: 0, height: 40))
        XCTAssertEqual(calls, 8)
    }

    /// Characters that contradict each other take back what was believed before.
    func test_disagreementDropsTheVerdict() {
        XCTAssertEqual(correctedTop("ab"), 320)
        now += ZeroLengthCaretVerdictStore.refreshInterval
        lineOffset = -0.5

        XCTAssertNil(correctedTop("ab"))
    }

    func test_aFieldThatSettlesNothingIsAskedOncePerSecond() {
        lineOffset = -0.5
        XCTAssertNil(correctedTop("ab"))
        XCTAssertNil(correctedTop("ab"))
        XCTAssertEqual(calls, 4)

        now += ZeroLengthCaretVerdictStore.refreshInterval
        XCTAssertNil(correctedTop("ab"))
        XCTAssertEqual(calls, 8)
    }

    func test_aBusyHostIsNotAskedAgainAtOnce() {
        XCTAssertEqual(correctedTop("ab"), 320)
        now += ZeroLengthCaretVerdictStore.refreshInterval
        answers = false

        XCTAssertNil(correctedTop("ab"))
        XCTAssertNil(correctedTop("ab"))
        XCTAssertEqual(calls, 5)

        now += ZeroLengthCaretVerdictStore.refreshInterval
        answers = true
        XCTAssertEqual(correctedTop("ab"), 320)
    }

    /// Every unanswered call can hold the main thread for the whole messaging timeout, so a line break
    /// the host does not place is not asked about on every poll.
    func test_anUnansweredLineBreakIsAskedAboutOncePerSecond() {
        unanswered = 2
        XCTAssertNil(correctedTop("ab\n"))
        XCTAssertEqual(calls, 5, "two characters and the break")
        XCTAssertNil(correctedTop("ab\n"))
        XCTAssertEqual(calls, 5)

        now += ZeroLengthCaretVerdictStore.refreshInterval
        unanswered = nil
        XCTAssertEqual(correctedTop("ab\n"), 320)
    }

    func test_anAnswerThatIsNoCaretCostsNothing() {
        XCTAssertNil(
            store.correctedCaretBox(
                CGRect(x: 0, y: 300, width: 400, height: 20), probe: probe("ab"), elementKey: "field", focusChangeSequence: 1
            )
        )
        XCTAssertEqual(calls, 0)
    }
}
