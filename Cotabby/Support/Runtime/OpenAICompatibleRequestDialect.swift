import Foundation

/// Which optional request fields Cotabby sends to one OpenAI-compatible server, and under which names.
///
/// Why this exists as its own type: "OpenAI-compatible" is a convention, not a standard, and the
/// servers disagree about the fields Cotabby needs.
/// - The output cap is `max_tokens` almost everywhere (Ollama reads nothing else and generates
///   without a cap when it is missing; Mistral rejects unknown fields with a 422), but OpenAI's and
///   Azure's reasoning models reject `max_tokens` and accept only `max_completion_tokens`.
/// - `temperature` and `top_p` are accepted by most servers and refused by some reasoning models.
/// - `reasoning_effort: "none"` turns thinking off on Ollama, llama.cpp, vLLM, OpenAI's newer small
///   models, DeepSeek and others, but Together, several Groq, xAI and Cerebras models, and OpenAI's
///   larger reasoning models refuse it.
/// No single request works everywhere, so the client starts from the request a server is known to
/// accept (`initial(for:)`) and, when a server refuses one of these fields by name, retries
/// with the field renamed or dropped (`adjusted(after:)`). The rules are pure and deterministic so
/// every provider's behavior is pinned by a unit test rather than discovered by users.
///
/// It is a plain value: created per request from the configuration, remembered per server and model
/// by `OpenAICompatibleDialectMemory` once a server has corrected it, and owned by nothing else.
nonisolated struct OpenAICompatibleRequestDialect: Hashable, Sendable {
    /// The JSON key that carries the output-token cap.
    enum TokenLimitField: String, Sendable {
        case maxTokens = "max_tokens"
        case maxCompletionTokens = "max_completion_tokens"
    }

    var tokenLimitField: TokenLimitField
    /// Whether `temperature` and `top_p` are sent. Dropping them falls back to the server's defaults.
    var sendsSampling: Bool
    /// Whether chat requests carry `reasoning_effort: "none"`. Legacy completions never do.
    var sendsReasoningEffort: Bool

    /// The request Cotabby has always sent; accepted by local servers and most hosted services.
    static let standard = OpenAICompatibleRequestDialect(
        tokenLimitField: .maxTokens,
        sendsSampling: true,
        sendsReasoningEffort: true
    )

    /// OpenAI and Azure OpenAI chat: their reasoning models (including `gpt-6-luna`, the documented
    /// replacement for the retiring small models) reject `max_tokens`, and every chat model there
    /// accepts `max_completion_tokens`. Note the cap counts reasoning tokens, which is why
    /// `reasoning_effort: "none"` stays on: any thinking would spend Cotabby's 5–120 token budget
    /// before a visible word.
    static let openAIChat = OpenAICompatibleRequestDialect(
        tokenLimitField: .maxCompletionTokens,
        sendsSampling: true,
        sendsReasoningEffort: true
    )

    /// The request to send before a server has said anything about it.
    ///
    /// Only OpenAI's and Azure's own hosts start from `max_completion_tokens`, and only on chat:
    /// their legacy `/v1/completions` takes `max_tokens` alone. Everything else keeps the standard
    /// request, because a server that ignores an unknown cap field generates with no cap at all,
    /// which is worse than a 400.
    static func initial(for configuration: OpenAICompatibleEndpointConfiguration) -> Self {
        guard configuration.apiMode == .chatCompletions,
              let host = configuration.baseURL.host?.lowercased(),
              usesCompletionTokenLimit(host: host) else {
            return .standard
        }
        return .openAIChat
    }

    /// The request to retry with after `rejection`, or nil when the rejection is not about a field
    /// this dialect controls (a bad key, an unknown model, an overloaded server) or the field was
    /// already adjusted. A nil answer means "show the error", never "retry the same request".
    ///
    /// `userFields` are the fields the user's extra parameters set. They are merged over whatever this
    /// dialect writes, so dropping Cotabby's own copy would send the refused value again.
    func adjusted(after rejection: OpenAICompatibleServerError, userFields: [String] = []) -> Self? {
        guard Self.rejectionStatusCodes.contains(rejection.statusCode),
              Self.looksLikeFieldRejection(rejection),
              let field = Self.rejectedField(in: rejection, sentBy: self, userFields: userFields),
              !userFields.contains(field),
              !(field == tokenLimitField.rawValue && Self.blamesValue(rejection)) else {
            return nil
        }

        var next = self
        switch field {
        case TokenLimitField.maxTokens.rawValue:
            next.tokenLimitField = .maxCompletionTokens
        case TokenLimitField.maxCompletionTokens.rawValue:
            next.tokenLimitField = .maxTokens
        case "temperature", "top_p":
            next.sendsSampling = false
        case "reasoning_effort":
            next.sendsReasoningEffort = false
        default:
            return nil
        }
        return next == self ? nil : next
    }

    /// The JSON keys this dialect writes, in the order the server is most likely to name them.
    func sentFieldNames(mode: OpenAICompatibleAPIMode) -> [String] {
        var names = [tokenLimitField.rawValue]
        if sendsSampling { names += ["temperature", "top_p"] }
        if sendsReasoningEffort, mode == .chatCompletions { names.append("reasoning_effort") }
        return names
    }

    // MARK: - Rules

    /// 400 is the usual answer; FastAPI servers (Mistral and many self-hosted ones) answer 422.
    private static let rejectionStatusCodes: Set<Int> = [400, 422]

    private static func usesCompletionTokenLimit(host: String) -> Bool {
        if host == "api.openai.com" { return true }
        return [".openai.azure.com", ".cognitiveservices.azure.com", ".services.ai.azure.com"]
            .contains { host.hasSuffix($0) }
    }

    /// A 400 that merely mentions a field ("max_tokens must be at most 4096") is a bad value, not a
    /// field the server cannot take, and renaming the field would not help. Only retry when the
    /// server says the field or value is unsupported.
    private static func looksLikeFieldRejection(_ rejection: OpenAICompatibleServerError) -> Bool {
        if let code = rejection.code?.lowercased(),
           ["unsupported_parameter", "unsupported_value", "unknown_parameter", "extra_forbidden"].contains(code) {
            return true
        }
        let message = rejection.message.lowercased()
        return [
            "unsupported", "not supported", "does not support", "unrecognized", "unknown",
            "not permitted", "extra inputs", "not allowed", "invalid parameter", "unexpected"
        ].contains { message.contains($0) }
    }

    /// Whether the server takes the field but not the number in it, as in "Invalid parameter: max_tokens
    /// must be less than or equal to 64". Asked only about the token cap: the same number under the
    /// other name is refused again, whereas dropping a sampling field does fix a bad value.
    private static func blamesValue(_ rejection: OpenAICompatibleServerError) -> Bool {
        switch rejection.code?.lowercased() {
        case "unsupported_parameter", "unknown_parameter", "extra_forbidden": return false
        case "invalid_value": return true
        default: break
        }
        let message = rejection.message.lowercased()
        let boundPhrases = [
            "less than", "greater than", "at most", "at least", "no more than", "between", "out of range",
            "exceed", "minimum", "too large", "too small"
        ]
        return boundPhrases.contains { message.contains($0) }
    }

    /// The field the server blamed: its `param` when it names one of ours, otherwise the earliest of
    /// our fields its message mentions. Earliest matters for OpenAI's own wording, "Unsupported
    /// parameter: 'max_tokens' is not supported with this model. Use 'max_completion_tokens'
    /// instead.", which names both cap fields. `max_tokens` is not a substring of
    /// `max_completion_tokens`, so a plain search cannot confuse the two.
    ///
    /// A `param` naming one of the user's own fields (`thinking`, or inside it, `thinking.type`) settles
    /// it as well: the message may recommend one of ours as the replacement, and dropping that one
    /// would send the refused field again.
    private static func rejectedField(
        in rejection: OpenAICompatibleServerError,
        sentBy dialect: OpenAICompatibleRequestDialect,
        userFields: [String]
    ) -> String? {
        let candidates = dialect.sentFieldNames(mode: .chatCompletions)
        if let param = rejection.param, candidates.contains(param) {
            return param
        }
        if let param = rejection.param,
           let userField = userFields.first(where: { param == $0 || param.hasPrefix("\($0).") || param.hasPrefix("\($0)[") }) {
            return userField
        }
        let message = rejection.message
        return candidates
            .compactMap { name in message.range(of: name).map { (name, $0.lowerBound) } }
            .min { $0.1 < $1.1 }?
            .0
    }
}
