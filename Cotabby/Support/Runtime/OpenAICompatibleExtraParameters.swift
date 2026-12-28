import Foundation

/// Extra JSON fields the user asked Cotabby to add to every endpoint request, validated.
///
/// Why this exists: providers keep adding switches Cotabby cannot know about in advance. DeepSeek V4
/// thinks by default and turns it off only with `"thinking": {"type": "disabled"}` (#820); Ollama
/// takes `options`; vLLM takes `chat_template_kwargs`. Rather than a checkbox per provider quirk,
/// the user can add any top-level field. Validation happens once, here, when the text is saved, so
/// a typo can never break requests silently and the request path only merges known-good JSON.
///
/// Fields that decide what Cotabby sends and how it reads the answer are refused: the model and the
/// prompt (the user's text must stay exactly what the pipeline built), streaming and `n` (the client
/// reads exactly one stream), and the output cap (the 5–120 token budget and stream limits are
/// Cotabby's to set). Sampling and reasoning fields are allowed, since overriding them is the point.
///
/// A plain `Sendable` value carried by `OpenAICompatibleEndpointConfiguration`; it holds the
/// canonical JSON bytes rather than `Any` so it can cross concurrency boundaries and compare equal.
/// Two values are equal exactly when they add the same bytes to a request, whatever the user's spacing
/// or key order was; `true` and `1` stay different because they are sent differently.
nonisolated struct OpenAICompatibleExtraParameters: Hashable, Sendable {
    nonisolated enum ValidationError: LocalizedError, Equatable {
        case notAnObject
        case tooLong
        case reservedField(String)
        case echoesPrompt

        var errorDescription: String? {
            switch self {
            case .notAnObject:
                return "Enter a JSON object, for example {\"thinking\": {\"type\": \"disabled\"}}."
            case .tooLong:
                return "Keep extra parameters under \(OpenAICompatibleExtraParameters.maximumBytes / 1_024) KB."
            case .reservedField(let field):
                return "Cotabby sets \"\(field)\" itself, so it can't be overridden here."
            case .echoesPrompt:
                return "Remove \"echo\" or set it to false. With it on, the server repeats your text instead of continuing it."
            }
        }
    }

    static let none = OpenAICompatibleExtraParameters(canonicalJSON: Data())
    static let maximumBytes = 4 * 1_024
    static let reservedFields: Set<String> = [
        "model", "messages", "prompt", "stream", "stream_options", "n", "max_tokens", "max_completion_tokens"
    ]

    /// Sorted-key JSON for a non-empty object, or empty data for no extra fields.
    let canonicalJSON: Data

    var isEmpty: Bool { canonicalJSON.isEmpty }

    /// The top-level field names, for logs and for telling the user which fields will be added.
    var fieldNames: [String] {
        (decodedObject?.keys).map { $0.sorted() } ?? []
    }

    private init(canonicalJSON: Data) {
        self.canonicalJSON = canonicalJSON
    }

    /// Blank text means no extra fields. Anything else must be a JSON object without reserved keys.
    init(text: String) throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            self = .none
            return
        }
        guard trimmed.utf8.count <= Self.maximumBytes else { throw ValidationError.tooLong }
        guard let object = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any] else {
            throw ValidationError.notAnObject
        }
        if let reserved = object.keys.sorted().first(where: { Self.reservedFields.contains($0) }) {
            throw ValidationError.reservedField(reserved)
        }
        guard !Self.echoesPrompt(object) else { throw ValidationError.echoesPrompt }
        guard !object.isEmpty else {
            self = .none
            return
        }
        canonicalJSON = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// `body` (an encoded request object) with these fields added; an extra field replaces one the
    /// request already had, so `reasoning_effort: "low"` overrides Cotabby's `"none"`.
    func merged(into body: Data) throws -> Data {
        guard let extra = decodedObject else { return body }
        guard var request = try JSONSerialization.jsonObject(with: body) as? [String: Any] else { return body }
        for (key, value) in extra {
            request[key] = value
        }
        return try JSONSerialization.data(withJSONObject: request, options: [.sortedKeys])
    }

    /// Legacy completions servers answer `echo: true` with the prompt first, which spends the output
    /// budget and makes a connection test look successful on text the model never wrote. Switched off
    /// explicitly it only restates the default, so `false` and `null` are accepted.
    private static func echoesPrompt(_ object: [String: Any]) -> Bool {
        guard let echo = object["echo"], !(echo is NSNull) else { return false }
        return (echo as? Bool) != false
    }

    private var decodedObject: [String: Any]? {
        guard !canonicalJSON.isEmpty else { return nil }
        return try? JSONSerialization.jsonObject(with: canonicalJSON) as? [String: Any]
    }
}

/// Which server each saved extra-parameters text belongs to.
///
/// The text can carry a secret a server expects in its body, so it follows the rule for API keys: it
/// belongs to a provider at one origin (`OpenAICompatibleAPIKeyOwner`), never to the provider alone,
/// because every server without a profile is Custom and a known provider's address can be overridden.
/// Unlike a key, each server keeps its own entry, so returning to one brings its fields back.
nonisolated extension OpenAICompatibleExtraParameters {
    /// The dictionary key for a server's entry, or nil while the address is not one Cotabby would call.
    /// Neither part can contain a space, so it can never equal an old provider-only key.
    static func storageKey(for owner: OpenAICompatibleAPIKeyOwner) -> String? {
        owner.origin.map { "\(owner.provider.rawValue) \($0)" }
    }

    /// The usable saved entries, keyed by server. Text that no longer validates is dropped rather than
    /// sent.
    ///
    /// Entries saved before they were bound to a server name only a provider. The connected provider's
    /// was being sent to the connected server, so it stays there. For any other provider nothing says
    /// which address it was meant for, so it is dropped instead of guessing where a secret may go.
    static func restoredEntries(
        from saved: [String: String],
        connected: OpenAICompatibleAPIKeyOwner
    ) -> [String: String] {
        let valid = saved.filter { (try? OpenAICompatibleExtraParameters(text: $0.value)) != nil }
        var entries = valid.filter { $0.key.contains(" ") }
        if let key = storageKey(for: connected), entries[key] == nil {
            entries[key] = valid[connected.provider.rawValue]
        }
        return entries
    }
}
