import Foundation

/// What the Settings API key field holds, kept apart for each provider.
///
/// Why this exists as its own type: the server address and the key are edited side by side, and
/// Connect sends one to the other. A single text draft would keep showing (and then send, and save)
/// the previous provider's key after the address moved to a new provider. Here every key belongs to
/// the provider the field was showing when it was read or typed, so an address change can only ever
/// bring up the new provider's own key. Text typed for another provider is not lost; it comes back
/// with that provider's address.
///
/// The Engine & Model pane owns one value as view state and discards it with the pane. It never
/// touches the Keychain: the pane reads and saves through `SuggestionSettingsModel`.
nonisolated struct OpenAICompatibleAPIKeyDrafts: Equatable {
    private var typed: [OpenAICompatibleProvider: String] = [:]
    private var saved: [OpenAICompatibleProvider: String] = [:]

    /// What the field shows for `provider`: the user's edit if there is one, else its saved key.
    func text(for provider: OpenAICompatibleProvider) -> String {
        typed[provider] ?? saved[provider] ?? ""
    }

    /// The user's edit for `provider`, or nil when they changed nothing. An emptied field is an edit
    /// ("" removes the key), which is why nil and "" must stay distinct: a saved key that could not
    /// be read also shows as empty, and Connect must not delete that one.
    func typedKey(for provider: OpenAICompatibleProvider) -> String? {
        typed[provider]
    }

    func needsSavedKey(for provider: OpenAICompatibleProvider) -> Bool {
        saved[provider] == nil
    }

    mutating func setSavedKey(_ key: String?, for provider: OpenAICompatibleProvider) {
        saved[provider] = key ?? ""
    }

    /// Records an edit. SwiftUI may write a field's unchanged text back on focus; that is not one.
    mutating func type(_ text: String, for provider: OpenAICompatibleProvider) {
        guard text != self.text(for: provider) else { return }
        typed[provider] = text
    }

    /// `key` is now what the Keychain holds for `provider`, so its edit is finished.
    mutating func commit(_ key: String?, for provider: OpenAICompatibleProvider) {
        typed[provider] = nil
        saved[provider] = key ?? ""
    }
}
