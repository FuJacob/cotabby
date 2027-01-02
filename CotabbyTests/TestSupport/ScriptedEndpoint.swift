import Foundation
@testable import Cotabby

/// An endpoint whose answers a test chooses: the models it lists, or the error it gives instead. Requests
/// to write text get a short answer unless it is offline. Nothing reaches a network.
@MainActor
enum ScriptedEndpoint {
    static func makeConnection(listing: Listing) -> OpenAICompatibleConnectionModel {
        ScriptedEndpointURLProtocol.script(listing)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ScriptedEndpointURLProtocol.self]
        let client = OpenAICompatibleAPIClient(session: URLSession(configuration: configuration))
        return TestLifetime.retain(OpenAICompatibleConnectionModel(client: client))
    }

    enum Listing {
        case models([String])
        case status(Int)
        /// Success, with a body that is not the list asked for.
        case unreadable(String)
        /// The same, but only once `release` is signalled, so a test can act while the list is on its way.
        /// Gives up after a few seconds, so a test that fails before signalling still ends.
        case heldStatus(Int, release: DispatchSemaphore)
        /// The server is down: no request reaches it, not even one to write text.
        case offline
    }

    /// Changes what the endpoint answers from now on, for a connection already made.
    static func answer(_ listing: Listing) { ScriptedEndpointURLProtocol.script(listing) }

    /// The paths asked for since the last `makeConnection` or `answer`, in order.
    static var requestedPaths: [String] { ScriptedEndpointURLProtocol.requests.compactMap { $0.url?.path } }

    /// The key sent with each of those requests.
    static var sentKeys: [String?] {
        ScriptedEndpointURLProtocol.requests.map { $0.value(forHTTPHeaderField: "Authorization") }
    }
}

private final class ScriptedEndpointURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var listing = ScriptedEndpoint.Listing.models([])
    private nonisolated(unsafe) static var recorded: [URLRequest] = []

    static var requests: [URLRequest] { lock.withLock { recorded } }

    static func script(_ listing: ScriptedEndpoint.Listing) {
        lock.withLock {
            self.listing = listing
            recorded = []
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let listing = Self.lock.withLock {
            Self.recorded.append(request)
            return Self.listing
        }
        if case .offline = listing {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        guard request.url?.path.hasSuffix("/models") == true else {
            let text = #"data: {"choices":[{"delta":{"content":" lazy dog"}}]}"#
            return answer(200, type: "text/event-stream", body: "\(text)\n\ndata: [DONE]\n\n")
        }
        switch listing {
        case .models(let names):
            let entries = names.map { #"{"id":"\#($0)"}"# }.joined(separator: ",")
            answer(200, type: "application/json", body: #"{"data":[\#(entries)]}"#)
        case .status(let code):
            answer(code, type: "application/json", body: "{}")
        case .unreadable(let body):
            answer(200, type: "application/json", body: body)
        case .heldStatus(let code, let release):
            _ = release.wait(timeout: .now() + 5)
            answer(code, type: "application/json", body: "{}")
        case .offline:
            // Handled above, because it fails requests to write text too.
            break
        }
    }

    private func answer(_ status: Int, type: String, body: String) {
        guard let url = request.url, let response = HTTPURLResponse(
            url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": type]
        ) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
