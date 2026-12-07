import Combine
import Foundation
import Logging

/// File overview:
/// Orchestrates the external-editor bridge. It owns the product semantics between a raw client
/// message and a generated continuation:
///
/// 1. **Per-client sessions.** Each connection keeps its own context, in-flight generation, and
///    buffered tail, so two editors can be connected at once.
/// 2. **Debounce + latest-wins.** A newer context retires the client's previous request; a late
///    engine result is discarded by comparing the client's `sequence`.
/// 3. **Streaming.** Clients that advertise `streaming` receive cumulative `partial` messages; the
///    final `suggestion` is always authoritative.
/// 4. **Acceptance.** The global accept tap is answered for the client whose context most recently
///    matched the focused terminal. The same chunking is available explicitly through
///    `accept_request`, for editors with their own keybindings.
///
/// Why not reuse `SuggestionCoordinator`:
/// That type is an AX state machine (focus signatures, host publication lag, overlay geometry,
/// type-through, speculative lookahead). An external editor already knows its own text and caret,
/// so that machinery is inapplicable; this coordinator touches only the generation contract, the
/// settings snapshot, the accept binding, and the input tap slot.
///
/// Ownership and lifetime:
/// Constructed once by `CotabbyAppEnvironment`; started and stopped by `AppDelegate`. It owns the
/// transport strongly and one task per client; the input monitor holds its accept decider weakly.
@MainActor
final class ExternalEditorBridgeCoordinator {
    private let engine: any SuggestionGenerating
    private let settings: SuggestionSettingsModel
    private let configuration: SuggestionConfiguration
    private let focusProvider: any SuggestionFocusProviding
    private let inputMonitor: InputMonitor
    private let statusProvider: () -> ExternalEditorStatus

    private var server: ExternalEditorBridgeServer?
    private var started = false
    private var discoveryURL: URL?
    /// True only when this coordinator wrote the discovery file. `stop()` must not delete a file the
    /// other running instance (production vs Dev) wrote for the same socket path.
    private var wroteDiscovery = false
    private var focusCancellable: AnyCancellable?
    private var isInterceptionActive = false

    /// Per-connection state. A client can be connecting, generating, showing a tail, or idle.
    private struct ClientState {
        var info: ExternalEditorClientInfo?
        var capabilities: ExternalEditorClientCapabilities?
        var context: ExternalEditorContext?
        var contextAt: Date = .distantPast
        var suggestionText: String?
        var suggestionSequence: Int?
        var suggestionRequestID = ""
        var generation: UInt64 = 0
        /// The generation whose authoritative answer (`suggestion` or `hide`) has already been sent.
        /// A `partial` still in flight from the engine is dropped once this matches its generation,
        /// so a late stream frame can never overwrite the final text.
        var finishedGeneration: UInt64 = 0
        var task: Task<Void, Never>?
        /// The terminal bundle id that produced the latest context; used to gate the global accept.
        var terminalBundleIdentifier: String?
    }
    private var clients: [ExternalEditorClientID: ClientState] = [:]

    init(
        engine: any SuggestionGenerating,
        settings: SuggestionSettingsModel,
        configuration: SuggestionConfiguration,
        focusProvider: any SuggestionFocusProviding,
        inputMonitor: InputMonitor,
        statusProvider: @escaping () -> ExternalEditorStatus
    ) {
        self.engine = engine
        self.settings = settings
        self.configuration = configuration
        self.focusProvider = focusProvider
        self.inputMonitor = inputMonitor
        self.statusProvider = statusProvider
    }

    // MARK: - Lifecycle

    func start() {
        guard !started else { return }
        guard let socketURL = ExternalEditorBridgePaths.socketURL,
              let discoveryURL = ExternalEditorBridgePaths.discoveryURL
        else {
            CotabbyLogger.bridge.error("Bridge paths are unavailable")
            return
        }
        started = true
        self.discoveryURL = discoveryURL

        // The listener must bind into an existing private directory. Pass the mode at creation
        // time so the directory is never briefly readable; `createDirectory` ignores `attributes`
        // for a directory that already exists, so tighten that case explicitly.
        let directory = socketURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: directory.path
        )

        let server = ExternalEditorBridgeServer(socketPath: socketURL.path)
        server.statusProvider = { [weak self] in self?.currentStatus() ?? Self.unavailableStatus }
        server.onMessage = { [weak self] message, clientID in
            self?.handle(message, for: clientID)
        }
        server.onClientConnected = { [weak self] clientID, info, capabilities in
            self?.clientConnected(clientID, info: info, capabilities: capabilities)
        }
        server.onClientDisconnected = { [weak self] clientID in
            self?.clientDisconnected(clientID)
        }
        server.onReady = { [weak self] path in
            self?.writeDiscovery(socketPath: path, discoveryURL: discoveryURL)
        }
        self.server = server
        server.start()

        // The accept decider is consulted from the consuming tap's synchronous callback. It reads
        // only coordinator state, never AX, so it is safe on that path.
        inputMonitor.externalBridgeAcceptDecider = { [weak self] keyEvent in
            self?.handleAcceptKey(keyEvent) ?? .notHandled
        }

        focusCancellable = focusProvider.snapshotPublisher.sink { [weak self] snapshot in
            self?.focusDidChange(to: snapshot)
        }

        CotabbyLogger.bridge.info("External editor bridge started")
    }

    func stop() {
        guard started else { return }
        started = false
        for state in clients.values {
            state.task?.cancel()
        }
        clients.removeAll()
        refreshInterception()
        inputMonitor.externalBridgeAcceptDecider = nil
        server?.stop()
        server = nil
        focusCancellable = nil
        removeDiscovery()
        CotabbyLogger.bridge.info("External editor bridge stopped")
    }

    // MARK: - Client lifecycle

    private func clientConnected(
        _ clientID: ExternalEditorClientID,
        info: ExternalEditorClientInfo?,
        capabilities: ExternalEditorClientCapabilities?
    ) {
        clients[clientID] = ClientState(info: info, capabilities: capabilities)
    }

    private func clientDisconnected(_ clientID: ExternalEditorClientID) {
        clients[clientID]?.task?.cancel()
        clients.removeValue(forKey: clientID)
        refreshInterception()
    }

    // MARK: - Inbound messages

    private func handle(_ message: ExternalEditorClientMessage, for clientID: ExternalEditorClientID) {
        switch message {
        case .context(let context):
            guard !context.prefix.isEmpty else {
                cancelTask(clientID)
                clearSuggestion(clientID)
                server?.send(.hide(sequence: context.sequence, reason: "emptyPrefix"), to: clientID)
                return
            }
            var state = clients[clientID] ?? ClientState()
            state.task?.cancel()
            state.task = nil
            state.context = context
            state.contextAt = Date()
            state.terminalBundleIdentifier = resolveTerminal(context: context, info: state.info)
            state.suggestionText = nil
            state.suggestionSequence = nil
            state.suggestionRequestID = ""
            clients[clientID] = state
            // A new context retires the visible tail. Release the accept tap now rather than leaving
            // it armed until the next suggestion arrives (or the client disconnects).
            refreshInterception()
            scheduleGeneration(clientID: clientID, sequence: context.sequence)

        case .acceptRequest(let sequence, let mode):
            if !accept(clientID: clientID, requestedSequence: sequence, mode: mode) {
                server?.send(
                    .error(code: "no_suggestion", message: "No active suggestion", sequence: sequence),
                    to: clientID
                )
            }

        case .cancel(let sequence):
            // `cancel` may name the sequence it cancels. A cancel for a sequence that a newer edit
            // already superseded is stale; honouring it would throw away the newer generation.
            if let sequence, sequence != clients[clientID]?.context?.sequence {
                return
            }
            cancelTask(clientID)
            clearSuggestion(clientID)

        case .dismiss:
            cancelTask(clientID)
            clearSuggestion(clientID)

        case .hello, .ping, .statusRequest:
            // Fully handled by the transport.
            break
        }
    }

    // MARK: - Generation

    private func scheduleGeneration(clientID: ExternalEditorClientID, sequence: Int) {
        cancelTask(clientID)
        let delayMilliseconds = max(0, settings.snapshot.debounceMilliseconds)

        let task = Task { [weak self] in
            if delayMilliseconds > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delayMilliseconds) * 1_000_000)
            }
            guard !Task.isCancelled else { return }
            await self?.generate(clientID: clientID, sequence: sequence)
        }
        clients[clientID]?.task = task
    }

    private func generate(clientID: ExternalEditorClientID, sequence: Int) async {
        guard var state = clients[clientID],
              let context = state.context,
              context.sequence == sequence
        else { return }

        let snapshot = settings.snapshot
        guard snapshot.isGloballyEnabled, !snapshot.isTemporarilyPaused else {
            hideOutward(clientID: clientID, reason: "disabled")
            return
        }

        let focus = focusProvider.snapshot
        let bundleIdentifier = context.bundleIdentifier ?? focus.bundleIdentifier ?? ""
        let applicationName = context.applicationName ?? focus.applicationName
        state.generation &+= 1
        clients[clientID] = state

        guard let built = ExternalEditorRequestFactory.buildRequest(
            context: context,
            settings: snapshot,
            configuration: configuration,
            applicationName: applicationName,
            bundleIdentifier: bundleIdentifier,
            generation: state.generation
        ) else {
            hideOutward(clientID: clientID, reason: "notEligible")
            return
        }

        let request = built.request
        let wantsStreaming = state.capabilities?.streaming == true
        let generation = state.generation
        var onPartial: (@MainActor (SuggestionResult) -> Void)?
        if wantsStreaming {
            onPartial = { [weak self] partial in
                guard let self, !partial.text.isEmpty else { return }
                guard self.clients[clientID]?.context?.sequence == sequence,
                      self.clients[clientID]?.finishedGeneration != generation
                else { return }
                self.server?.send(.partial(sequence: sequence, text: partial.text), to: clientID)
            }
        }

        do {
            let result: SuggestionResult
            if let onPartial {
                result = try await engine.generateSuggestion(for: request, onPartial: onPartial)
            } else {
                result = try await engine.generateSuggestion(for: request)
            }
            // A newer context, a disconnect, or a stop can all happen during generation.
            guard !Task.isCancelled,
                  clients[clientID]?.context?.sequence == sequence,
                  started,
                  server != nil
            else { return }
            present(clientID: clientID, result: result, requestID: request.requestID, sequence: sequence)
        } catch is CancellationError {
            // Expected when a keystroke supersedes this request.
        } catch {
            CotabbyLogger.bridge.error("Bridge generation failed: \(error.localizedDescription)")
            guard clients[clientID]?.context?.sequence == sequence else { return }
            hideOutward(clientID: clientID, reason: "engineError")
        }
    }

    private func present(
        clientID: ExternalEditorClientID,
        result: SuggestionResult,
        requestID: String,
        sequence: Int
    ) {
        guard var state = clients[clientID], state.context?.sequence == sequence else { return }
        let text = result.text
        guard !text.isEmpty else {
            hideOutward(clientID: clientID, reason: result.suppressionReason ?? "emptySuggestion")
            return
        }
        state.suggestionText = text
        state.suggestionSequence = sequence
        state.suggestionRequestID = requestID
        state.finishedGeneration = state.generation
        clients[clientID] = state
        server?.send(
            .suggestion(
                sequence: sequence,
                requestID: requestID,
                text: text,
                kind: .continuation,
                replaceLength: 0
            ),
            to: clientID
        )
        refreshInterception()
        CotabbyLogger.bridge.debug("Bridge presented a suggestion (characters: \(text.count))")
    }

    // MARK: - Acceptance

    /// Called from the global accept tap. Returns `.consume` only when a client accepted.
    private func handleAcceptKey(_ keyEvent: InputMonitorKeyEvent) -> InputMonitorAcceptTapDecision {
        guard let target = acceptTarget() else { return .notHandled }

        let focusedBundle = focusProvider.snapshot.bundleIdentifier
        guard TerminalAppDetector.isTerminal(bundleIdentifier: focusedBundle) else {
            return .notHandled
        }
        if let terminal = target.terminalBundleIdentifier, focusedBundle != terminal {
            return .notHandled
        }
        let bindingBundle = target.terminalBundleIdentifier ?? focusedBundle

        let modifiers = ShortcutModifierMask(eventFlags: keyEvent.flags)
        let wordBinding = settings.resolvedAcceptBinding(forBundleIdentifier: bindingBundle)
        let fullBinding = settings.resolvedFullAcceptBinding(forBundleIdentifier: bindingBundle)

        let mode: ExternalEditorAcceptMode
        if wordBinding.isBound,
           wordBinding.keyCode == keyEvent.keyCode,
           wordBinding.modifiers == modifiers {
            mode = .word
        } else if fullBinding.isBound,
                  fullBinding.keyCode == keyEvent.keyCode,
                  fullBinding.modifiers == modifiers {
            mode = .full
        } else {
            return .notHandled
        }

        guard accept(clientID: target.clientID, requestedSequence: nil, mode: mode) else {
            return .notHandled
        }
        return .consume
    }

    /// The most recent live suggestion wins. In practice one editor is focused at a time, but
    /// keeping this explicit lets several clients coexist.
    private func acceptTarget() -> (clientID: ExternalEditorClientID, terminalBundleIdentifier: String?)? {
        var best: (ExternalEditorClientID, ClientState)?
        for (clientID, state) in clients where state.suggestionText != nil {
            if let current = best, state.contextAt < current.1.contextAt { continue }
            best = (clientID, state)
        }
        guard let best else { return nil }
        return (best.0, best.1.terminalBundleIdentifier)
    }

    @discardableResult
    private func accept(
        clientID: ExternalEditorClientID,
        requestedSequence: Int?,
        mode: ExternalEditorAcceptMode
    ) -> Bool {
        guard var state = clients[clientID],
              let text = state.suggestionText,
              !text.isEmpty
        else { return false }
        if let requestedSequence, state.suggestionSequence != requestedSequence {
            return false
        }

        let sequence = state.suggestionSequence ?? 0
        let chunk: String
        switch mode {
        case .full:
            chunk = text
        case .word:
            chunk = SuggestionSessionReconciler.nextAcceptanceChunk(
                from: text,
                autoAcceptTrailingPunctuation: settings.snapshot.autoAcceptTrailingPunctuation
            )
        }
        guard !chunk.isEmpty else { return false }

        let remaining = String(text.dropFirst(chunk.count))
        server?.send(
            .accept(sequence: sequence, text: chunk, mode: mode, remaining: remaining),
            to: clientID
        )

        if remaining.isEmpty || mode == .full {
            state.suggestionText = nil
            state.suggestionSequence = nil
            state.suggestionRequestID = ""
        } else {
            state.suggestionText = remaining
            // Keep clients that render from `suggestion` in sync with the unconsumed tail.
            server?.send(
                .suggestion(
                    sequence: sequence,
                    requestID: state.suggestionRequestID,
                    text: remaining,
                    kind: .continuation,
                    replaceLength: 0
                ),
                to: clientID
            )
        }
        clients[clientID] = state
        refreshInterception()
        return true
    }

    // MARK: - State helpers

    private func cancelTask(_ clientID: ExternalEditorClientID) {
        clients[clientID]?.task?.cancel()
        clients[clientID]?.task = nil
    }

    private func clearSuggestion(_ clientID: ExternalEditorClientID) {
        guard var state = clients[clientID] else { return }
        state.suggestionText = nil
        state.suggestionSequence = nil
        state.suggestionRequestID = ""
        // Close the in-flight generation: a partial that lands after this must not repaint the
        // ghost the client was just told to drop.
        state.finishedGeneration = state.generation
        clients[clientID] = state
        refreshInterception()
    }

    private func hideOutward(clientID: ExternalEditorClientID, reason: String) {
        guard var state = clients[clientID] else { return }
        let sequence = state.suggestionSequence ?? state.context?.sequence
        state.suggestionText = nil
        state.suggestionSequence = nil
        state.suggestionRequestID = ""
        state.finishedGeneration = state.generation
        clients[clientID] = state
        server?.send(.hide(sequence: sequence, reason: reason), to: clientID)
        refreshInterception()
    }

    private func refreshInterception() {
        let live = clients.values.contains { $0.suggestionText != nil }
        guard live != isInterceptionActive else { return }
        isInterceptionActive = live
        inputMonitor.setExternalBridgeInterceptionActive(live)
    }

    private func resolveTerminal(
        context: ExternalEditorContext,
        info: ExternalEditorClientInfo?
    ) -> String? {
        if let bundle = context.bundleIdentifier,
           TerminalAppDetector.isTerminal(bundleIdentifier: bundle) {
            return bundle
        }
        if let bundle = info?.hostBundleIdentifier,
           TerminalAppDetector.isTerminal(bundleIdentifier: bundle) {
            return bundle
        }
        let focused = focusProvider.snapshot.bundleIdentifier
        if TerminalAppDetector.isTerminal(bundleIdentifier: focused) {
            return focused
        }
        return nil
    }

    private func focusDidChange(to snapshot: FocusSnapshot) {
        let focused = snapshot.bundleIdentifier
        for (clientID, state) in Array(clients) where state.suggestionText != nil {
            if let terminal = state.terminalBundleIdentifier {
                if focused != terminal {
                    hideOutward(clientID: clientID, reason: "focusChanged")
                }
            } else if !TerminalAppDetector.isTerminal(bundleIdentifier: focused) {
                hideOutward(clientID: clientID, reason: "focusChanged")
            }
        }
    }

    private func currentStatus() -> ExternalEditorStatus {
        statusProvider()
    }

    private static var unavailableStatus: ExternalEditorStatus {
        ExternalEditorStatus(enabled: false, engine: "unknown", model: nil, reason: nil)
    }

    // MARK: - Discovery file

    private func writeDiscovery(socketPath: String, discoveryURL: URL) {
        let directory = discoveryURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            // The socket inode is the real gate; the directory is tightened as defence in depth.
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: directory.path
            )
            let payload: [String: Any] = [
                "socket": socketPath,
                "protocol": ExternalEditorBridgeProtocol.version,
            ]
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted])
            try data.write(to: discoveryURL, options: [.atomic])
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: discoveryURL.path
            )
            wroteDiscovery = true
            CotabbyLogger.bridge.info("Bridge discovery file written")
        } catch {
            CotabbyLogger.bridge.error(
                "Bridge could not write the discovery file: \(error.localizedDescription)"
            )
        }
    }

    private func removeDiscovery() {
        guard wroteDiscovery else { return }
        wroteDiscovery = false
        guard let url = discoveryURL ?? ExternalEditorBridgePaths.discoveryURL else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
