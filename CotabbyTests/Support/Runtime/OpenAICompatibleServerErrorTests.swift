import XCTest
@testable import Cotabby

/// Each error shape a real OpenAI-compatible server sends must reduce to the server's own words,
/// because that text is what the user sees when suggestions stop.
final class OpenAICompatibleServerErrorTests: XCTestCase {
    func test_parsesOpenAIStyleErrors() {
        let body = #"{"error":{"message":"Unsupported parameter: 'max_tokens'.","type":"invalid_request_error","# +
            #""param":"max_tokens","code":"unsupported_parameter"}}"#
        let error = OpenAICompatibleServerError(statusCode: 400, body: Data(body.utf8))
        XCTAssertEqual(error.message, "Unsupported parameter: 'max_tokens'.")
        XCTAssertEqual(error.code, "unsupported_parameter")
        XCTAssertEqual(error.param, "max_tokens")
        XCTAssertEqual(
            error.userFacingDescription,
            "The server rejected the request (HTTP 400): Unsupported parameter: 'max_tokens'."
        )

        let typeOnly = OpenAICompatibleServerError(
            statusCode: 401,
            body: Data(#"{"error":{"message":"bad key","type":"invalid_api_key","param":null,"code":null}}"#.utf8)
        )
        XCTAssertEqual(typeOnly.code, "invalid_api_key", "type stands in when code is null")
        XCTAssertNil(typeOnly.param)
    }

    func test_parsesOllamaFastAPIAndPlainBodies() {
        let ollama = OpenAICompatibleServerError(
            statusCode: 404,
            body: Data(#"{"error":"model \"qwen\" not found, try pulling it first"}"#.utf8)
        )
        XCTAssertEqual(ollama.message, #"model "qwen" not found, try pulling it first"#)

        let fastAPI = OpenAICompatibleServerError(
            statusCode: 422,
            body: Data((#"{"detail":[{"type":"extra_forbidden","loc":["body","reasoning_effort"],"# +
                #""msg":"Extra inputs are not permitted"}]}"#).utf8)
        )
        XCTAssertEqual(fastAPI.param, "reasoning_effort")
        XCTAssertEqual(fastAPI.code, "extra_forbidden")
        XCTAssertEqual(fastAPI.message, "reasoning_effort: Extra inputs are not permitted")

        let plain = OpenAICompatibleServerError(statusCode: 502, body: Data("Bad Gateway\n\n".utf8))
        XCTAssertEqual(plain.message, "Bad Gateway")

        let empty = OpenAICompatibleServerError(statusCode: 500, body: Data())
        XCTAssertEqual(empty.message, "")
        XCTAssertEqual(empty.userFacingDescription, "The server returned HTTP 500.")
    }

    func test_longPlainBodyCutInsideACharacterKeepsItsMessage() {
        // 错 is three bytes, so the 4,096-byte excerpt ends one byte into a character.
        let body = Data(String(repeating: "错", count: 1_500).utf8)
        let error = OpenAICompatibleServerError(statusCode: 500, body: body)
        XCTAssertTrue(error.message.hasPrefix("错错错"))

        let binary = OpenAICompatibleServerError(statusCode: 500, body: Data(repeating: 0xFF, count: 5_000))
        XCTAssertEqual(binary.message, "", "A body that is not text still leaves only the status")
    }

    func test_boundsLongBodies() {
        let page = String(repeating: "<div>error</div>", count: 200)
        let error = OpenAICompatibleServerError(statusCode: 500, body: Data(page.utf8))
        XCTAssertLessThanOrEqual(error.message.count, OpenAICompatibleServerError.maximumMessageLength + 1)
        XCTAssertTrue(error.message.hasSuffix("…"))
    }

    func test_validationErrorKeepsTheWholeFieldPath() {
        func param(_ location: String) -> String? {
            OpenAICompatibleServerError(
                statusCode: 422,
                body: Data(#"{"detail":[{"type":"extra_forbidden","loc":\#(location),"msg":"Not permitted"}]}"#.utf8)
            ).param
        }

        XCTAssertEqual(param(#"["body","generation_config","temperature"]"#), "generation_config.temperature")
        XCTAssertEqual(param(#"["body","messages",0,"role"]"#), "messages.0.role")
        XCTAssertEqual(param(#"["body"]"#), "body")
        XCTAssertNil(param("[]"))
    }
}
