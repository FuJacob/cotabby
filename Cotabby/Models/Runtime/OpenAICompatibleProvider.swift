import Foundation

/// Which service the endpoint engine talks to.
///
/// Why this exists as its own type: "OpenAI-compatible" servers differ in their default address,
/// whether they need a key, which models suit autocomplete, and whether they run on this Mac or
/// receive the user's text over the internet. Before this type the user had to know all of that and
/// type a URL. Naming the provider lets Cotabby fill those in (`OpenAICompatibleProviderProfile`),
/// keep one API key per provider so switching services never sends one service's key to another,
/// and describe the privacy consequence in the provider's own name.
///
/// The raw values are persisted (UserDefaults and Keychain account names), so they must never
/// change. `custom` keeps the old behavior for any server Cotabby has no profile for.
nonisolated enum OpenAICompatibleProvider: String, CaseIterable, Codable, Identifiable, Sendable {
    case ollama
    case lmStudio
    case llamaServer
    case openAI
    case openRouter
    case deepSeek
    case groq
    case custom

    var id: String { rawValue }

    private static let knownHosts: [String: OpenAICompatibleProvider] = [
        "api.openai.com": .openAI,
        "openrouter.ai": .openRouter,
        "api.deepseek.com": .deepSeek,
        "api.groq.com": .groq
    ]

    private static let localDefaultPorts: [Int: OpenAICompatibleProvider] = [
        11_434: .ollama,
        1_234: .lmStudio,
        8_080: .llamaServer
    ]

    /// The provider a saved server address belongs to. Used once, to migrate setups saved before
    /// providers existed, and to label a Custom address that turns out to be a known service.
    ///
    /// Local servers are recognized by their default port on a loopback address; a different port
    /// or a LAN address stays Custom, because Cotabby cannot know what runs there.
    static func detect(baseURLString: String) -> OpenAICompatibleProvider {
        let candidate = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: candidate),
              let host = components.host?.lowercased(),
              !host.isEmpty else {
            return .custom
        }

        if let service = knownHosts[host] {
            return service
        }
        guard OpenAICompatibleEndpointConfiguration.hostScope(for: host) == .loopback,
              let port = components.port else {
            return .custom
        }
        return localDefaultPorts[port] ?? .custom
    }
}
