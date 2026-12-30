import Foundation
import Security

/// Stores the optional endpoint bearer tokens (one per provider,
/// each with the server it was saved for), and the server the user approved,
/// in the Keychain.
///
/// The settings model owns this service for the app lifetime. The service name includes the bundle
/// identifier so Cotabby and Cotabby Dev do not silently share credentials, and the token is never
/// copied into UserDefaults or diagnostic logs. The approved-server record is not secret, but it sits
/// here rather than in UserDefaults because it is the one value a same-user process must not be able
/// to rewrite with `defaults write`.
@MainActor
final class KeychainOpenAICompatibleCredentialStore: OpenAICompatibleCredentialStoring {
    private let service: String
    /// The account every key used before keys were per provider; read only to migrate it.
    private let legacyAPIKeyAccount = "api-key"
    private let legacyAPIKeyOwnerAccount = "api-key-owner"
    private let approvedOriginAccount = "approved-origin"

    init(bundleIdentifier: String = Bundle.main.bundleIdentifier ?? "com.jacobfu.tabby") {
        service = "\(bundleIdentifier).openai-compatible-endpoint"
    }

    // Keep this explicit while Xcode 26.0–26.3 remain supported. Those toolchains can emit an
    // invalid isolated deinitializer when this class is retained through the credential protocol.
    deinit {}

    func readAPIKey(for provider: OpenAICompatibleProvider) throws -> OpenAICompatibleSavedAPIKey? {
        try readString(account: Self.apiKeyAccount(for: provider), subject: .apiKey)
            .flatMap(OpenAICompatibleSavedAPIKey.init(record:))
    }

    func saveAPIKey(_ apiKey: OpenAICompatibleSavedAPIKey, for provider: OpenAICompatibleProvider) throws {
        try saveString(apiKey.record, account: Self.apiKeyAccount(for: provider), subject: .apiKey)
    }

    func deleteAPIKey(for provider: OpenAICompatibleProvider) throws {
        try deleteItem(account: Self.apiKeyAccount(for: provider), subject: .apiKey)
    }

    func readLegacyAPIKey() throws -> String? {
        try readString(account: legacyAPIKeyAccount, subject: .apiKey)
    }

    func deleteLegacyAPIKey() throws {
        // The key goes first: if the second delete fails, a leftover owner record is harmless, while
        // a key without its owner could be filed under the wrong provider.
        try deleteItem(account: legacyAPIKeyAccount, subject: .apiKey)
        try deleteItem(account: legacyAPIKeyOwnerAccount, subject: .apiKey)
    }

    func readLegacyAPIKeyOwnerRecord() throws -> String? {
        try readString(account: legacyAPIKeyOwnerAccount, subject: .apiKey)
    }

    func saveLegacyAPIKeyOwnerRecord(_ record: String) throws {
        try saveString(record, account: legacyAPIKeyOwnerAccount, subject: .apiKey)
    }

    /// One Keychain item per provider, named by the provider's persisted raw value.
    private static func apiKeyAccount(for provider: OpenAICompatibleProvider) -> String {
        "api-key.\(provider.rawValue)"
    }

    private func deleteItem(account: String, subject: KeychainCredentialError.Subject) throws {
        let status = SecItemDelete(identity(account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainCredentialError(status: status, subject: subject)
        }
    }

    func readApprovedOriginRecord() throws -> String? {
        try readString(account: approvedOriginAccount, subject: .approvedServer)
    }

    func saveApprovedOriginRecord(_ record: String) throws {
        try saveString(record, account: approvedOriginAccount, subject: .approvedServer)
    }

    // MARK: - Generic password items

    private func identity(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    private func readString(account: String, subject: KeychainCredentialError.Subject) throws -> String? {
        var query = identity(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data,
              let value = String(data: data, encoding: .utf8) else {
            throw KeychainCredentialError(status: status, subject: subject)
        }
        return value
    }

    /// Update first so an existing item keeps its access control list; add only when it is missing.
    private func saveString(_ value: String, account: String, subject: KeychainCredentialError.Subject) throws {
        let data = Data(value.utf8)
        let itemIdentity = identity(account: account)
        let update: [String: Any] = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(itemIdentity as CFDictionary, update as CFDictionary)
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else {
            throw KeychainCredentialError(status: updateStatus, subject: subject)
        }

        var insert = itemIdentity
        insert[kSecValueData as String] = data
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(insert as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw KeychainCredentialError(status: addStatus, subject: subject)
        }
    }
}

/// Internal so the connection can tell a Keychain problem from a server that does not answer.
struct KeychainCredentialError: LocalizedError {
    nonisolated enum Subject {
        case apiKey
        case approvedServer

        var displayName: String {
            switch self {
            case .apiKey: return "The endpoint API key"
            case .approvedServer: return "The approved endpoint server"
            }
        }
    }

    let status: OSStatus
    let subject: Subject

    var errorDescription: String? {
        if let message = SecCopyErrorMessageString(status, nil) as String? {
            return "\(subject.displayName) could not be accessed: \(message)"
        }
        return "\(subject.displayName) could not be accessed (Keychain status \(status))."
    }
}
