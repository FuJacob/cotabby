import XCTest
@testable import Cotabby

/// Which characters the probe asks a host about, how many calls that costs, and what it does with a
/// caret that follows a line break.
final class ZeroLengthCaretProbeTests: XCTestCase {
    /// A fixed-pitch host: 10pt per UTF-16 unit, 20pt lines, breaking only at newlines. `lineOffset`
    /// is how many lines its zero-length boxes are off (-1 is AppKit's fault). Counts every call.
    private final class ScriptedHost {
        let text: NSString
        var lineOffset: CGFloat
        var asked: [NSRange] = []
        /// Overrides for single answers; `.some(nil)` is a host that does not answer.
        var overrides: [NSRange: CGRect?] = [:]

        init(_ text: String, lineOffset: CGFloat) {
            self.text = text as NSString
            self.lineOffset = lineOffset
        }

        func trueCaret(at offset: Int) -> CGRect {
            let before = text.substring(to: offset).components(separatedBy: "\n")
            let column = (before[before.count - 1] as NSString).length
            return CGRect(x: 50 + CGFloat(column) * 10, y: 100 + CGFloat(before.count - 1) * 20, width: 0, height: 20)
        }

        func bounds(for range: NSRange) -> CGRect? {
            asked.append(range)
            if let override = overrides[range] { return override }
            let caret = trueCaret(at: range.location)
            guard range.length > 0 else { return caret.offsetBy(dx: 0, dy: lineOffset * 20) }
            return CGRect(x: caret.minX, y: caret.minY, width: CGFloat(range.length) * 10, height: 20)
        }

        func probe(caret: Int) -> ZeroLengthCaretProbe {
            ZeroLengthCaretProbe(text: text, caret: caret, documentOffset: 0, boundsForRange: { self.bounds(for: $0) })
        }

        func run(caret: Int) -> ZeroLengthCaretProbe.Outcome {
            probe(caret: caret).run(for: trueCaret(at: caret).offsetBy(dx: 0, dy: lineOffset * 20))
        }
    }

    private let shifted = ZeroLengthCaretFinding(verdict: .shifted, heightScale: 1)
    private let honest = ZeroLengthCaretFinding(verdict: .honest, heightScale: 1)

    private func candidates(_ text: String, caret: Int) -> [String] {
        let probe = ZeroLengthCaretProbe(text: text as NSString, caret: caret, documentOffset: 0, boundsForRange: { _ in nil })
        return probe.witnessCandidates().map { (text as NSString).substring(with: $0) }
    }

    // MARK: - Which characters

    func test_candidates_areVisibleCharactersNearestFirst() {
        XCTAssertEqual(candidates("ab \t\n", caret: 5), ["b", "a"])
        XCTAssertEqual(candidates("abcdef", caret: 6), ["f", "e", "d"], "bounded")
    }

    /// At the start of a field only later characters exist. The one at the caret comes last: at a
    /// wrap AppKit answers its offset for the line above.
    func test_candidates_afterTheCaretLeaveTheCaretsOwnCharacterForLast() {
        XCTAssertEqual(candidates("ab", caret: 0), ["b", "a"])
        XCTAssertEqual(candidates("a", caret: 0), ["a"])
    }

    /// Offsets are UTF-16 and a character is asked about whole, so neither an emoji nor a combining
    /// accent shifts the characters around it.
    func test_candidates_keepComposedCharactersWhole() {
        let text = "a\u{1F600}e\u{301}"

        XCTAssertEqual(candidates(text, caret: (text as NSString).length), ["e\u{301}", "\u{1F600}", "a"])
    }

    func test_candidates_skipSpacesAndAttachments() {
        XCTAssertEqual(candidates("a\u{FFFC}\u{00A0}  ", caret: 5), ["a"])
        XCTAssertEqual(candidates("", caret: 0), [])
        XCTAssertEqual(candidates("   \n", caret: 4), [])
        XCTAssertEqual(candidates("ab", caret: 9), [], "a caret outside the text")
    }

    // MARK: - Cost and outcome

    func test_run_settlesAFieldInFourCalls() {
        for (offset, finding) in [(-1, shifted), (0, honest)] as [(CGFloat, ZeroLengthCaretFinding)] {
            let host = ScriptedHost("first line\n", lineOffset: offset)

            XCTAssertEqual(host.run(caret: 11), .witnessed(finding))
            XCTAssertEqual(host.asked.count, 4)
        }
    }

    /// The text can be a window of a long document; the host counts from the document's start.
    func test_run_asksInDocumentOffsets() {
        var asked: [Int] = []
        let probe = ZeroLengthCaretProbe(text: "ab\n", caret: 3, documentOffset: 5_000) { range in
            asked.append(range.location)
            return CGRect(x: 0, y: 0, width: 0, height: 0)
        }

        _ = probe.run(for: .zero)

        XCTAssertEqual(asked, [5_001, 5_001, 5_000, 5_000])
    }

    func test_run_looksPastOneUnusableBoxAndThenGivesUp() {
        let host = ScriptedHost("abcdefgh\n", lineOffset: -1)
        host.overrides[NSRange(location: 7, length: 1)] = CGRect(x: 0, y: 0, width: 90, height: 40)
        XCTAssertEqual(host.run(caret: 9), .witnessed(shifted))
        XCTAssertEqual(host.asked.count, 6)

        host.asked = []
        for location in 0..<8 {
            host.overrides[NSRange(location: location, length: 1)] = CGRect(x: 0, y: 0, width: 200, height: 40)
        }
        XCTAssertEqual(host.run(caret: 9), .noWitness(asked: true))
        XCTAssertEqual(host.asked.count, 6, "the bound on a first look")
    }

    /// The empty line below a heading, or one set tighter than the text above it: those characters show
    /// the shift but not how tall this line's text is drawn.
    func test_run_asksOnlyAboutLinesAsTallAsTheCarets() {
        let host = ScriptedHost("ab\n", lineOffset: -1)
        for location in 0..<2 {
            let box = host.trueCaret(at: location)
            host.overrides[NSRange(location: location, length: 0)] = CGRect(x: box.minX, y: 72, width: 0, height: 28)
        }

        XCTAssertEqual(host.run(caret: 3), .noWitness(asked: true))
        XCTAssertEqual(host.asked.count, 2, "one call shows the height, the character's box is not needed")
    }

    func test_run_disagreeingCharactersAreUnknown() {
        let host = ScriptedHost("ab\n", lineOffset: -1)
        host.overrides[NSRange(location: 0, length: 0)] = host.trueCaret(at: 0)

        XCTAssertEqual(
            host.run(caret: 3), .witnessed(ZeroLengthCaretFinding(verdict: .unknown, heightScale: 1))
        )
    }

    /// Each unanswered call may have waited for the whole messaging timeout, so there is no second.
    func test_run_stopsAtTheFirstUnansweredCall() {
        let host = ScriptedHost("ab\n", lineOffset: -1)
        host.overrides[NSRange(location: 1, length: 0)] = .some(nil)

        XCTAssertEqual(host.run(caret: 3), .declined)
        XCTAssertEqual(host.asked.count, 1)
    }

    func test_run_asksNothingInAnEmptyField() {
        let host = ScriptedHost("", lineOffset: -1)

        XCTAssertEqual(host.run(caret: 0), .noWitness(asked: false))
        XCTAssertTrue(host.asked.isEmpty)
    }

    // MARK: - The caret itself

    func test_correctedCaretBox_afterOneAndTwoReturns() {
        for text in ["one\n", "one\n\n", "one\ntwo"] {
            let host = ScriptedHost(text, lineOffset: -1)
            let caret = text == "one\ntwo" ? 4 : host.text.length
            let answer = host.trueCaret(at: caret).offsetBy(dx: 0, dy: -20)

            XCTAssertEqual(
                host.probe(caret: caret).correctedCaretBox(answer, finding: shifted), host.trueCaret(at: caret), text
            )
            XCTAssertEqual(host.asked.count, 1, "only the break's own caret is asked about")
        }
    }

    /// A field can be shifted and still answer the caret after its last newline for the line the
    /// newline closes. The caller's own path handles that one.
    func test_correctedCaretBox_refusesACaretStillOnTheLineAbove() {
        let host = ScriptedHost("one\n", lineOffset: -1)
        let answer = host.trueCaret(at: 3).offsetBy(dx: 0, dy: -20)

        XCTAssertNil(host.probe(caret: 4).correctedCaretBox(answer, finding: shifted))
    }

    /// Without the break's own line nothing says the caret left it, so the box is not vouched for.
    func test_correctedCaretBox_refusesACaretWhoseLineBreakIsNotPlaced() {
        let answers: [(String, CGRect?)] = [
            ("no answer", nil), ("no height", .zero), ("a whole line", CGRect(x: 0, y: 80, width: 300, height: 20))
        ]
        for (name, breakAnswer) in answers {
            let host = ScriptedHost("one\n", lineOffset: -1)
            host.overrides[NSRange(location: 3, length: 0)] = .some(breakAnswer)
            let answer = host.trueCaret(at: 4).offsetBy(dx: 0, dy: -20)

            XCTAssertNil(host.probe(caret: 4).correctedCaretBox(answer, finding: shifted), name)
        }
    }

    func test_correctedCaretBox_refusesACaretOutsideTheText() {
        let host = ScriptedHost("one", lineOffset: -1)

        XCTAssertNil(host.probe(caret: 9).correctedCaretBox(CGRect(x: 50, y: 80, width: 0, height: 20), finding: shifted))
        XCTAssertTrue(host.asked.isEmpty)
    }

    func test_correctedCaretBox_leavesAnHonestFieldAloneWithoutAsking() {
        let host = ScriptedHost("one\n", lineOffset: 0)

        XCTAssertNil(host.probe(caret: 4).correctedCaretBox(host.trueCaret(at: 4), finding: honest))
        XCTAssertTrue(host.asked.isEmpty)
    }

    func test_correctedCaretBox_withoutALineBreakAsksNothingMore() {
        let host = ScriptedHost("one two", lineOffset: -1)

        XCTAssertNotNil(host.probe(caret: 4).correctedCaretBox(host.trueCaret(at: 4), finding: shifted))
        XCTAssertTrue(host.asked.isEmpty)
    }
}
