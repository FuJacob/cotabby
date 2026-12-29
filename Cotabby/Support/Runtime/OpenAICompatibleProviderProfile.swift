import Foundation

/// Where a provider runs, which decides the privacy wording Settings shows beside it.
nonisolated enum OpenAICompatibleProviderLocation: Equatable, Sendable {
    /// A server the user runs on this Mac; text never leaves the device unless they point it elsewhere.
    case thisMac
    /// A hosted service; typed text and enabled context are sent to it over the internet.
    case cloud
    /// Custom: Cotabby cannot know, so the address's own host scope decides the wording.
    case userDefined
}

/// How well a model is likely to serve inline autocomplete, so the model picker can lead with good
/// choices and explain bad ones instead of letting the user discover them as silence.
nonisolated enum OpenAICompatibleModelGuidance: Equatable, Sendable {
    /// Fast, accepts `reasoning_effort: "none"`, and was checked against the provider's docs.
    case recommended
    /// Nothing known against it.
    case unknown
    /// Its provider documents that it cannot turn reasoning off, so it spends Cotabby's 5–120 token
    /// budget thinking and returns nothing visible.
    case cannotDisableReasoning
    /// Not a text-generation model (embeddings, speech, images, moderation).
    case notTextGeneration
}

/// Everything Cotabby knows about one provider, as static data.
///
/// Why this exists as its own type: provider facts were previously spread across UI copy ("Ollama
/// uses http://127.0.0.1:11434 by default"), a hard-coded default URL, and nothing at all for hosted
/// services. One pure table means each fact has one home, one test, and one place to change when a
/// provider does. Profiles are created on demand from `OpenAICompatibleProvider.profile` and owned
/// by nobody; the request-format rules stay in `OpenAICompatibleRequestDialect`, which keys on the
/// server's host so a Custom address pointing at OpenAI still gets OpenAI's format.
nonisolated struct OpenAICompatibleProviderProfile: Equatable, Sendable {
    let provider: OpenAICompatibleProvider
    let displayName: String
    let location: OpenAICompatibleProviderLocation
    /// The address Connect uses when the user has not entered their own. Nil only for Custom.
    let defaultBaseURL: String?
    let requiresAPIKey: Bool
    /// Where the user creates a key, shown as a link beside the key field.
    let apiKeyPageURL: URL?
    /// Whether the legacy `/v1/completions` route is worth offering. OpenAI's current models do not
    /// support it, and the hosted services here do not document it.
    let supportsTextCompletions: Bool
    /// Models to suggest first, each documented by its provider as fast and able to turn reasoning off.
    let recommendedModels: [String]
    /// Model-ID prefixes the provider documents as unable to turn reasoning off.
    let reasoningOnlyModelPrefixes: [String]

    /// The guidance for one model ID returned by this provider's `/models`.
    func guidance(forModel modelID: String) -> OpenAICompatibleModelGuidance {
        let id = modelID.lowercased()
        if recommendedModels.contains(where: { $0.lowercased() == id }) {
            return .recommended
        }
        // Only the model's own name counts: `embed-labs/llama-3.1` is a llama from a publisher.
        let name = id.split(separator: "/").last.map(String.init) ?? id
        if Self.nonTextModelMarkers.contains(where: { name.contains($0) }) {
            return .notTextGeneration
        }
        if reasoningOnlyModelPrefixes.contains(where: { Self.id(id, hasModelPrefix: $0) }) {
            return .cannotDisableReasoning
        }
        return .unknown
    }

    /// Why Connect cannot go ahead with this key, or nil when it can. A hosted service always
    /// refuses an empty key, so Cotabby asks for one instead of sending a request that can only
    /// fail. Settings and onboarding both check this before Connect sends anything.
    ///
    /// Only the service itself is known to need one. The same tile can point at a proxy that takes no
    /// key, so there Connect goes ahead without one; the server says so if it disagrees. This never
    /// changes which key is sent: a key still goes only to the origin it was saved for.
    ///
    /// Nil means the saved key could not be read. That is not a missing key, so Connect goes ahead
    /// and reports the Keychain's own error instead of asking for a key that may already exist.
    func apiKeyProblem(_ apiKey: String?, address: String) -> String? {
        guard requiresAPIKey(at: address), let apiKey, apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return "Paste your \(displayName) API key, then connect."
    }

    func requiresAPIKey(at address: String) -> Bool {
        requiresAPIKey && isOwnHost(address)
    }

    /// The missing route is a fact about the service, not about another server behind its tile.
    func supportsTextCompletions(at address: String) -> Bool {
        supportsTextCompletions || !isOwnHost(address)
    }

    /// The request format to connect with when the user picked none for this server. Text completions
    /// chosen for the previous provider would make every request to a service without that route fail,
    /// so switching to one starts with chat. That includes the same tile moving from a proxy to the
    /// service itself. A format set while already on the server is kept: the user may know a model that
    /// still takes it.
    func automaticAPIMode(
        saved: OpenAICompatibleAPIMode,
        changesServer: Bool,
        address: String
    ) -> OpenAICompatibleAPIMode {
        guard changesServer, !supportsTextCompletions(at: address) else { return saved }
        return .chatCompletions
    }

    /// Whether the address is the provider's own host rather than one the user pointed its tile at.
    private func isOwnHost(_ address: String) -> Bool {
        func host(_ text: String) -> String? {
            URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines))?.host?.lowercased()
        }
        guard let ownHost = defaultBaseURL.flatMap(host) else { return false }
        return host(address) == ownHost
    }

    /// Substrings that mark models outside text generation, shared by every provider because
    /// OpenAI-style catalogs list embeddings, speech, and image models beside chat models. Bare
    /// "audio" and "speech" are left out on purpose: Qwen2-Audio and Granite Speech listen to audio
    /// but write text. Hiding a model that works is worse than listing one that does not.
    private static let nonTextModelMarkers = [
        "embed", "tts", "whisper", "transcribe", "dall-e", "gpt-image", "moderation", "rerank",
        "realtime", "gpt-audio", "audio-preview", "stable-audio", "text-to-speech", "speecht5"
    ]

    /// A prefix matches the whole ID or a dash-separated version of it, so `o3` matches `o3` and
    /// `o3-mini` but not `o3x`.
    private static func id(_ id: String, hasModelPrefix prefix: String) -> Bool {
        id == prefix || id.hasPrefix(prefix + "-")
    }
}

extension OpenAICompatibleProvider {
    var profile: OpenAICompatibleProviderProfile {
        switch self {
        case .ollama:
            return .local(self, "Ollama", baseURL: OpenAICompatibleEndpointConfiguration.defaultBaseURLString)
        case .lmStudio:
            return .local(self, "LM Studio", baseURL: "http://127.0.0.1:1234/v1")
        case .llamaServer:
            return .local(self, "llama.cpp server", baseURL: "http://127.0.0.1:8080/v1")
        case .openAI:
            // OpenAI's reasoning guide: GPT-6 Astra, 6.1 Sol, 6.2 Astra/Sol and 6.3 Astra reject
            // `reasoning_effort: "none"`; the o-series has no "none" either. gpt-6-luna accepts it
            // and is documented as the lowest-latency option.
            return OpenAICompatibleProviderProfile(
                provider: self,
                displayName: "OpenAI",
                location: .cloud,
                defaultBaseURL: "https://api.openai.com/v1",
                requiresAPIKey: true,
                apiKeyPageURL: URL(string: "https://platform.openai.com/api-keys"),
                supportsTextCompletions: false,
                recommendedModels: ["gpt-6-luna"],
                reasoningOnlyModelPrefixes: [
                    "o1", "o3", "o4", "gpt-6-astra", "gpt-6.1-sol", "gpt-6.2-astra", "gpt-6.2-sol", "gpt-6.3-astra"
                ]
            )
        case .openRouter:
            return OpenAICompatibleProviderProfile(
                provider: self,
                displayName: "OpenRouter",
                location: .cloud,
                defaultBaseURL: "https://openrouter.ai/api/v1",
                requiresAPIKey: true,
                apiKeyPageURL: URL(string: "https://openrouter.ai/keys"),
                supportsTextCompletions: true,
                recommendedModels: [],
                reasoningOnlyModelPrefixes: []
            )
        case .deepSeek:
            // DeepSeek's chat reference: `reasoning_effort` accepts "none", which turns thinking off.
            return OpenAICompatibleProviderProfile(
                provider: self,
                displayName: "DeepSeek",
                location: .cloud,
                defaultBaseURL: "https://api.deepseek.com/v1",
                requiresAPIKey: true,
                apiKeyPageURL: URL(string: "https://platform.deepseek.com/api_keys"),
                supportsTextCompletions: false,
                recommendedModels: ["deepseek-v4-flash"],
                reasoningOnlyModelPrefixes: []
            )
        case .groq:
            // Groq's API reference: gpt-oss models reject "none"; qwen3 models accept it.
            return OpenAICompatibleProviderProfile(
                provider: self,
                displayName: "Groq",
                location: .cloud,
                defaultBaseURL: "https://api.groq.com/openai/v1",
                requiresAPIKey: true,
                apiKeyPageURL: URL(string: "https://console.groq.com/keys"),
                supportsTextCompletions: false,
                recommendedModels: [],
                reasoningOnlyModelPrefixes: ["openai/gpt-oss", "gpt-oss"]
            )
        case .custom:
            return OpenAICompatibleProviderProfile(
                provider: self,
                displayName: "Custom endpoint",
                location: .userDefined,
                defaultBaseURL: nil,
                requiresAPIKey: false,
                apiKeyPageURL: nil,
                supportsTextCompletions: true,
                recommendedModels: [],
                reasoningOnlyModelPrefixes: []
            )
        }
    }
}

private extension OpenAICompatibleProviderProfile {
    /// Local servers share every fact but their name and port: no key, text completions available
    /// (useful for base models), and the user's own models, so nothing to recommend.
    static func local(
        _ provider: OpenAICompatibleProvider,
        _ displayName: String,
        baseURL: String
    ) -> OpenAICompatibleProviderProfile {
        OpenAICompatibleProviderProfile(
            provider: provider,
            displayName: displayName,
            location: .thisMac,
            defaultBaseURL: baseURL,
            requiresAPIKey: false,
            apiKeyPageURL: nil,
            supportsTextCompletions: true,
            recommendedModels: [],
            reasoningOnlyModelPrefixes: []
        )
    }
}
