import Darwin
import XCTest
@testable import Cotabby

/// Locks the external-editor bridge contract: wire decoding/encoding, the context → request
/// translation, the stale-vs-live socket probe, and a real Unix-socket handshake/error round trip.
/// The coordinator's accept-tap routing is orchestration and is still not exercised here; these
/// tests keep the contract the editor plugins depend on from drifting.
final class ExternalEditorBridgeTests: XCTestCase {
    /// Socket paths this test asked for. Removed in `tearDown`, including the sidecar `.lock` file
    /// the server keeps for its whole lifetime by design, so a run cannot litter `/tmp`.
    private var socketArtifacts: Set<String> = []

    override func tearDown() {
        for path in socketArtifacts {
            try? FileManager.default.removeItem(atPath: path)
            try? FileManager.default.removeItem(atPath: path + ".lock")
        }
        socketArtifacts.removeAll()
        super.tearDown()
    }

    private func makeSocketPath(_ label: String) -> String {
        let path = Self.shortSocketPath(label)
        socketArtifacts.insert(path)
        return path
    }

    // MARK: Message decoding

    func testDecodesRichContextMessage() throws {
        let json = """
        {"type":"context","protocol":2,"sequence":7,"filetype":"lua","language":"en",
         "path":"/tmp/init.lua","line":3,"column":4,"prefix":"local x","suffix":"\\nreturn x",
         "surface":"OpenCode","extraContext":"User: hi","applicationName":"Alacritty",
         "options":{"multiLine":true,"maxWords":12}}
        """
        let message = try JSONDecoder().decode(
            ExternalEditorClientMessage.self,
            from: Data(json.utf8)
        )
        guard case .context(let context) = message else {
            return XCTFail("Expected a context message")
        }
        XCTAssertEqual(context.sequence, 7)
        XCTAssertEqual(context.filetype, "lua")
        XCTAssertEqual(context.language, "en")
        XCTAssertEqual(context.path, "/tmp/init.lua")
        XCTAssertEqual(context.line, 3)
        XCTAssertEqual(context.column, 4)
        XCTAssertEqual(context.prefix, "local x")
        XCTAssertEqual(context.suffix, "\nreturn x")
        XCTAssertEqual(context.surface, "OpenCode")
        XCTAssertEqual(context.extraContext, "User: hi")
        XCTAssertEqual(context.applicationName, "Alacritty")
        XCTAssertEqual(context.options?.multiLine, true)
        XCTAssertEqual(context.options?.maxWords, 12)
    }

    func testDecodesHelloAndDismiss() throws {
        let hello = try JSONDecoder().decode(
            ExternalEditorClientMessage.self,
            from: Data(
                #"{"type":"hello","protocol":2,"client":{"name":"nvim","version":"0.1"},"capabilities":{"streaming":true}}"#
                    .utf8
            )
        )
        guard case .hello(let version, let client, let capabilities) = hello else {
            return XCTFail("Expected a hello message")
        }
        XCTAssertEqual(version, 2)
        XCTAssertEqual(client?.name, "nvim")
        XCTAssertEqual(client?.version, "0.1")
        XCTAssertEqual(capabilities?.streaming, true)

        let dismiss = try JSONDecoder().decode(
            ExternalEditorClientMessage.self,
            from: Data(#"{"type":"dismiss"}"#.utf8)
        )
        guard case .dismiss = dismiss else {
            return XCTFail("Expected a dismiss message")
        }
    }

    func testDecodesAcceptRequestAndCancel() throws {
        let accept = try JSONDecoder().decode(
            ExternalEditorClientMessage.self,
            from: Data(#"{"type":"accept_request","sequence":8,"mode":"full"}"#.utf8)
        )
        guard case .acceptRequest(let sequence, let mode) = accept else {
            return XCTFail("Expected an accept_request message")
        }
        XCTAssertEqual(sequence, 8)
        XCTAssertEqual(mode, .full)

        let cancel = try JSONDecoder().decode(
            ExternalEditorClientMessage.self,
            from: Data(#"{"type":"cancel","sequence":9}"#.utf8)
        )
        guard case .cancel(let cancelSequence) = cancel else {
            return XCTFail("Expected a cancel message")
        }
        XCTAssertEqual(cancelSequence, 9)
    }

    func testRejectsUnknownMessageType() {
        XCTAssertThrowsError(
            try JSONDecoder().decode(
                ExternalEditorClientMessage.self,
                from: Data(#"{"type":"nope"}"#.utf8)
            )
        )
    }

    func testUnknownAcceptModeFallsBackToWord() throws {
        let message = try JSONDecoder().decode(
            ExternalEditorClientMessage.self,
            from: Data(#"{"type":"accept_request","mode":"phrase"}"#.utf8)
        )
        guard case .acceptRequest(let sequence, let mode) = message else {
            return XCTFail("Expected an accept_request message")
        }
        XCTAssertNil(sequence)
        XCTAssertEqual(mode, .word)
    }

    // MARK: Capabilities

    /// `hello_ok` must not advertise a mode `accept_request` cannot decode. The capability list is
    /// derived from the wire enum; this locks the derivation and the public contract together.
    func testAdvertisedAcceptModesMatchTheWireEnum() {
        let advertised = ExternalEditorBridgeProtocol.serverCapabilities.acceptModes
        XCTAssertEqual(advertised, ExternalEditorAcceptMode.allCases.map(\.rawValue))
        XCTAssertEqual(advertised, ["word", "full"])
    }

    // MARK: Message encoding

    func testHelloOKEncodesHandshakeObjects() throws {
        let object = try encodedObject(
            .helloOK(
                server: ExternalEditorServerInfo(name: "cotabby", version: "2.0"),
                capabilities: ExternalEditorBridgeProtocol.serverCapabilities,
                status: ExternalEditorStatus(
                    enabled: true,
                    engine: "llamaOpenSource",
                    model: "model.gguf",
                    reason: nil
                )
            )
        )
        XCTAssertEqual(object["type"] as? String, "hello_ok")
        XCTAssertEqual(object["protocol"] as? Int, ExternalEditorBridgeProtocol.version)
        let server = object["server"] as? [String: Any]
        XCTAssertEqual(server?["name"] as? String, "cotabby")
        XCTAssertEqual(server?["version"] as? String, "2.0")
        XCTAssertNotNil(object["capabilities"])
        XCTAssertNotNil(object["status"])
        XCTAssertNil(object["protocolVersion"], "The wire key must be `protocol`, not `protocolVersion`")
    }

    func testSuggestionEncodesKindAndReplaceLength() throws {
        let object = try encodedObject(
            .suggestion(
                sequence: 3,
                requestID: "req_x",
                text: "hello",
                kind: .continuation,
                replaceLength: 0
            )
        )
        XCTAssertEqual(object["type"] as? String, "suggestion")
        XCTAssertEqual(object["sequence"] as? Int, 3)
        XCTAssertEqual(object["requestID"] as? String, "req_x")
        XCTAssertEqual(object["kind"] as? String, "continuation")
        XCTAssertEqual(object["replaceLength"] as? Int, 0)
    }

    func testAcceptEncodesChunkModeAndRemaining() throws {
        let object = try encodedObject(
            .accept(sequence: 11, text: "name", mode: .word, remaining: " is here")
        )
        XCTAssertEqual(object["type"] as? String, "accept")
        XCTAssertEqual(object["sequence"] as? Int, 11)
        XCTAssertEqual(object["text"] as? String, "name")
        XCTAssertEqual(object["mode"] as? String, "word")
        XCTAssertEqual(object["remaining"] as? String, " is here")
    }

    func testHideAllowsNilSequence() throws {
        let object = try encodedObject(.hide(sequence: nil, reason: "focusChanged"))
        XCTAssertEqual(object["type"] as? String, "hide")
        XCTAssertEqual(object["reason"] as? String, "focusChanged")
        XCTAssertNil(object["sequence"])
    }

    // MARK: Request construction

    @MainActor
    func testRejectsBlankPrefix() {
        let context = makeContext(prefix: "   \n\t")
        let request = ExternalEditorRequestFactory.buildRequest(
            context: context,
            settings: CotabbyTestFixtures.settingsSnapshot(),
            configuration: .standard,
            applicationName: "Alacritty",
            bundleIdentifier: "org.alacritty",
            generation: 1
        )
        XCTAssertNil(request)
    }

    @MainActor
    func testBuildsRequestFromPrefix() throws {
        let context = makeContext(sequence: 4, filetype: "swift", prefix: "let greeting = ", path: "/tmp/a.swift")
        let built = try XCTUnwrap(
            ExternalEditorRequestFactory.buildRequest(
                context: context,
                settings: CotabbyTestFixtures.settingsSnapshot(),
                configuration: .standard,
                applicationName: "Alacritty",
                bundleIdentifier: "org.alacritty",
                generation: 9
            )
        )
        XCTAssertEqual(built.request.generation, 9)
        XCTAssertEqual(built.request.prefixText, "let greeting = ")
        XCTAssertTrue(built.request.prompt.contains("let greeting = "))
        // The bridge context is not an AX secure field and carries the text the client sent.
        XCTAssertFalse(built.request.context.isSecure)
        XCTAssertEqual(built.request.context.precedingText, "let greeting = ")
        XCTAssertEqual(built.request.context.trailingText, "")
        XCTAssertEqual(built.request.context.bundleIdentifier, "org.alacritty")
    }

    @MainActor
    func testExtraContextReachesThePrompt() throws {
        let context = makeContext(
            prefix: "hello",
            extraContext: "User: fix the tests\nAssistant: which suite?"
        )
        let built = try XCTUnwrap(
            ExternalEditorRequestFactory.buildRequest(
                context: context,
                settings: CotabbyTestFixtures.settingsSnapshot(),
                configuration: .standard,
                applicationName: "OpenCode",
                bundleIdentifier: "org.alacritty",
                generation: 2
            )
        )
        XCTAssertTrue(built.request.prompt.contains("Earlier in this conversation"))
        // `PromptContextSanitizer` keeps letters, digits, whitespace, "@" and "." so stripped
        // punctuation becomes a space; the words are what the model conditions on.
        XCTAssertTrue(built.request.prompt.contains("Assistant which suite"))
    }

    @MainActor
    func testGenerationOptionsOverrideSettings() throws {
        let context = makeContext(
            prefix: "let x = ",
            options: ExternalEditorGenerationOptions(multiLine: true, maxWords: 30)
        )
        let built = try XCTUnwrap(
            ExternalEditorRequestFactory.buildRequest(
                context: context,
                settings: CotabbyTestFixtures.settingsSnapshot(),
                configuration: .standard,
                applicationName: "Alacritty",
                bundleIdentifier: "org.alacritty",
                generation: 1
            )
        )
        XCTAssertTrue(built.request.isMultiLineEnabled)
        XCTAssertEqual(built.request.wordRange?.highWords, 30)
    }

    @MainActor
    func testWindowTitleFallsBackToSurfaceThenPath() throws {
        let surface = makeContext(prefix: "abc", path: "/tmp/init.lua", surface: "OpenCode")
        let builtWithSurface = try XCTUnwrap(
            ExternalEditorRequestFactory.buildRequest(
                context: surface,
                settings: CotabbyTestFixtures.settingsSnapshot(),
                configuration: .standard,
                applicationName: "Alacritty",
                bundleIdentifier: "org.alacritty",
                generation: 1
            )
        )
        XCTAssertEqual(builtWithSurface.request.context.windowTitle, "OpenCode")

        let path = makeContext(prefix: "abc", path: "/tmp/init.lua")
        let builtWithPath = try XCTUnwrap(
            ExternalEditorRequestFactory.buildRequest(
                context: path,
                settings: CotabbyTestFixtures.settingsSnapshot(),
                configuration: .standard,
                applicationName: "Alacritty",
                bundleIdentifier: "org.alacritty",
                generation: 1
            )
        )
        XCTAssertEqual(builtWithPath.request.context.windowTitle, "/tmp/init.lua")
    }

    // MARK: Socket probe

    /// The probe decides whether a socket inode is stale or belongs to a live instance. It is the
    /// bridge's only C struct interop, so it is worth a real listening socket rather than a mock.
    func testLiveSocketProbeDistinguishesListenerFromStaleInode() throws {
        let path = makeSocketPath("probe")
        defer { try? FileManager.default.removeItem(atPath: path) }

        XCTAssertFalse(ExternalEditorBridgeServer.isLiveSocket(atPath: path))

        let descriptor = try bindUnixListener(at: path)
        // A bound, listening socket is exactly what a running Cotabby leaves behind.
        XCTAssertTrue(ExternalEditorBridgeServer.isLiveSocket(atPath: path))

        // Closing leaves the inode but nothing listening: that is the stale case the bridge repairs.
        Darwin.close(descriptor)
        XCTAssertFalse(ExternalEditorBridgeServer.isLiveSocket(atPath: path))
    }

    /// A second instance must not unlink (and later delete) the socket another instance owns, which
    /// is exactly the Cotabby/`Cotabby Dev` case: both use the same Application Support folder.
    @MainActor
    func testServerLeavesAnotherInstancesSocketAndPathAlone() async throws {
        let path = makeSocketPath("live")
        defer {
            try? FileManager.default.removeItem(atPath: path)
            try? FileManager.default.removeItem(atPath: path + ".lock")
        }
        let other = try bindUnixListener(at: path)
        defer { Darwin.close(other) }

        let server = ExternalEditorBridgeServer(socketPath: path)
        let ready = expectation(description: "this instance must not become ready")
        ready.isInverted = true
        server.onReady = { _ in ready.fulfill() }
        server.start()
        await fulfillment(of: [ready], timeout: 0.5)
        server.stop()

        XCTAssertTrue(
            FileManager.default.fileExists(atPath: path),
            "stop() must not unlink a socket this instance never bound"
        )
        XCTAssertTrue(ExternalEditorBridgeServer.isLiveSocket(atPath: path))
    }

    // MARK: Transport

    /// End-to-end handshake over the real Unix socket: v2 is accepted and `hello_ok` advertises the
    /// modes `accept_request` can actually decode. This is the contract the editor plugins read.
    @MainActor
    func testServerHandshakeOverUnixSocket() async throws {
        let (server, path) = try await startServer()
        defer { server.stop() }

        let reply = try await Self.exchange(
            path: path,
            lines: [
                #"{"type":"hello","protocol":2,"client":{"name":"audit"},"capabilities":{"streaming":true}}"#,
                #"{"type":"ping","nonce":99}"#,
            ],
            expectClose: false
        )
        let objects = reply.objects
        XCTAssertEqual(
            objects.count,
            2,
            "hello_ok and pong, in order; wrote=\(reply.bytesWritten) errno=\(reply.writeError) "
                + "timeouts=\(reply.pollTimeouts) raw=\(reply.raw)"
        )
        XCTAssertEqual(objects.first?["type"] as? String, "hello_ok")
        XCTAssertEqual(objects.first?["protocol"] as? Int, 2)
        let capabilities = objects.first?["capabilities"] as? [String: Any]
        XCTAssertEqual(capabilities?["acceptModes"] as? [String], ["word", "full"])
        XCTAssertEqual(objects.last?["type"] as? String, "pong")
        XCTAssertEqual(objects.last?["nonce"] as? Int, 99)
    }

    /// End-to-end proof of the error path: a malformed line must produce one `error` frame and then
    /// EOF. The old `sendAndClose` cancelled right after queueing the frame, which aborted the write
    /// and left the client with a bare EOF (reproduced against the live app before the fix).
    @MainActor
    func testServerReportsMalformedFrameBeforeClosingConnection() async throws {
        let (server, path) = try await startServer()
        defer { server.stop() }

        let reply = try await Self.exchange(
            path: path,
            lines: [
                "{not json",
                // Buffered behind the bad line: a closing connection must not answer this one too.
                #"{"type":"hello","protocol":2,"client":{"name":"audit"}}"#,
            ],
            expectClose: true
        )
        XCTAssertTrue(reply.closed, "the server must close after the error frame")
        XCTAssertEqual(reply.objects.count, 1, "exactly one error frame: \(reply.raw)")
        let first = try XCTUnwrap(reply.objects.first)
        XCTAssertEqual(first["type"] as? String, "error")
        XCTAssertEqual(first["code"] as? String, "malformed_message")
    }

    /// A context before `hello` must be refused with `hello_required`, again flushing before close.
    @MainActor
    func testServerRequiresHandshakeBeforeContext() async throws {
        let (server, path) = try await startServer()
        defer { server.stop() }

        let reply = try await Self.exchange(
            path: path,
            lines: [#"{"type":"context","sequence":1,"prefix":"x"}"#],
            expectClose: true
        )
        XCTAssertTrue(reply.closed)
        XCTAssertEqual(reply.objects.first?["code"] as? String, "hello_required")
    }

    // MARK: Helpers

    private func makeContext(
        sequence: Int = 1,
        filetype: String = "lua",
        prefix: String = "abc",
        path: String? = nil,
        surface: String? = nil,
        extraContext: String? = nil,
        options: ExternalEditorGenerationOptions? = nil
    ) -> ExternalEditorContext {
        ExternalEditorContext(
            sequence: sequence,
            filetype: filetype,
            language: nil,
            path: path,
            line: 1,
            column: prefix.count,
            prefix: prefix,
            suffix: "",
            surface: surface,
            extraContext: extraContext,
            applicationName: "Alacritty",
            bundleIdentifier: "org.alacritty",
            windowTitle: nil,
            options: options
        )
    }

    private func encodedObject(_ message: ExternalEditorServerMessage) throws -> [String: Any] {
        let data = try message.encodedLine()
        let object = try JSONSerialization.jsonObject(with: data)
        return try XCTUnwrap(object as? [String: Any])
    }

    // MARK: Socket test harness

    /// `sun_path` is 104 bytes and `NSTemporaryDirectory()` alone is already ~50, so the tests use a
    /// short `/tmp` path to exercise the bridge instead of the kernel's path-length limit.
    private static func shortSocketPath(_ label: String) -> String {
        "/tmp/cotabby-\(label)-\(UUID().uuidString.prefix(8)).sock"
    }

    /// Binds and listens on a Unix socket, standing in for another running Cotabby instance.
    private func bindUnixListener(at path: String) throws -> Int32 {
        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw POSIXError(.ENFILE) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            Darwin.close(descriptor)
            throw POSIXError(.ENAMETOOLONG)
        }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes)
        }
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Darwin.bind(descriptor, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        // A generous backlog: the liveness probe connects once per check and this stand-in never
        // accepts, so a backlog of 1 would make the second check fail with EAGAIN.
        guard bound == 0, Darwin.listen(descriptor, 32) == 0 else {
            let code = POSIXErrorCode(rawValue: errno) ?? .EIO
            Darwin.close(descriptor)
            throw POSIXError(code)
        }
        return descriptor
    }

    /// The lock makes "probe then bind" atomic across instances, so a second Cotabby cannot unlink a
    /// socket the first just bound. `flock` is per open file description, so two descriptors in this
    /// one process conflict exactly like two processes would.
    @MainActor
    func testSecondInstanceCannotTakeASocketThatIsAlreadyLocked() async throws {
        let (first, path) = try await startServer()
        defer {
            first.stop()
            try? FileManager.default.removeItem(atPath: path + ".lock")
        }

        let second = ExternalEditorBridgeServer(socketPath: path)
        let ready = expectation(description: "the second instance must not become ready")
        ready.isInverted = true
        second.onReady = { _ in ready.fulfill() }
        second.start()
        await fulfillment(of: [ready], timeout: 0.5)
        second.stop()

        XCTAssertTrue(
            FileManager.default.fileExists(atPath: path),
            "the second instance must not unlink the first instance's socket"
        )
        XCTAssertTrue(ExternalEditorBridgeServer.isLiveSocket(atPath: path))
    }

    /// Cleanup is tied to the inode this listener bound, not to the path. If another instance had
    /// unlinked and rebound the path during shutdown, removing the path would orphan that listener.
    @MainActor
    func testStopLeavesAReplacementSocketAlone() async throws {
        let (server, path) = try await startServer()
        defer {
            server.stop()
            try? FileManager.default.removeItem(atPath: path)
            try? FileManager.default.removeItem(atPath: path + ".lock")
        }

        // Stand in for a replacement listener that took the path while this one was shutting down.
        try? FileManager.default.removeItem(atPath: path)
        let replacement = try bindUnixListener(at: path)
        defer { Darwin.close(replacement) }

        server.stop()

        XCTAssertTrue(
            FileManager.default.fileExists(atPath: path),
            "stop() must only unlink the inode it bound"
        )
        XCTAssertTrue(ExternalEditorBridgeServer.isLiveSocket(atPath: path))
    }

    @MainActor
    private func startServer() async throws -> (ExternalEditorBridgeServer, String) {
        let path = makeSocketPath("server")
        try? FileManager.default.removeItem(atPath: path)
        try? FileManager.default.removeItem(atPath: path + ".lock")
        let server = ExternalEditorBridgeServer(socketPath: path)
        let ready = expectation(description: "listener ready at \(path)")
        server.onReady = { _ in ready.fulfill() }
        server.onFailure = { error in XCTFail("listener failed: \(error)") }
        server.start()
        await fulfillment(of: [ready], timeout: 10)
        return (server, path)
    }

    /// `Sendable` on purpose: the blocking socket work runs off the main actor (which is the
    /// listener's own queue) and only carries plain value types back.
    private struct ClientReply: Sendable {
        let raw: String
        let closed: Bool
        /// Diagnostics so a failing exchange says *why* (write errors, poll timeouts) instead of a
        /// bare "nothing arrived".
        let bytesWritten: Int
        let writeError: Int32
        let pollTimeouts: Int

        var objects: [[String: Any]] {
            raw.split(separator: "\n").compactMap {
                try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
            }
        }
    }

    /// Connects to `path`, writes every frame, then reads until EOF (`expectClose`) or until a
    /// short quiet gap, so a non-closing exchange does not pay a multi-second timeout. Runs on a
    /// global queue because the test's main actor is the listener's queue: blocking there would
    /// deadlock.
    private nonisolated static func exchange(
        path: String,
        lines: [String],
        expectClose: Bool
    ) async throws -> ClientReply {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                do {
                    continuation.resume(
                        returning: try blockingExchange(path: path, lines: lines, expectClose: expectClose)
                    )
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private nonisolated static func blockingExchange(
        path: String,
        lines: [String],
        expectClose: Bool
    ) throws -> ClientReply {
        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw POSIXError(.ENFILE) }
        defer { Darwin.close(descriptor) }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            throw POSIXError(.ENAMETOOLONG)
        }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes)
        }
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Darwin.connect(descriptor, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { throw POSIXError(.ECONNREFUSED) }

        // The malformed-frame test writes a second line after the server has already closed on the
        // first. Without this, that write raises SIGPIPE and kills the test host before the
        // assertion can report anything useful; with it, the write just returns EPIPE.
        var noSigPipe: Int32 = 1
        guard setsockopt(
            descriptor,
            SOL_SOCKET,
            SO_NOSIGPIPE,
            &noSigPipe,
            socklen_t(MemoryLayout<Int32>.size)
        ) == 0 else {
            throw POSIXError(.EIO)
        }

        var bytesWritten = 0
        var writeError: Int32 = 0
        for line in lines {
            // The wire format is newline-delimited JSON; the harness is the framer here.
            let payload = Array((line.hasSuffix("\n") ? line : line + "\n").utf8)
            let written = payload.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
            if written < 0 { writeError = errno }
            bytesWritten += written
        }

        var buffer = Data()
        var closed = false
        var pollTimeouts = 0
        // A closing exchange waits (bounded) for EOF; a non-closing one stops at the first quiet gap.
        let pollMilliseconds: Int32 = expectClose ? 5_000 : 400
        while true {
            var descriptorEvent = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            guard Darwin.poll(&descriptorEvent, 1, pollMilliseconds) > 0 else {
                pollTimeouts += 1
                break
            }
            var chunk = [UInt8](repeating: 0, count: 4096)
            let count = Darwin.read(descriptor, &chunk, chunk.count)
            if count <= 0 {
                closed = true
                break
            }
            buffer.append(contentsOf: chunk[0..<count])
        }
        return ClientReply(
            raw: String(decoding: buffer, as: UTF8.self),
            closed: closed,
            bytesWritten: bytesWritten,
            writeError: writeError,
            pollTimeouts: pollTimeouts
        )
    }
}
