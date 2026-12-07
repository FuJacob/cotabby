import Darwin
import Foundation
import Logging
import Network

/// File overview:
/// The transport half of the external-editor bridge: a Unix domain socket listener that speaks
/// newline-delimited JSON.
///
/// Why a Unix socket instead of loopback TCP:
/// - no ephemeral port to collide with or to discover;
/// - unreachable from another host, and the kernel enforces the socket file's mode (`0600`);
/// - connection identity is a filesystem path, so no auth token is needed.
///
/// Why its own type:
/// The coordinator owns editing semantics (debounce, generation, acceptance). The socket owns
/// bytes, framing, the handshake, and connection lifecycle. This type also keeps the per-connection
/// capability record, so the coordinator never parses transport state.
///
/// Threading:
/// Every Network callback is delivered on the main queue (`start(queue: .main)`), so the
/// `MainActor` state below is only touched there. `MainActor.assumeIsolated` mirrors
/// `InputMonitor`'s event-tap callbacks and is safe because the queue is known to be main.
///
/// Multi-client:
/// Each accepted connection gets an `ExternalEditorClientID`; messages, status, and errors are
/// routed back by that identity. The coordinator decides which client owns the global accept tap.
@MainActor
final class ExternalEditorBridgeServer {
    var onMessage: ((ExternalEditorClientMessage, ExternalEditorClientID) -> Void)?
    var onClientConnected: ((
        ExternalEditorClientID,
        ExternalEditorClientInfo?,
        ExternalEditorClientCapabilities?
    ) -> Void)?
    var onClientDisconnected: ((ExternalEditorClientID) -> Void)?
    /// Current engine/enabled status reported in `hello_ok` and `status`/`status_request`.
    var statusProvider: (() -> ExternalEditorStatus)?
    /// Bound socket path, delivered once the listener is ready.
    var onReady: ((String) -> Void)?
    var onFailure: ((Error) -> Void)?

    private final class ConnectionState {
        let id: ExternalEditorClientID
        let connection: NWConnection
        var buffer = Data()
        var authenticated = false
        /// Set once an error frame is being flushed ahead of a close. Framing stops immediately so
        /// one bad line cannot produce one error frame per line still buffered behind it.
        var closing = false
        var info: ExternalEditorClientInfo?
        var capabilities: ExternalEditorClientCapabilities?

        init(id: ExternalEditorClientID, connection: NWConnection) {
            self.id = id
            self.connection = connection
        }
    }

    private let socketPath: String
    private var listener: NWListener?
    private var connections: [ExternalEditorClientID: ConnectionState] = [:]
    private var isStopped = false
    /// True only when *this* listener bound the socket path. `stop()` must not unlink a path another
    /// running instance owns (a Dev build next to production shares it).
    private var ownsSocketPath = false

    /// A local socket only ever has a handful of legitimate clients (one per editor window or TUI).
    /// The cap keeps a runaway client from pinning an unbounded number of `NWConnection`s and
    /// buffers in this process.
    private static let maximumConnections = 32

    init(socketPath: String) {
        self.socketPath = socketPath
    }

    // MARK: - Lifecycle

    func start() {
        guard listener == nil, !isStopped else { return }

        // A crashed previous launch leaves the socket inode behind, and bind would then fail with
        // EADDRINUSE. The app is single-instance *per bundle*, but the socket path is shared between
        // Cotabby and Cotabby Dev, so "clear it and bind" would silently steal the other running
        // instance's clients. Only an inode that nothing is listening on is stale.
        if Self.isLiveSocket(atPath: socketPath) {
            CotabbyLogger.bridge.warning(
                "Bridge socket is already served by another Cotabby instance; leaving it alone"
            )
            return
        }
        try? FileManager.default.removeItem(atPath: socketPath)

        let parameters = NWParameters.tcp
        // `NWListener` accepts a Unix endpoint through `requiredLocalEndpoint` even though the
        // public initializer only takes ports; this is Network.framework's local-IPC path.
        parameters.requiredLocalEndpoint = .unix(path: socketPath)

        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            CotabbyLogger.bridge.error("Bridge listener could not be created: \(error.localizedDescription)")
            onFailure?(error)
            return
        }
        self.listener = listener

        listener.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch state {
                case .ready:
                    // The directory is private, but tighten the inode too: only this user may
                    // connect. This is the whole authentication story now that the port/token are
                    // gone.
                    try? FileManager.default.setAttributes(
                        [.posixPermissions: 0o600],
                        ofItemAtPath: self.socketPath
                    )
                    self.ownsSocketPath = true
                    CotabbyLogger.bridge.info("Bridge listening on unix:\(self.socketPath)")
                    self.onReady?(self.socketPath)
                case .failed(let error):
                    CotabbyLogger.bridge.error("Bridge listener failed: \(error.localizedDescription)")
                    // Forget the dead listener so a later `start()` can retry. The socket inode is
                    // deliberately left alone: the failure may be EADDRINUSE for an inode another
                    // process just bound, and unlinking that would break it.
                    self.listener = nil
                    self.onFailure?(error)
                case .cancelled:
                    CotabbyLogger.bridge.info("Bridge listener cancelled")
                default:
                    break
                }
            }
        }

        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated {
                self?.accept(connection)
            }
        }

        listener.start(queue: .main)
    }

    func stop() {
        isStopped = true
        for state in connections.values {
            state.connection.stateUpdateHandler = nil
            state.connection.cancel()
        }
        connections.removeAll()
        listener?.stateUpdateHandler = nil
        listener?.cancel()
        listener = nil
        // Network.framework usually unlinks the inode on cancel; do it explicitly so a crash or a
        // cancelled listener can never leave a stale path that blocks the next launch. Only when
        // this listener bound the path: unlinking a live instance's socket would orphan it.
        if ownsSocketPath {
            try? FileManager.default.removeItem(atPath: socketPath)
            ownsSocketPath = false
        }
    }

    // MARK: - Connections

    private func accept(_ connection: NWConnection) {
        guard connections.count < Self.maximumConnections else {
            CotabbyLogger.bridge.warning("Bridge refused a connection: too many clients")
            connection.cancel()
            return
        }
        let state = ConnectionState(id: ExternalEditorClientID(), connection: connection)
        connections[state.id] = state

        connection.stateUpdateHandler = { [weak self] newState in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch newState {
                case .ready:
                    self.receive(on: state)
                case .failed, .cancelled:
                    self.drop(state)
                default:
                    break
                }
            }
        }
        connection.start(queue: .main)
    }

    private func receive(on state: ConnectionState) {
        state.connection.receive(
            minimumIncompleteLength: 1,
            maximumLength: 1 << 16
        ) { [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let data, !data.isEmpty {
                    self.ingest(data, from: state)
                }
                if isComplete || error != nil {
                    self.drop(state)
                } else if !state.closing {
                    // While closing, the pending `sendAndClose` completion owns the cancel; dropping
                    // here would abort the very error frame the client is about to read.
                    self.receive(on: state)
                }
            }
        }
    }

    private func drop(_ state: ConnectionState) {
        guard connections.removeValue(forKey: state.id) != nil else { return }
        // Break the `connection → stateUpdateHandler → state → connection` retain cycle. Network
        // keeps its handlers until the object dies, so without this every closed client would keep
        // its buffered bytes and socket alive for the life of the app.
        state.connection.stateUpdateHandler = nil
        // A receive error or an oversized frame drops the client without any state transition, so
        // cancel here too; it is idempotent for connections that already failed or cancelled.
        state.connection.cancel()
        if state.authenticated {
            onClientDisconnected?(state.id)
        }
    }

    // MARK: - Framing

    private func ingest(_ data: Data, from state: ConnectionState) {
        state.buffer.append(data)

        // A client that floods without a newline is misbehaving; cap the unframed buffer so a bug
        // cannot grow memory without bound.
        if state.buffer.count > 4 << 20 {
            CotabbyLogger.bridge.error("Bridge dropping a client with an oversized frame")
            state.closing = true
            state.connection.cancel()
            return
        }

        while !state.closing, let newline = state.buffer.firstIndex(of: 0x0A) {
            let line = state.buffer[state.buffer.startIndex..<newline]
            state.buffer.removeSubrange(state.buffer.startIndex...newline)
            guard !line.isEmpty else { continue }
            handleLine(Data(line), from: state)
        }
    }

    private func handleLine(_ data: Data, from state: ConnectionState) {
        let message: ExternalEditorClientMessage
        do {
            message = try JSONDecoder().decode(ExternalEditorClientMessage.self, from: data)
        } catch {
            CotabbyLogger.bridge.error("Bridge could not decode a line: \(error.localizedDescription)")
            sendAndClose(.error(code: "malformed_message", message: "malformed message", sequence: nil), on: state)
            return
        }

        switch message {
        case .hello(let protocolVersion, let client, let capabilities):
            if let protocolVersion, protocolVersion != ExternalEditorBridgeProtocol.version {
                sendAndClose(
                    .error(
                        code: "unsupported_protocol",
                        message: "unsupported protocol \(protocolVersion)",
                        sequence: nil
                    ),
                    on: state
                )
                return
            }
            let wasAuthenticated = state.authenticated
            state.authenticated = true
            state.info = client
            state.capabilities = capabilities
            send(
                .helloOK(
                    server: Self.serverInfo,
                    capabilities: ExternalEditorBridgeProtocol.serverCapabilities,
                    status: currentStatus()
                ),
                to: state
            )
            if !wasAuthenticated {
                onClientConnected?(state.id, client, capabilities)
            }
            CotabbyLogger.bridge.info("Bridge client connected: \(client?.name ?? "unknown")")

        case .ping(let nonce):
            send(.pong(nonce: nonce), to: state)

        case .statusRequest:
            send(.status(currentStatus()), to: state)

        case .context, .acceptRequest, .cancel, .dismiss:
            guard state.authenticated else {
                sendAndClose(
                    .error(code: "hello_required", message: "hello required", sequence: nil),
                    on: state
                )
                return
            }
            onMessage?(message, state.id)
        }
    }

    // MARK: - Sending

    func send(_ message: ExternalEditorServerMessage, to client: ExternalEditorClientID) {
        guard let state = connections[client] else { return }
        send(message, to: state)
    }

    private func send(
        _ message: ExternalEditorServerMessage,
        to state: ConnectionState,
        closeAfterSend: Bool = false
    ) {
        let data: Data
        do {
            data = try message.encodedLine()
        } catch {
            CotabbyLogger.bridge.error("Bridge could not encode a message: \(error.localizedDescription)")
            if closeAfterSend { state.connection.cancel() }
            return
        }
        state.connection.send(content: data, completion: .contentProcessed { error in
            if let error {
                CotabbyLogger.bridge.error("Bridge send failed: \(error.localizedDescription)")
            }
            if closeAfterSend {
                state.connection.cancel()
            }
        })
    }

    private func sendAndClose(_ message: ExternalEditorServerMessage, on state: ConnectionState) {
        // Cancel from the send completion, not right after queueing: `cancel()` aborts immediately
        // and would discard the queued bytes, leaving the client with a bare EOF instead of the
        // reason it is being disconnected.
        state.closing = true
        send(message, to: state, closeAfterSend: true)
    }

    private func currentStatus() -> ExternalEditorStatus {
        statusProvider?() ?? ExternalEditorStatus(
            enabled: false,
            engine: "unknown",
            model: nil,
            reason: "statusUnavailable"
        )
    }

    private static var serverInfo: ExternalEditorServerInfo {
        ExternalEditorServerInfo(
            name: "cotabby",
            version: Bundle.main.cotabbyShortVersion ?? "unknown"
        )
    }

    // MARK: - Socket probing

    /// True when something is already accepting connections on `path`.
    ///
    /// A crashed launch leaves the socket inode behind with nothing listening: `connect` fails
    /// (`ECONNREFUSED`/`ENOENT`), so the inode is stale and unlinking it is the repair. A *live*
    /// listener means another Cotabby instance already owns the path (production next to Dev, both
    /// of which use the same Application Support folder), and unlinking would silently steal its
    /// clients. A plain file at the path is never a listener, so it reads as stale.
    ///
    /// `nonisolated` because it touches only POSIX state, never the listener's actor-bound fields;
    /// that also makes it directly testable.
    nonisolated static func isLiveSocket(atPath path: String) -> Bool {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(path.utf8)
        // `sun_path` is a fixed-size C array; a longer path cannot be bound at all, so it cannot be
        // live.
        guard pathBytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return false }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: pathBytes)
        }
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                connect(descriptor, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
    }
}
