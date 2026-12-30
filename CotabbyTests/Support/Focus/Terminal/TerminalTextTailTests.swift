import Foundation
import XCTest
@testable import Cotabby

/// `TerminalTextTail`: the end of a text whose reported length is too short.
final class TerminalTextTailTests: XCTestCase {
    /// Answers like Ghostty's text area: the length in characters, ranges in UTF-16 units, and nothing
    /// for a range that leaves the text. Whether one that cuts a character is answered depends on the
    /// Swift runtime, so `isStrict` stands for the one that refuses.
    private func tail(of text: String, isStrict: Bool = true, reads: ((Int) -> Void)? = nil) -> TerminalTextTail? {
        var count = 0
        defer { reads?(count) }
        return TerminalTextTail.read(characterCount: text.count, now: { 0 }) { range in
            count += 1
            guard NSMaxRange(range) <= text.utf16.count, let swiftRange = Range(range, in: text) else { return nil }
            let cuts = [range.location, NSMaxRange(range)].contains { offset in
                String.Index(utf16Offset: offset, in: text).samePosition(in: text) == nil
            }
            return isStrict && cuts ? nil : String(text[swiftRange])
        }
    }

    func test_plainTextIsReadInOneShortPass() throws {
        let text = "$ make\ndone\n$ git che"
        var reads = 0
        let tail = try XCTUnwrap(tail(of: text) { reads = $0 })
        XCTAssertEqual(tail.text, text)
        XCTAssertTrue(tail.isComplete)
        XCTAssertLessThanOrEqual(reads, 30, "each read is a round trip to the terminal")
    }

    /// Each emoji makes the reported length one or more units short of the real end.
    func test_emojiInTheScrollbackDoNotCutTheLineBeingTyped() throws {
        for emoji in ["🚀", "👨‍👩‍👧‍👦", "🇨🇦"] {
            for count in [1, 2, 7, 60, 700, 9000] {
                let text = String(repeating: "\(emoji) deployed\n", count: count) + "$ git che"
                for isStrict in [true, false] {
                    let tail = try XCTUnwrap(tail(of: text, isStrict: isStrict), "\(emoji) x \(count)")
                    XCTAssertTrue(tail.text.hasSuffix("\n$ git che"), "\(emoji) x \(count)")
                    XCTAssertEqual(NSMaxRange(tail.range), text.utf16.count, "\(emoji) x \(count)")
                    XCTAssertLessThanOrEqual(tail.text.utf16.count, TerminalTextTail.maximumLength)
                }
            }
        }
    }

    func test_anEmojiAtTheVeryEndIsFound() throws {
        let text = "$ echo 🚀🚀"
        XCTAssertEqual(try XCTUnwrap(tail(of: text)).text, text)
    }

    func test_aLongScrollbackIsReadOnlyAtItsEnd() throws {
        let text = String(repeating: "x", count: 100_000) + "\n$ ls"
        let tail = try XCTUnwrap(tail(of: text))
        XCTAssertEqual(tail.text.utf16.count, TerminalTextTail.maximumLength)
        XCTAssertFalse(tail.isComplete)
        XCTAssertEqual((text as NSString).substring(with: tail.range), tail.text)
    }

    func test_noAnswerIsNoTail() {
        XCTAssertNil(TerminalTextTail.read(characterCount: 0, now: { 0 }) { _ in "" })
        XCTAssertNil(TerminalTextTail.read(characterCount: 50, now: { 0 }) { _ in nil })
    }

    // MARK: - A slow terminal

    /// Reads a text whose every answer takes `seconds`; `answers` is how many come before the rest time out.
    private func slowRead(secondsPerRead seconds: TimeInterval, answers: Int = .max) -> (tail: TerminalTextTail?, took: TimeInterval, reads: Int) {
        let text = String(repeating: "🚀 deployed\n", count: 700) + "$ git che"
        var clock: TimeInterval = 10
        var reads = 0
        let tail = TerminalTextTail.read(characterCount: text.count, now: { clock }) { range in
            reads += 1
            guard reads <= answers else {
                clock += 0.05
                return nil
            }
            clock += seconds
            return Range(range, in: text).map { String(text[$0]) }
        }
        return (tail, clock - 10, reads)
    }

    /// "Past the end" and "no answer in time" look the same, and searching on would hold up the app.
    func test_aTerminalThatDoesNotAnswerIsAskedOnce() {
        let result = slowRead(secondsPerRead: 0, answers: 0)
        XCTAssertNil(result.tail)
        XCTAssertEqual(result.reads, 1)
        XCTAssertEqual(slowRead(secondsPerRead: 0, answers: 5).reads, 6, "one that stops answering halfway")
    }

    func test_theWholeSearchHasATimeBudget() {
        let result = slowRead(secondsPerRead: 0.02)
        XCTAssertNil(result.tail)
        XCTAssertLessThanOrEqual(result.took, TerminalTextTail.timeBudget + 0.05)
        XCTAssertNotNil(slowRead(secondsPerRead: 0.001).tail, "an ordinary terminal is well inside it")
    }
}
