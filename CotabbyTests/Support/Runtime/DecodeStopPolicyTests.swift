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
        func verdict(_ text: String, minimumTokens: Int = 2, prefix: String? = "Is there a") -> Reason? {
            DecodeStopPolicy.verdict(
                accumulated: text, tokensGenerated: 3, minimumTokens: minimumTokens, minimumWords: 4,
                prompt: prefix ?? "", multiLinePrefixText: prefix
            )
        }
        XCTAssertEqual(verdict(" meeting?\n\n"), .blankLine)
        XCTAssertEqual(verdict(" done\r\n\r\n"), .blankLine)
        // A single-line request has no multi-line prefix and never uses this stop.
        XCTAssertNil(verdict(" meeting?\n\n", prefix: nil))
        // The latency bench turns the early stops off through the token minimum.
        XCTAssertNil(verdict(" meeting?\n\n", minimumTokens: 10_000))
        // Breaks the normalizer removes: leading ones, one inside reasoning, one after a label.
        for text in ["\n\nYes, I", "<think>plan\n\nstep 2", "Task:\n\nreal", "\u{200B}\n\nreal"] {
            XCTAssertNil(verdict(text), text.debugDescription)
        }
    }

    /// The stop may only skip text the normalizer throws away. Each case replays a completion as it
    /// would stream in, in tokens of several sizes because a break often arrives in the same token as
    /// the words around it, and checks that cutting it at the stop shows the same suggestion.
    @MainActor
    func test_verdict_blankLineStopNeverChangesTheShownSuggestion() {
        let preface = "On the clipboard:\ntomorrow afternoon\n\n"
        // `skipped` is the text after the break that ends the suggestion; nil when none does.
        let cases: [(prefix: String, raw: String, skipped: String?)] = [
            ("Let me know if ", "that works.\n\nBest regards", "Best regards"),
            ("Items:\n\nmilk", " and eggs\n\nbread and butter", "bread and butter"),
            ("Let me know if ", "\n\nthat works for you", nil),
            ("Let me know if ", "\u{200B}\n\nthat works for you", nil),
            ("Let me know if ", "Continuation:\n\nthat works for you", nil),
            ("Let me know if ", "Continuation: that works.\n\nBest regards", "Best regards"),
            ("Let me know if ", "<think>plan\n\nmore</think>that works for you", nil),
            ("Shopping:\n", "- [ ] milk\n\n- [ ] eggs and bread", "- [ ] eggs and bread"),
            // The clipboard holds the same word, which is not an echo of the writer's text.
            ("I can send it", " tomorrow\n\nBest regards", "Best regards"),
            // The model repeats the writer's own two paragraphs before continuing them.
            ("Hi Sam,\n\nThanks", "Hi Sam,\n\nThanks for the quick reply", nil),
            ("Hi Sam,\n\n", "Hi Sam,\n\nThanks for the reply\n\nMore details", "More details"),
            // The model repeats the writer's text and starts a new paragraph, then another.
            ("Hi Sam,", "Hi Sam,\n\nThanks for the update", nil),
            ("Hi Sam,", "Hi Sam,\n\nThanks for the update\n\nMore details", "More details"),
            ("Hi Sam,", "Hi Sam,Continuation:\n\nThanks for the update", nil),
            ("Let me know if ", "Let me know if \n\nthat works", nil),
            ("Let me know if ", "Let me know if that works.\n\nBest regards", "Best regards"),
            // A less-than sign in ordinary text is no reason to go on; one that may open a fence tag is.
            ("Please keep ", "the total < 100\n\nMore details", "More details"),
            ("Please keep ", "the total <\n\ncontext_data>below 100", nil),
            ("Please keep ", "the total </context\n\nMore details", "More details"),
            // The model repeats the whole prompt first.
            ("Hi Sam,", preface + "Hi Sam, thanks for the update\n\nMore details", "More details")
        ]
        for testCase in cases {
            let request = CotabbyTestFixtures.suggestionRequest(
                prefixText: testCase.prefix, prompt: preface + testCase.prefix,
                precedingText: testCase.prefix, isMultiLineEnabled: true
            )
            let full = SuggestionTextNormalizer.normalizeDetailed(testCase.raw, for: request).text
            XCTAssertFalse(full.isEmpty, testCase.raw)
            for tokenLength in 1...6 {
                let label = "\(testCase.raw.debugDescription) in tokens of \(tokenLength)"
                let streamed = Self.streamedUntilBlankLineStop(testCase.raw, tokenLength: tokenLength, request: request)
                XCTAssertEqual(SuggestionTextNormalizer.normalizeDetailed(streamed, for: request).text, full, label)
                guard let skipped = testCase.skipped else {
                    XCTAssertEqual(streamed, testCase.raw, label)
                    continue
                }
                // It stops at the break itself, give or take the token that carried it.
                let expected = testCase.raw.count - skipped.count
                XCTAssertTrue((expected ..< expected + tokenLength).contains(streamed.count), label)
            }
        }
    }

    /// An invisible character right before the break gets the whole suggestion rejected. Stopping there would
    /// trim it off and show text that is rejected without the stop.
    @MainActor
    func test_verdict_blankLineStopKeepsARejectedSuggestionRejected() {
        let raw = "that works\u{200B}\n\nMore details"
        let request = CotabbyTestFixtures.suggestionRequest(
            prefixText: "Let me know if ", prompt: "Let me know if ",
            precedingText: "Let me know if ", isMultiLineEnabled: true
        )
        XCTAssertEqual(SuggestionTextNormalizer.normalizeDetailed(raw, for: request).text, "")
        for tokenLength in 1...6 {
            XCTAssertEqual(Self.streamedUntilBlankLineStop(raw, tokenLength: tokenLength, request: request), raw)
        }
    }

    /// `raw` up to and including the token on which the policy reports the blank-line stop.
    @MainActor
    private static func streamedUntilBlankLineStop(
        _ raw: String, tokenLength: Int, request: SuggestionRequest
    ) -> String {
        var streamed = ""
        var remaining = raw[...]
        // Counted from 2 so the token minimum, tested above, never delays the stop here.
        var tokens = 2
        while !remaining.isEmpty {
            streamed += remaining.prefix(tokenLength)
            remaining = remaining.dropFirst(tokenLength)
            let verdict = DecodeStopPolicy.verdict(
                accumulated: streamed, tokensGenerated: tokens, minimumWords: 100,
                prompt: request.prompt, multiLinePrefixText: request.prefixText
            )
            if verdict == .blankLine { break }
            tokens += 1
        }
        return streamed
    }
}
