import XCTest
@testable import Cotabby

/// Pins which request each kind of server gets first, and how a server's refusal of one field turns
/// into the next request. These rules decide whether a provider works at all, so each provider
/// quirk the dialect handles has a row here.
final class OpenAICompatibleRequestDialectTests: XCTestCase {
    func test_initial_startsOnlyOpenAIAndAzureChatOnMaxCompletionTokens() throws {
        struct Case {
            let url: String
            let mode: OpenAICompatibleAPIMode
            let expected: OpenAICompatibleRequestDialect
            init(_ url: String, _ mode: OpenAICompatibleAPIMode, _ expected: OpenAICompatibleRequestDialect) {
                self.url = url
                self.mode = mode
                self.expected = expected
            }
        }
        let cases: [Case] = [
            Case("https://api.openai.com/v1", .chatCompletions, .openAIChat),
            Case("https://API.OpenAI.com/v1/", .chatCompletions, .openAIChat),
            Case("https://my-resource.openai.azure.com/openai/v1", .chatCompletions, .openAIChat),
            Case("https://my-resource.services.ai.azure.com/openai/v1", .chatCompletions, .openAIChat),
            // OpenAI's legacy completions route takes max_tokens alone.
            Case("https://api.openai.com/v1", .completions, .standard),
            // Ollama ignores max_completion_tokens and would generate without a cap.
            Case("http://127.0.0.1:11434/v1", .chatCompletions, .standard),
            Case("http://localhost:1234/v1", .chatCompletions, .standard),
            Case("https://openrouter.ai/api/v1", .chatCompletions, .standard),
            Case("https://api.mistral.ai/v1", .chatCompletions, .standard),
            // A look-alike host is not OpenAI.
            Case("https://api.openai.com.example.net/v1", .chatCompletions, .standard)
        ]

        for testCase in cases {
            let configuration = try OpenAICompatibleEndpointConfiguration(
                baseURLString: testCase.url,
                modelName: "model",
                apiMode: testCase.mode
            )
            XCTAssertEqual(
                OpenAICompatibleRequestDialect.initial(for: configuration),
                testCase.expected,
                "\(testCase.url) \(testCase.mode)"
            )
        }
    }

    func test_adjusted_renamesTheCapWhenOpenAIRefusesMaxTokens() {
        // OpenAI's wording names both cap fields; the earlier one is the refused field.
        let rejection = OpenAICompatibleServerError(
            statusCode: 400,
            message: "Unsupported parameter: 'max_tokens' is not supported with this model. " +
                "Use 'max_completion_tokens' instead.",
            code: "unsupported_parameter",
            param: "max_tokens"
        )
        XCTAssertEqual(OpenAICompatibleRequestDialect.standard.adjusted(after: rejection), .openAIChat)

        let withoutParam = OpenAICompatibleServerError(statusCode: 400, message: rejection.message)
        XCTAssertEqual(
            OpenAICompatibleRequestDialect.standard.adjusted(after: withoutParam),
            .openAIChat,
            "The message alone is enough when the server sends no param field"
        )
    }

    func test_adjusted_fallsBackToMaxTokensWhenTheNewNameIsRefused() {
        let rejection = OpenAICompatibleServerError(
            statusCode: 422,
            message: "max_completion_tokens: Extra inputs are not permitted",
            code: "extra_forbidden",
            param: "max_completion_tokens"
        )
        XCTAssertEqual(
            OpenAICompatibleRequestDialect.openAIChat.adjusted(after: rejection)?.tokenLimitField,
            .maxTokens
        )
    }

    func test_adjusted_dropsSamplingOrReasoningWhenRefused() {
        let temperature = OpenAICompatibleServerError(
            statusCode: 400,
            message: "Unsupported value: 'temperature' does not support 0.1 with this model. " +
                "Only the default (1) value is supported.",
            code: "unsupported_value",
            param: "temperature"
        )
        let noSampling = OpenAICompatibleRequestDialect.openAIChat.adjusted(after: temperature)
        XCTAssertEqual(noSampling?.sendsSampling, false)
        XCTAssertEqual(noSampling?.tokenLimitField, .maxCompletionTokens, "Other fields are kept")

        let reasoning = OpenAICompatibleServerError(
            statusCode: 400,
            message: "reasoning_effort 'none' is not supported for this model; use low, medium, or high"
        )
        XCTAssertEqual(OpenAICompatibleRequestDialect.standard.adjusted(after: reasoning)?.sendsReasoningEffort, false)
    }

    func test_adjusted_leavesUnrelatedFailuresAlone() {
        let cases: [(OpenAICompatibleServerError, String)] = [
            (.init(statusCode: 401, message: "Incorrect API key provided"), "a bad key is not a field problem"),
            (.init(statusCode: 404, message: "The model 'gpt-x' does not exist"), "an unknown model is shown, not retried"),
            (.init(statusCode: 429, message: "Rate limit reached"), "rate limits are not retried"),
            (.init(statusCode: 400, message: "max_tokens must be less than or equal to 4096"),
             "a bad value for a supported field is not fixed by renaming it"),
            (.init(statusCode: 400, message: "Unsupported parameter: 'logprobs'", param: "logprobs"),
             "a field Cotabby does not send is not ours to adjust"),
            (.init(statusCode: 500, message: "max_tokens is not supported"), "server errors are not field rejections")
        ]

        for (rejection, label) in cases {
            XCTAssertNil(OpenAICompatibleRequestDialect.standard.adjusted(after: rejection), label)
        }
    }

    func test_adjusted_doesNotRenameACapWhoseValueIsRefused() {
        let message = "Invalid parameter: max_tokens must be less than or equal to 64"
        for code in ["invalid_value", nil] {
            let rejection = OpenAICompatibleServerError(
                statusCode: 400, message: message, code: code, param: "max_tokens"
            )
            XCTAssertNil(OpenAICompatibleRequestDialect.standard.adjusted(after: rejection), code ?? "no code")
        }

        let range = OpenAICompatibleServerError(
            statusCode: 400, message: "Invalid parameter: 'max_tokens' must be between 1 and 4096"
        )
        XCTAssertNil(OpenAICompatibleRequestDialect.standard.adjusted(after: range))

        // Dropping a sampling field does fix a refused value, so that fallback stays.
        let temperature = OpenAICompatibleServerError(
            statusCode: 400, message: "Invalid parameter: temperature must be at least 1", param: "temperature"
        )
        XCTAssertEqual(OpenAICompatibleRequestDialect.standard.adjusted(after: temperature)?.sendsSampling, false)
    }

    func test_adjusted_doesNotBlameItsOwnFieldWhenTheServerNamesTheUsers() {
        let message = "Unsupported parameter: use reasoning_effort instead."
        for param in ["thinking", "thinking.type"] {
            let rejection = OpenAICompatibleServerError(statusCode: 400, message: message, param: param)
            XCTAssertNil(OpenAICompatibleRequestDialect.standard.adjusted(after: rejection, userFields: ["thinking"]), param)
        }
        // A param that names nothing in the request still leaves the message to decide.
        let vague = OpenAICompatibleServerError(
            statusCode: 400, message: "Unsupported parameter: reasoning_effort", param: "body"
        )
        XCTAssertEqual(
            OpenAICompatibleRequestDialect.standard.adjusted(after: vague, userFields: ["thinking"])?.sendsReasoningEffort,
            false
        )
    }

    func test_adjusted_returnsNilOnceTheFieldIsAlreadyAdjusted() {
        let noReasoning = OpenAICompatibleRequestDialect(
            tokenLimitField: .maxTokens,
            sendsSampling: true,
            sendsReasoningEffort: false
        )
        let rejection = OpenAICompatibleServerError(
            statusCode: 400,
            message: "Unsupported parameter: reasoning_effort",
            param: "reasoning_effort"
        )
        XCTAssertNil(noReasoning.adjusted(after: rejection), "A field no longer sent cannot be refused again")
    }

    func test_sentFieldNames_listsOnlyWhatTheRequestCarries() {
        XCTAssertEqual(
            OpenAICompatibleRequestDialect.standard.sentFieldNames(mode: .chatCompletions),
            ["max_tokens", "temperature", "top_p", "reasoning_effort"]
        )
        XCTAssertEqual(
            OpenAICompatibleRequestDialect.standard.sentFieldNames(mode: .completions),
            ["max_tokens", "temperature", "top_p"]
        )
    }
}
