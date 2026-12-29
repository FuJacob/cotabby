import XCTest
@testable import Cotabby

/// Extra request fields must validate before they are saved and must never touch the fields that
/// carry the user's text, the stream, or the output budget.
final class OpenAICompatibleExtraParametersTests: XCTestCase {
    func test_acceptsObjectsAndTreatsBlankAsNone() throws {
        let deepSeek = try OpenAICompatibleExtraParameters(text: #" {"thinking": {"type": "disabled"}} "#)
        XCTAssertEqual(deepSeek.fieldNames, ["thinking"])
        XCTAssertFalse(deepSeek.isEmpty)

        XCTAssertEqual(try OpenAICompatibleExtraParameters(text: "  \n"), .none)
        XCTAssertEqual(try OpenAICompatibleExtraParameters(text: "{}"), .none)
    }

    func test_rejectsNonObjectsReservedFieldsAndOversizedText() {
        XCTAssertThrowsError(try OpenAICompatibleExtraParameters(text: "[1, 2]")) {
            XCTAssertEqual($0 as? OpenAICompatibleExtraParameters.ValidationError, .notAnObject)
        }
        XCTAssertThrowsError(try OpenAICompatibleExtraParameters(text: #"{"thinking": "#)) {
            XCTAssertEqual($0 as? OpenAICompatibleExtraParameters.ValidationError, .notAnObject)
        }
        for field in ["model", "messages", "prompt", "stream", "n", "max_tokens", "max_completion_tokens"] {
            XCTAssertThrowsError(try OpenAICompatibleExtraParameters(text: #"{"\#(field)": 1}"#), field) {
                XCTAssertEqual($0 as? OpenAICompatibleExtraParameters.ValidationError, .reservedField(field))
            }
        }
        let huge = #"{"pad": ""# + String(repeating: "x", count: 5_000) + #""}"#
        XCTAssertThrowsError(try OpenAICompatibleExtraParameters(text: huge)) {
            XCTAssertEqual($0 as? OpenAICompatibleExtraParameters.ValidationError, .tooLong)
        }
    }

    func test_rejectsEchoUnlessItIsSwitchedOff() throws {
        for value in ["true", "1", "0", #""true""#] {
            XCTAssertThrowsError(try OpenAICompatibleExtraParameters(text: #"{"echo": \#(value)}"#), value) {
                XCTAssertEqual($0 as? OpenAICompatibleExtraParameters.ValidationError, .echoesPrompt)
            }
        }
        for value in ["false", "null"] {
            XCTAssertEqual(try OpenAICompatibleExtraParameters(text: #"{"echo": \#(value)}"#).fieldNames, ["echo"])
        }
    }

    func test_equalityMeansTheSameBytesAreSent() throws {
        let body = Data(#"{"model":"m"}"#.utf8)
        func compare(_ left: String, _ right: String) throws -> (equal: Bool, sameBytes: Bool) {
            let first = try OpenAICompatibleExtraParameters(text: left)
            let second = try OpenAICompatibleExtraParameters(text: right)
            return (first == second, try first.merged(into: body) == second.merged(into: body))
        }

        let reordered = try compare(#"{"a":1,"b":{"c":2,"d":3}}"#, #"{ "b": {"d": 3, "c": 2}, "a": 1 }"#)
        XCTAssertTrue(reordered.equal)
        XCTAssertTrue(reordered.sameBytes)
        for (left, right) in [("true", "1"), ("false", "0"), ("1", "1.0"), ("1", "\"1\""), ("[1,2]", "[2,1]")] {
            let result = try compare(#"{"a":\#(left)}"#, #"{"a":\#(right)}"#)
            XCTAssertEqual(result.equal, result.sameBytes, "\(left) and \(right)")
        }
        XCTAssertFalse(try compare(#"{"a":true}"#, #"{"a":1}"#).equal)
    }

    func test_mergeAddsFieldsAndOverridesSamplingOrReasoning() throws {
        let body = Data(#"{"model":"m","reasoning_effort":"none","temperature":0.1}"#.utf8)
        let extra = try OpenAICompatibleExtraParameters(text: #"{"reasoning_effort":"low","options":{"num_ctx":2048}}"#)

        let merged = try XCTUnwrap(JSONSerialization.jsonObject(with: extra.merged(into: body)) as? [String: Any])
        XCTAssertEqual(merged["model"] as? String, "m")
        XCTAssertEqual(merged["reasoning_effort"] as? String, "low")
        XCTAssertEqual(merged["temperature"] as? Double, 0.1)
        XCTAssertEqual((merged["options"] as? [String: Any])?["num_ctx"] as? Int, 2048)

        XCTAssertEqual(try OpenAICompatibleExtraParameters.none.merged(into: body), body, "No fields, no rewrite")
    }
}
