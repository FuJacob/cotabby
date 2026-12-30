import XCTest
@testable import Cotabby

/// Tests for the decode-time early-stop decision. These lock in that generation stops at a genuine
/// sentence boundary, stays running through abbreviations / decimals / initialisms, respects the
/// minimum-token guard that prevents degenerate instant stops, and stops immediately on template
/// scaffolding markers.
final class DecodeStopPolicyTests: XCTestCase {
    private typealias Reason = DecodeStopPolicy.StopReason

    func test_verdict_sentenceBoundaryDecisions() {
        // `minimumTokens` defaults to 2 unless a row overrides it.
        let cases: [(text: String, tokens: Int, minimum: Int?, expected: Reason?)] = [
            ("Hello there.", 3, nil, .sentenceBoundary),
            ("Are you sure?", 3, nil, .sentenceBoundary),
            ("That works!", 2, nil, .sentenceBoundary),
            ("All done. ", 3, nil, .sentenceBoundary),
            // Even a complete sentence should not stop before the minimum token count.
            ("Hello there.", 1, nil, nil),
            ("Hi.", 2, 3, nil),
            ("Hi.", 3, 3, .sentenceBoundary),
            // SentenceBoundaryClassifier keeps these mid-thought.
            ("Please meet Dr.", 3, nil, nil),
            ("Made in the U.S.", 4, nil, nil),
            ("Pi is about 3.14", 4, nil, nil),
            ("still going strong", 5, nil, nil)
        ]
        for testCase in cases {
            let verdict: Reason?
            if let minimum = testCase.minimum {
                verdict = DecodeStopPolicy.verdict(
                    accumulated: testCase.text,
                    tokensGenerated: testCase.tokens,
                    minimumTokens: minimum
                )
            } else {
                verdict = DecodeStopPolicy.verdict(accumulated: testCase.text, tokensGenerated: testCase.tokens)
            }
            XCTAssertEqual(
                verdict,
                testCase.expected,
                "\"\(testCase.text)\" tokens=\(testCase.tokens) minimum=\(testCase.minimum ?? 2)"
            )
        }
    }

    func test_verdict_everyStopMarkerStopsEvenBelowTheMinimum() {
        // A stop marker means the model believes the turn is over; the minimum-token guard only
        // protects the sentence-boundary heuristic, never delays a marker stop.
        for marker in ["<|im_end|>", "<|endoftext|>", "<|end|>", "<end_of_turn>", "<|eot_id|>"] {
            XCTAssertEqual(
                DecodeStopPolicy.verdict(accumulated: "Sounds good\(marker)", tokensGenerated: 0, minimumTokens: 3),
                .scaffoldingMarker,
                marker
            )
        }
    }

    func test_verdict_markerTakesPrecedenceOverASentenceBoundary() {
        XCTAssertEqual(
            DecodeStopPolicy.verdict(accumulated: "Done.<|im_end|>", tokensGenerated: 5),
            .scaffoldingMarker
        )
    }

    func test_verdict_markerMustBeCompleteInTheAccumulatedText() {
        // The marker can arrive split across token pieces; only the accumulated text matters.
        XCTAssertNil(DecodeStopPolicy.verdict(accumulated: "Done<|im_", tokensGenerated: 3))
        XCTAssertEqual(
            DecodeStopPolicy.verdict(accumulated: "Done<|im_end|>", tokensGenerated: 4),
            .scaffoldingMarker
        )
    }

    func test_verdict_angleBracketTextThatIsNotAMarkerDoesNotStop() {
        // `</s>` is deliberately not a stop marker (it is the closing HTML strikethrough tag).
        XCTAssertNil(DecodeStopPolicy.verdict(accumulated: "<s>old</s> new", tokensGenerated: 5))
        XCTAssertNil(DecodeStopPolicy.verdict(accumulated: "if a <b", tokensGenerated: 1))
    }

    func test_stopReason_rawValuesMatchTheDecodeLogContract() {
        // These strings land in the decode log's `stop_reason` field that jq recipes filter on.
        XCTAssertEqual(Reason.sentenceBoundary.rawValue, "sentence_boundary")
        XCTAssertEqual(Reason.scaffoldingMarker.rawValue, "scaffolding_marker")
        XCTAssertEqual(Reason.blankLine.rawValue, "blank_line")
    }

    func testSentenceStopWaitsForTheMinimumWordCount() {
        // "report." is a sentence end after one word; with a four-word minimum decoding continues.
        XCTAssertNil(DecodeStopPolicy.verdict(accumulated: " report.", tokensGenerated: 3, minimumWords: 4))
        XCTAssertEqual(
            DecodeStopPolicy.verdict(accumulated: " the report by Friday.", tokensGenerated: 6, minimumWords: 4),
            .sentenceBoundary
        )
    }

    func test_verdict_blankLineStopsMultiLineAfterContentEvenBelowMinimumWords() {
        // Normalizer truncates multi-line completions at the first blank line after content, so
        // decoding a second paragraph after `\n\n` is always discarded work.
        XCTAssertEqual(
            DecodeStopPolicy.verdict(accumulated: " meeting?\n\n", tokensGenerated: 3, minimumWords: 4, singleLine: false),
            .blankLine
        )
        XCTAssertEqual(
            DecodeStopPolicy.verdict(accumulated: " done\r\n\r\n", tokensGenerated: 2, minimumWords: 4, singleLine: false),
            .blankLine
        )
        // Leading blank lines are stripped before the normalizer's paragraph cut; never stop there.
        XCTAssertNil(
            DecodeStopPolicy.verdict(accumulated: "\n\nYes, I can", tokensGenerated: 4, minimumWords: 4, singleLine: false)
        )
        // Single-line completions do not use the multi-line blank-line stop.
        XCTAssertNil(
            DecodeStopPolicy.verdict(accumulated: " meeting?\n\n", tokensGenerated: 3, minimumWords: 4, singleLine: true)
        )
        // Respects minimumTokens (used by decode throughput microbench to disable early stops).
        XCTAssertNil(
            DecodeStopPolicy.verdict(accumulated: " meeting?\n\n", tokensGenerated: 3, minimumTokens: 10_000, singleLine: false)
        )
        // Does not stop inside think/control-marker text or after a leading scaffolding label.
        XCTAssertNil(
            DecodeStopPolicy.verdict(accumulated: "<think>plan\n\nstep 2", tokensGenerated: 5, minimumWords: 4, singleLine: false)
        )
        XCTAssertNil(
            DecodeStopPolicy.verdict(accumulated: "Task:\n\nreal text", tokensGenerated: 4, minimumWords: 4, singleLine: false)
        )
    }

    /// The stop may only skip text the normalizer throws away. Each case replays a completion as it
    /// would stream in and checks that cutting it at the stop shows the same suggestion.
    @MainActor
    func test_verdict_blankLineStopNeverChangesTheShownSuggestion() {
        let cases: [(preceding: String, raw: String, stops: Bool)] = [
            ("Let me know if ", "that works.\n\nBest regards", true),
            ("Items:\n\nmilk", " and eggs\n\nbread and butter", true),
            ("Let me know if ", "\n\nthat works for you", false),
            ("Let me know if ", "Continuation:\n\nthat works for you", false),
            ("Let me know if ", "<think>plan\n\nmore</think>that works for you", false),
            // The model repeats the writer's own two paragraphs before continuing them.
            ("Hi Sam,\n\nThanks", "Hi Sam,\n\nThanks for the quick reply", false),
            // The model repeats the writer's text and starts a new paragraph.
            ("Hi Sam,", "Hi Sam,\n\nThanks for the update", false),
            ("Let me know if ", "Let me know if \n\nthat works", false),
            ("Let me know if ", "Let me know if that works.\n\nBest regards", true)
        ]
        for testCase in cases {
            let request = CotabbyTestFixtures.suggestionRequest(
                prefixText: testCase.preceding, prompt: "Format: email\n" + testCase.preceding,
                precedingText: testCase.preceding, isMultiLineEnabled: true
            )
            var streamed = ""
            var stopped = false
            for (index, character) in testCase.raw.enumerated() {
                streamed.append(character)
                if DecodeStopPolicy.verdict(
                    accumulated: streamed, tokensGenerated: index + 1, minimumWords: 100, prompt: request.prompt
                ) == .blankLine {
                    stopped = true
                    break
                }
            }
            XCTAssertEqual(stopped, testCase.stops, testCase.raw)
            let shown = SuggestionTextNormalizer.normalizeDetailed(streamed, for: request).text
            XCTAssertFalse(shown.isEmpty, testCase.raw)
            XCTAssertEqual(
                shown, SuggestionTextNormalizer.normalizeDetailed(testCase.raw, for: request).text, testCase.raw
            )
        }
    }
}
