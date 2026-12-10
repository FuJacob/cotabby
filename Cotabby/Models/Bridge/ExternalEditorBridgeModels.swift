import Foundation

/// File overview:
/// The wire contract for Cotabby's external-editor bridge.
///
/// Transport: newline-delimited JSON over a Unix domain socket
/// (`ExternalEditorBridgePaths`). The socket is mode `0600`, so the kernel is the authenticator;
/// there is no port and no token.
///
/// Design goals:
/// - **General, not plugin-specific.** Any editor can drive it: the client reports where the caret
///   is and what surrounds it, Cotabby returns a continuation. Nothing here mentions Neovim,
///   OpenCode, or a terminal.
/// - **Complete for the common cases.** Handshake with capabilities/status, per-client sessions,
///   streaming partials, explicit accept requests, cancellation, and liveness. Unknown JSON fields
///   are ignored so both sides can extend without a protocol break.
/// - **Boring on the wire.** One JSON object per line, a `type` discriminator, optional fields.
nonisolated enum ExternalEditorBridgeProtocol {
    /// Bump only on an incompatible wire change. A client that sends a different major version is
    /// rejected by the server with an `unsupported_protocol` error.
    static let version = 2

    /// Server capabilities advertised in `hello_ok`.
    static let serverCapabilities = ExternalEditorServerCapabilities(
        streaming: true,
        // Derived from the wire enum so `hello_ok` can never advertise a mode `accept_request`
        // cannot decode ("phrase" was listed here while only `word`/`full` existed).
        acceptModes: ExternalEditorAcceptMode.allCases.map(\.rawValue),
        extraContext: "on-device-only",
        generationOptions: true,
        maxPrefixCharacters: 14_000,
        multiClient: true
    )
}

/// Opaque identity assigned by the server to one client connection. The coordinator keys its
/// per-client suggestion state by this value, so two editors can be connected at once without
/// sharing a tail.
nonisolated struct ExternalEditorClientID: Hashable, Sendable, CustomStringConvertible {
    let rawValue: UUID

    init() {
        rawValue = UUID()
    }

    var description: String {
        String(rawValue.uuidString.prefix(8))
    }
}

// MARK: - Client identity and capabilities

nonisolated struct ExternalEditorClientInfo: Decodable, Sendable, Equatable {
    let name: String
    let version: String?
    /// The terminal/application that hosts the editor, when the client knows it. Cotabby falls
    /// back to its Accessibility focus snapshot otherwise.
    let hostBundleIdentifier: String?
}

nonisolated struct ExternalEditorClientCapabilities: Decodable, Sendable, Equatable {
    /// The client can render cumulative `partial` messages before the final `suggestion`.
    let streaming: Bool?
    /// The client will send `extraContext` (a transcript, outline, etc.).
    let extraContext: Bool?
    /// Optional informational list; the server always supports every mode.
    let acceptModes: [String]?
}

nonisolated struct ExternalEditorGenerationOptions: Decodable, Sendable, Equatable {
    let multiLine: Bool?
    let maxWords: Int?
}

// MARK: - Editing context

/// Everything the client knows about the caret that Cotabby cannot read itself.
///
/// `prefix` is the exact text before the caret and `suffix` is the bounded text after it. They feed
/// the same `SuggestionRequestFactory` the Accessibility path uses, so prompt budgets, word ranges,
/// and normalization are identical; only the text source differs.
nonisolated struct ExternalEditorContext: Decodable, Sendable, Equatable {
    /// Client-owned monotonic counter. A reply carrying an older sequence is stale.
    let sequence: Int
    let filetype: String?
    /// Natural-language hint, when known (e.g. "en", "zh").
    let language: String?
    let path: String?
    let line: Int?
    let column: Int?
    let prefix: String
    let suffix: String?
    /// Optional human-readable surface name (e.g. "OpenCode", "Draft email").
    let surface: String?
    /// Bounded earlier conversation / outline / reference text. On-device engines only.
    let extraContext: String?
    /// Best-effort host identity. The server falls back to the focused AX snapshot.
    let applicationName: String?
    let bundleIdentifier: String?
    let windowTitle: String?
    /// Per-request generation overrides. Omitted fields use Cotabby's settings.
    let options: ExternalEditorGenerationOptions?
}

// MARK: - Client → Cotabby

nonisolated enum ExternalEditorClientMessage: Decodable, Sendable {
    case hello(
        protocolVersion: Int?,
        client: ExternalEditorClientInfo?,
        capabilities: ExternalEditorClientCapabilities?
    )
    case context(ExternalEditorContext)
    /// The client asks for the next chunk explicitly (its own keybinding / menu command).
    case acceptRequest(sequence: Int?, mode: ExternalEditorAcceptMode)
    case cancel(sequence: Int?)
    case dismiss
    case ping(nonce: Int?)
    case statusRequest

    private enum CodingKeys: String, CodingKey {
        case type
        case `protocol`
        case client
        case capabilities
        case sequence
        case mode
        case nonce
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "hello":
            self = .hello(
                protocolVersion: try container.decodeIfPresent(Int.self, forKey: .protocol),
                client: try container.decodeIfPresent(ExternalEditorClientInfo.self, forKey: .client),
                capabilities: try container.decodeIfPresent(
                    ExternalEditorClientCapabilities.self,
                    forKey: .capabilities
                )
            )
        case "context":
            self = .context(try ExternalEditorContext(from: decoder))
        case "accept_request":
            // Unknown modes fall back to `word`: a client that invents a mode name must still get
            // a conservative chunk instead of an error, and `word` is the smallest one.
            let rawMode = try container.decodeIfPresent(String.self, forKey: .mode)
            self = .acceptRequest(
                sequence: try container.decodeIfPresent(Int.self, forKey: .sequence),
                mode: ExternalEditorAcceptMode(rawValue: rawMode ?? "word") ?? .word
            )
        case "cancel":
            self = .cancel(sequence: try container.decodeIfPresent(Int.self, forKey: .sequence))
        case "dismiss":
            self = .dismiss
        case "ping":
            self = .ping(nonce: try container.decodeIfPresent(Int.self, forKey: .nonce))
        case "status_request":
            self = .statusRequest
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type,
                in: container,
                debugDescription: "Unknown bridge message type '\(type)'"
            )
        }
    }
}

// MARK: - Cotabby → client

/// How much of a buffered suggestion an accept gesture takes.
nonisolated enum ExternalEditorAcceptMode: String, CaseIterable, Sendable {
    /// One word (or phrase, per the user's granularity setting).
    case word
    /// The entire remaining tail.
    case full
}

nonisolated enum ExternalEditorSuggestionKind: String, Sendable {
    case continuation
    case correction
}

nonisolated struct ExternalEditorServerInfo: Encodable, Sendable, Equatable {
    let name: String
    let version: String
}

nonisolated struct ExternalEditorServerCapabilities: Encodable, Sendable, Equatable {
    let streaming: Bool
    let acceptModes: [String]
    /// "on-device-only" documents that extra context is never forwarded to a remote endpoint.
    let extraContext: String
    let generationOptions: Bool
    let maxPrefixCharacters: Int
    let multiClient: Bool
}

nonisolated struct ExternalEditorStatus: Encodable, Sendable, Equatable {
    let enabled: Bool
    let engine: String
    let model: String?
    let reason: String?
}

/// Wire shape for an outgoing server message. File scope rather than nested inside the message
/// enum so the struct and its `CodingKeys` stay within the project's nesting rule; it exists only
/// for `encodedLine`.
private struct Envelope: Encodable {
    let type: String
    let protocolVersion: Int?
    let server: ExternalEditorServerInfo?
    let capabilities: ExternalEditorServerCapabilities?
    let status: ExternalEditorStatus?
    let sequence: Int?
    let requestID: String?
    let text: String?
    let kind: String?
    let replaceLength: Int?
    let remaining: String?
    let mode: String?
    let reason: String?
    let code: String?
    let message: String?
    let nonce: Int?

    private enum CodingKeys: String, CodingKey {
        case type
        case protocolVersion = "protocol"
        case server
        case capabilities
        case status
        case sequence
        case requestID
        case text
        case kind
        case replaceLength
        case remaining
        case mode
        case reason
        case code
        case message
        case nonce
    }
}

nonisolated enum ExternalEditorServerMessage: Sendable {
    case helloOK(
        server: ExternalEditorServerInfo,
        capabilities: ExternalEditorServerCapabilities,
        status: ExternalEditorStatus
    )
    /// Cumulative partial, best-effort; the final `suggestion` is authoritative.
    case partial(sequence: Int, text: String)
    case suggestion(
        sequence: Int,
        requestID: String,
        text: String,
        kind: ExternalEditorSuggestionKind,
        replaceLength: Int
    )
    case hide(sequence: Int?, reason: String)
    /// Apply `text` now. `remaining` is what would still be offered for the next accept.
    case accept(sequence: Int, text: String, mode: ExternalEditorAcceptMode, remaining: String)
    case status(ExternalEditorStatus)
    case pong(nonce: Int?)
    case error(code: String, message: String, sequence: Int?)

    /// Encodes the message plus its trailing newline, ready for a socket write.
    func encodedLine() throws -> Data {
        let envelope: Envelope
        switch self {
        case .helloOK(let server, let capabilities, let status):
            envelope = Envelope(
                type: "hello_ok",
                protocolVersion: ExternalEditorBridgeProtocol.version,
                server: server,
                capabilities: capabilities,
                status: status,
                sequence: nil,
                requestID: nil,
                text: nil,
                kind: nil,
                replaceLength: nil,
                remaining: nil,
                mode: nil,
                reason: nil,
                code: nil,
                message: nil,
                nonce: nil
            )
        case .partial(let sequence, let text):
            envelope = Envelope(
                type: "partial",
                protocolVersion: nil,
                server: nil,
                capabilities: nil,
                status: nil,
                sequence: sequence,
                requestID: nil,
                text: text,
                kind: nil,
                replaceLength: nil,
                remaining: nil,
                mode: nil,
                reason: nil,
                code: nil,
                message: nil,
                nonce: nil
            )
        case .suggestion(let sequence, let requestID, let text, let kind, let replaceLength):
            envelope = Envelope(
                type: "suggestion",
                protocolVersion: nil,
                server: nil,
                capabilities: nil,
                status: nil,
                sequence: sequence,
                requestID: requestID,
                text: text,
                kind: kind.rawValue,
                replaceLength: replaceLength,
                remaining: nil,
                mode: nil,
                reason: nil,
                code: nil,
                message: nil,
                nonce: nil
            )
        case .hide(let sequence, let reason):
            envelope = Envelope(
                type: "hide",
                protocolVersion: nil,
                server: nil,
                capabilities: nil,
                status: nil,
                sequence: sequence,
                requestID: nil,
                text: nil,
                kind: nil,
                replaceLength: nil,
                remaining: nil,
                mode: nil,
                reason: reason,
                code: nil,
                message: nil,
                nonce: nil
            )
        case .accept(let sequence, let text, let mode, let remaining):
            envelope = Envelope(
                type: "accept",
                protocolVersion: nil,
                server: nil,
                capabilities: nil,
                status: nil,
                sequence: sequence,
                requestID: nil,
                text: text,
                kind: nil,
                replaceLength: nil,
                remaining: remaining,
                mode: mode.rawValue,
                reason: nil,
                code: nil,
                message: nil,
                nonce: nil
            )
        case .status(let status):
            envelope = Envelope(
                type: "status",
                protocolVersion: nil,
                server: nil,
                capabilities: nil,
                status: status,
                sequence: nil,
                requestID: nil,
                text: nil,
                kind: nil,
                replaceLength: nil,
                remaining: nil,
                mode: nil,
                reason: nil,
                code: nil,
                message: nil,
                nonce: nil
            )
        case .pong(let nonce):
            envelope = Envelope(
                type: "pong",
                protocolVersion: nil,
                server: nil,
                capabilities: nil,
                status: nil,
                sequence: nil,
                requestID: nil,
                text: nil,
                kind: nil,
                replaceLength: nil,
                remaining: nil,
                mode: nil,
                reason: nil,
                code: nil,
                message: nil,
                nonce: nonce
            )
        case .error(let code, let message, let sequence):
            envelope = Envelope(
                type: "error",
                protocolVersion: nil,
                server: nil,
                capabilities: nil,
                status: nil,
                sequence: sequence,
                requestID: nil,
                text: nil,
                kind: nil,
                replaceLength: nil,
                remaining: nil,
                mode: nil,
                reason: nil,
                code: code,
                message: message,
                nonce: nil
            )
        }

        var data = try JSONEncoder().encode(envelope)
        data.append(0x0A)
        return data
    }
}
