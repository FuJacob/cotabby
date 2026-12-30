import Foundation

/// What an OpenAI-compatible server said when it refused a request, reduced to the fields Cotabby
/// acts on.
///
/// Why this exists as its own type: "OpenAI-compatible" servers report errors in several shapes.
/// OpenAI and most hosted services send `{"error": {"message", "type", "param", "code"}}`, Ollama
/// sends `{"error": "text"}`, FastAPI servers such as Mistral send a 422 with
/// `{"detail": [{"loc": [...], "msg": ...}]}`, and some send plain text. Before this type the client
/// kept only the status code, so a server explaining exactly what it disliked ("max_tokens is not
/// supported with this model") reached the user as "HTTP 400". Parsing once, here, lets the client
/// retry with a request the server will accept (`OpenAICompatibleRequestDialect.adjusted`) and lets
/// Settings show the server's own words. It is a plain value created per failed response and owned
/// by whichever error carries it.
nonisolated struct OpenAICompatibleServerError: Equatable, Sendable {
    let statusCode: Int
    /// The server's human-readable explanation, trimmed and bounded. Empty when the body said nothing.
    let message: String
    /// OpenAI's `error.code` or `error.type` (for example `unsupported_parameter`), when present.
    let code: String?
    /// The request field the server blamed (`error.param`, or the last element of a FastAPI `loc`).
    let param: String?

    /// The longest body excerpt kept, so a server returning an HTML error page cannot flood the UI
    /// or the logs.
    static let maximumMessageLength = 500

    init(statusCode: Int, message: String, code: String? = nil, param: String? = nil) {
        self.statusCode = statusCode
        self.message = Self.bounded(message)
        self.code = code
        self.param = param
    }

    /// Parses whatever the server sent. Never fails: an unrecognized body becomes the message text,
    /// and an empty one leaves only the status code.
    init(statusCode: Int, body: Data) {
        let object = try? JSONSerialization.jsonObject(with: body)
        let parsed = Self.parse(object)
        // Only a body that is not JSON at all is shown as text; a JSON body without a recognized
        // message (`{}`) says nothing a user can act on.
        let fallback = object == nil ? Self.leadingText(of: body) : ""
        self.init(
            statusCode: statusCode,
            message: parsed?.message ?? fallback,
            code: parsed?.code,
            param: parsed?.param
        )
    }

    /// One line for the UI: the server's words when it gave any, otherwise the status code.
    var userFacingDescription: String {
        let status = "HTTP \(statusCode)"
        guard !message.isEmpty else { return "The server returned \(status)." }
        return "The server rejected the request (\(status)): \(message)"
    }

    // MARK: - Parsing

    private struct Parsed {
        var message: String
        var code: String?
        var param: String?
    }

    private static func parse(_ object: Any?) -> Parsed? {
        guard let dictionary = object as? [String: Any] else { return nil }

        // OpenAI and most hosted services: {"error": {"message", "type", "param", "code"}}.
        if let error = dictionary["error"] as? [String: Any] {
            return Parsed(
                message: (error["message"] as? String) ?? "",
                code: nonEmpty(error["code"] as? String) ?? nonEmpty(error["type"] as? String),
                param: nonEmpty(error["param"] as? String)
            )
        }
        // Ollama and several small servers: {"error": "text"}.
        if let message = dictionary["error"] as? String {
            return Parsed(message: message)
        }
        // FastAPI validation errors (Mistral, many self-hosted servers): {"detail": [{"loc", "msg"}]}.
        if let details = dictionary["detail"] as? [[String: Any]], let first = details.first {
            // The whole path without the leading "body", because in `generation_config.temperature` the
            // refused field is the user's `generation_config`, not Cotabby's own `temperature`.
            var path = (first["loc"] as? [Any] ?? []).map { "\($0)" }
            if path.count > 1, path.first == "body" { path.removeFirst() }
            let field = path.isEmpty ? nil : path.joined(separator: ".")
            let message = (first["msg"] as? String) ?? ""
            return Parsed(
                message: field.map { "\($0): \(message)" } ?? message,
                code: nonEmpty(first["type"] as? String),
                param: nonEmpty(field)
            )
        }
        if let detail = dictionary["detail"] as? String {
            return Parsed(message: detail)
        }
        if let message = dictionary["message"] as? String {
            return Parsed(message: message, code: nonEmpty(dictionary["code"] as? String))
        }
        return nil
    }

    /// The start of a plain-text body, or "" when it is not text. The cut can land inside a multibyte
    /// character, whose missing bytes would make the whole excerpt undecodable; UTF-8 characters are
    /// at most four bytes, so dropping up to three trailing ones is always enough.
    private static func leadingText(of body: Data) -> String {
        let excerpt = body.prefix(4_096)
        for dropped in 0...3 {
            if let text = String(bytes: excerpt.dropLast(dropped), encoding: .utf8) { return text }
        }
        return ""
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private static func bounded(_ text: String) -> String {
        let collapsed = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard collapsed.count > maximumMessageLength else { return collapsed }
        return String(collapsed.prefix(maximumMessageLength)) + "…"
    }
}
