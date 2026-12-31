import XCTest
@testable import Cotabby

/// Tests for `TriggerPrefixSuppressionPolicy`: token-start trigger matching, leading prose
/// openers, mid-word exclusions, whitespace recovery, inline-command sigil coordination, and
/// preference-list normalization.
final class TriggerPrefixSuppressionPolicyTests: XCTestCase {
    // MARK: - Trigger matching

    func test_isSuppressed_matchesActiveTokenStartingWithConfiguredPrefix() {
        let prefixes = TriggerPrefixSuppressionPolicy.defaultPrefixes

        for text in ["@", "@y", "@yuriy-kuzmin", "Hey @yur", "line one\n@alice", "tab\t@bob"] {
            XCTAssertTrue(
                TriggerPrefixSuppressionPolicy.isSuppressed(precedingText: text, prefixes: prefixes),
                text.debugDescription
            )
        }
    }

    func test_isSuppressed_resumesOnceWhitespaceEndsTheTriggerToken() {
        let prefixes = TriggerPrefixSuppressionPolicy.defaultPrefixes

        for text in ["@yuriy-kuzmin ", "@yuriy-kuzmin\n", "@yuriy-kuzmin I'm not sure if this is a bug"] {
            XCTAssertFalse(
                TriggerPrefixSuppressionPolicy.isSuppressed(precedingText: text, prefixes: prefixes),
                text.debugDescription
            )
        }
    }

    func test_isSuppressed_stripsLeadingProseOpenersBeforeMatching() {
        let prefixes = TriggerPrefixSuppressionPolicy.defaultPrefixes

        for text in ["(@alice", "Hey [@alice", "Say \"@alice", "Say '@alice", "“@alice", "‘@alice", "([\"@alice"] {
            XCTAssertTrue(
                TriggerPrefixSuppressionPolicy.isSuppressed(precedingText: text, prefixes: prefixes),
                text.debugDescription
            )
        }

        // Openers alone without a trigger prefix must not suppress.
        for text in ["(", "[", "(\"", "Hey (word"] {
            XCTAssertFalse(
                TriggerPrefixSuppressionPolicy.isSuppressed(precedingText: text, prefixes: prefixes),
                text.debugDescription
            )
        }
    }

    func test_isSuppressed_matchesOpenerShapedTriggersBeforeStrippingOpeners() {
        let prefixes = ["[["]

        XCTAssertTrue(TriggerPrefixSuppressionPolicy.isSuppressed(precedingText: "See [[Note", prefixes: prefixes))
        XCTAssertTrue(TriggerPrefixSuppressionPolicy.isSuppressed(precedingText: "See ([[Note", prefixes: prefixes))
        XCTAssertFalse(TriggerPrefixSuppressionPolicy.isSuppressed(precedingText: "See [Note", prefixes: prefixes))
    }

    func test_isSuppressed_ignoresMidWordOccurrences() {
        let prefixes = ["@", "#", "/", ":"]

        for text in [
            "alice@example.com",
            "foo@bar",
            "foo(@bar",
            "issue#123",
            "https://example.com/path",
            "meeting at 12:30",
            "array[0]@idx"
        ] {
            XCTAssertFalse(
                TriggerPrefixSuppressionPolicy.isSuppressed(precedingText: text, prefixes: prefixes),
                text.debugDescription
            )
        }
    }

    func test_isSuppressed_respectsMultipleAndCustomPrefixesAndEmptyList() {
        let prefixes = ["@", "#", "/", ":", "r/"]

        for text in ["Check #general", "Run /remind", "Add :thumbs", "See r/swift"] {
            XCTAssertTrue(
                TriggerPrefixSuppressionPolicy.isSuppressed(precedingText: text, prefixes: prefixes),
                text.debugDescription
            )
        }
        for text in ["", "   ", "Hey @alice", "Check #general"] {
            XCTAssertFalse(
                TriggerPrefixSuppressionPolicy.isSuppressed(precedingText: text, prefixes: []),
                text.debugDescription
            )
        }
    }

    // MARK: - Inline command coordination

    func test_suppressesInlineTrigger_matchesConfiguredEmojiAndMacroSigils() {
        XCTAssertFalse(TriggerPrefixSuppressionPolicy.suppressesInlineTrigger(":", prefixes: ["@"]))
        XCTAssertFalse(TriggerPrefixSuppressionPolicy.suppressesInlineTrigger("/", prefixes: ["@"]))
        XCTAssertTrue(TriggerPrefixSuppressionPolicy.suppressesInlineTrigger(":", prefixes: ["@", ":"]))
        XCTAssertTrue(TriggerPrefixSuppressionPolicy.suppressesInlineTrigger("/", prefixes: ["@", "/"]))
        XCTAssertFalse(TriggerPrefixSuppressionPolicy.suppressesInlineTrigger("/", prefixes: ["/remind"]))
        XCTAssertFalse(TriggerPrefixSuppressionPolicy.suppressesInlineTrigger("", prefixes: ["@"]))
    }

    // MARK: - Normalization

    func test_normalize_trimsDropsEmptyDeduplicatesAndBounds() {
        let raw = ["  @  ", "", "   \n\t ", "#", "@", " / ", "#"]
        XCTAssertEqual(TriggerPrefixSuppressionPolicy.normalize(raw), ["@", "#", "/"])

        let overlong = String(repeating: "x", count: TriggerPrefixSuppressionPolicy.maxPrefixLength + 10)
        XCTAssertEqual(
            TriggerPrefixSuppressionPolicy.normalize([overlong]),
            [String(repeating: "x", count: TriggerPrefixSuppressionPolicy.maxPrefixLength)]
        )

        let tooMany = (0..<(TriggerPrefixSuppressionPolicy.maxPrefixes + 5)).map { "p\($0)" }
        XCTAssertEqual(TriggerPrefixSuppressionPolicy.normalize(tooMany).count, TriggerPrefixSuppressionPolicy.maxPrefixes)
    }

    func test_normalize_dropsPrefixesThatCouldNeverMatchBecauseTheyContainWhitespace() {
        XCTAssertEqual(
            TriggerPrefixSuppressionPolicy.normalize(["@team name", "a\tb", "a\u{00A0}b", "@", "a,b", ","]),
            ["@", "a,b", ","]
        )
    }

    func test_normalize_isIdempotent() {
        // Cut to the length bound, the first of these would end in a space.
        for raw in ["abcdefghijklmno z", "  abcdefghijklmnopqrst  ", " @ "] {
            let once = TriggerPrefixSuppressionPolicy.normalize([raw])
            XCTAssertEqual(TriggerPrefixSuppressionPolicy.normalize(once), once, raw.debugDescription)
        }
        XCTAssertEqual(TriggerPrefixSuppressionPolicy.normalize(["abcdefghijklmno z"]), [])
    }
}
