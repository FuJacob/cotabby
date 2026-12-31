import Foundation

/// File overview:
/// Where text goes, in the one line under the title of setup's endpoint page. It answers the same question
/// as `OpenAICompatiblePrivacyNote`, from the same facts, but briefly, always naming the server, and it says
/// what happened to the last attempt too.
///
/// The line is what makes pressing Connect informed consent, so it must be true in every state: it says that
/// nothing is sent only while no server at all receives text.
struct SetupEndpointCopy: Equatable {
    enum Phase: Equatable {
        /// Something on screen still waits for Connect.
        case notConnected
        /// Connect was pressed: it is being tried, or it was reached but does not work yet.
        case tried
        case connected
        case unreachable
    }

    struct Part: Equatable {
        let text: String
        /// The server's name, which stands out from the sentence.
        var isServer = false
    }

    let parts: [Part]
    var text: String { parts.map(\.text).joined() }

    init(
        address: String, provider: OpenAICompatibleProvider, serverInUse: OpenAICompatibleServerInUse?, phase: Phase
    ) {
        let start = Self.nameStart(address, serverInUse?.baseURLString)
        let other = Self.otherServer(than: address, serverInUse: serverInUse, nameStart: start)
        guard let shown = Self.server(at: address, nameStart: start) else {
            parts = [Part(text: "Enter an address to see where your text will go.")] + other
            return
        }
        let isInUse = serverInUse != nil && other.isEmpty
        let goesNow = isInUse && serverInUse?.receivesTextNow == true
        if phase == .unreachable {
            parts = Self.unreachable(shown, provider: provider, goesNow: goesNow) + other
            return
        }

        // Off this Mac it matters that more than the typed words can be sent.
        let isLocal = shown.scope == .loopback
        // An unencrypted key can be read on the way too. Said without knowing whether there is one, because a
        // saved key may not have been read yet.
        let subject = if isLocal {
            "Your text"
        } else if shown.scope == .localNetwork, !shown.isEncrypted {
            "Your text, any context you turn on and your API key, if you use one,"
        } else {
            "Your text and any context you turn on"
        }
        let verb = goesNow ? (isLocal ? "goes to" : "go to") : "will go to"
        var line = [
            Part(text: "\(phase == .connected ? "Connected. " : "")\(subject) \(verb) "),
            Part(text: shown.name, isServer: true),
            Part(text: Self.place(shown))
        ]
        line += other
        if phase == .notConnected, other.isEmpty, !isInUse {
            line.append(Part(text: " Nothing is sent until you connect."))
        }
        parts = line
    }

    /// A few words for a request that failed. A server's own message is not repeated: it can run to
    /// paragraphs, and some services quote part of the key in it.
    static func problem(_ kind: OpenAICompatibleEndpointFailure.Kind) -> String {
        switch kind {
        case .rejected: "The endpoint refused the request. Check the API key and the model."
        case .unavailable: "The endpoint didn't answer in time. A model that is still loading can cause this."
        case .errored: "The endpoint answered with an error. Check the address, or try again in a moment."
        case .noVisibleText: "This model answered without any text. Choose another one."
        case .keyUnreadable: "Cotabby couldn't read the API key from your Keychain."
        case .paused: "Paused, because the endpoint kept refusing requests."
        }
    }

    // MARK: - Parts of the line

    private struct Server {
        let name: String
        let host: String
        let scope: OpenAICompatibleHostScope
        let isEncrypted: Bool
        let origin: OpenAICompatibleEndpointOrigin
    }

    /// Where shortened names start, so that two servers are never shown under the same one: just before the
    /// first difference if the usual start would hide it. In full, two long names would push the end of the
    /// line, where the server in use is named, off the page.
    private static func nameStart(_ address: String, _ addressInUse: String?) -> Int {
        guard let shown = server(at: address), let inUse = addressInUse.flatMap({ server(at: $0) }),
              shown.name == inUse.name, shown.host != inUse.host else { return 0 }
        return max(0, shown.host.commonPrefix(with: inUse.host).count - 4)
    }

    private static func server(at address: String, nameStart: Int = 0) -> Server? {
        guard let configuration = try? OpenAICompatibleEndpointConfiguration(
            baseURLString: address, modelName: "", apiMode: .chatCompletions
        ), let origin = OpenAICompatibleEndpointOrigin(url: configuration.baseURL) else { return nil }
        let host = origin.host.contains(":") ? "[\(origin.host)]" : origin.host
        // Keeps mostly the end of a very long name, which says whose server it is, and enough of the start to
        // tell two servers of one service apart.
        let start = min(nameStart, host.count - 43)
        let shortHost = host.count > 44
            ? "\(start > 0 ? "…" : "")\(host.dropFirst(start).prefix(12))…\(host.suffix(31))" : host
        return Server(
            name: configuration.baseURL.port.map { "\(shortHost):\($0)" } ?? shortHost,
            host: host,
            scope: configuration.hostScope, isEncrypted: origin.scheme == "https", origin: origin
        )
    }

    private static func place(_ server: Server) -> String {
        switch server.scope {
        case .loopback: ", on this Mac."
        case .localNetwork: server.isEncrypted ? ", on your network." : ", on your network, without encryption."
        case .publicInternet: "."
        }
    }

    /// Said when Connect would move text away from a server that receives it already.
    private static func otherServer(
        than address: String, serverInUse: OpenAICompatibleServerInUse?, nameStart: Int
    ) -> [Part] {
        guard let serverInUse, let inUse = server(at: serverInUse.baseURLString, nameStart: nameStart),
              inUse.origin != server(at: address)?.origin else { return [] }
        let name = Part(text: inUse.name, isServer: true)
        return serverInUse.receivesTextNow
            ? [Part(text: " Until you connect, it still goes to "), name, Part(text: ".")]
            : [Part(text: " Until you connect, a power profile can send it to "), name, Part(text: ".")]
    }

    private static func unreachable(_ server: Server, provider: OpenAICompatibleProvider, goesNow: Bool) -> [Part] {
        let start = [Part(text: "No answer from "), Part(text: server.name, isServer: true)]
        guard server.scope != .loopback else {
            let program = provider.profile.location == .thisMac ? provider.profile.displayName : "it"
            return start + [Part(text: ". Is \(program) running?")]
        }
        let advice = server.scope == .publicInternet ? "Check your internet connection." : "Is it running?"
        return start + [Part(text: ", where your text \(goesNow ? "goes" : "will go"). \(advice)")]
    }
}
