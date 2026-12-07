import Foundation

/// Canonical locations for the external-editor bridge's Unix domain socket and discovery file.
///
/// Why a Unix socket instead of loopback TCP:
/// - there is no port to collide with or to leak in a URL;
/// - it cannot be reached from another host, and the kernel enforces the socket file's mode;
/// - connection identity is a filesystem path, so the plugins do not need a token handshake.
///
/// The app and both editor plugins must agree on the path. This type is the single source of truth
/// on the app side; the plugins derive the same fallback from `$HOME`.
nonisolated enum ExternalEditorBridgePaths {
    static let directoryName = "Cotabby"
    static let socketFileName = "bridge.sock"
    static let discoveryFileName = "bridge.json"

    /// `~/Library/Application Support/Cotabby`.
    static var applicationSupportDirectory: URL? {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent(directoryName, isDirectory: true)
    }

    /// `.../Cotabby/bridge.sock`.
    static var socketURL: URL? {
        applicationSupportDirectory?.appendingPathComponent(socketFileName)
    }

    /// `.../Cotabby/bridge.json`, written at launch so a client that does not want to guess can
    /// read the exact socket path (and the protocol version) from one place.
    static var discoveryURL: URL? {
        applicationSupportDirectory?.appendingPathComponent(discoveryFileName)
    }
}
