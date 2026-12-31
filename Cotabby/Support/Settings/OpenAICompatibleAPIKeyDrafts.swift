import Foundation

/// What the Settings API key field holds, and any problem with it, kept apart for each server.
///
/// Why this exists as its own type: the server address and the key are edited side by side, and
/// Connect sends one to the other. A single text draft would keep showing (and then send, and save)
/// the previous server's key after the address moved on. Here every key belongs to the server the
/// field was showing when it was read or typed, so an address change can only ever bring up the new
/// server's own key. Text typed for another server is not lost; it comes back with that address.
///
/// The Engine & Model pane owns one value as view state and discards it with the pane. It never
/// touches the Keychain: the pane reads and saves through `SuggestionSettingsModel`.
nonisolated struct OpenAICompatibleAPIKeyDrafts: Equatable {
    private var typed: [OpenAICompatibleAPIKeyOwner: String] = [:]
    /// Which providers' keys were read, including the ones that turned out to have none.
    private var readProviders: Set<OpenAICompatibleProvider> = []
    private var saved: [OpenAICompatibleProvider: OpenAICompatibleSavedAPIKey] = [:]
    private var errors: [OpenAICompatibleAPIKeyOwner: String] = [:]

    /// What the field shows for `owner`: the user's edit if there is one, else its saved key.
    func text(for owner: OpenAICompatibleAPIKeyOwner) -> String {
        typed[owner] ?? saved[owner.provider]?.key(for: owner.origin) ?? ""
    }

    /// `text`, or nil when it is empty only because the saved key has not been read, or could not be.
    func knownKey(for owner: OpenAICompatibleAPIKeyOwner) -> String? {
        let text = text(for: owner)
        return text.isEmpty && typed[owner] == nil && needsSavedKey(for: owner.provider) ? nil : text
    }

    /// The key saved for `owner`, without the user's edits. Nil also while it has not been read.
    func savedKey(for owner: OpenAICompatibleAPIKeyOwner) -> String? {
        saved[owner.provider]?.key(for: owner.origin)
    }

    /// The user's edit for `owner`, or nil when they changed nothing. An emptied field is an edit
    /// ("" removes the key), which is why nil and "" must stay distinct: a saved key that could not
    /// be read also shows as empty, and Connect must not delete that one.
    func typedKey(for owner: OpenAICompatibleAPIKeyOwner) -> String? {
        typed[owner]
    }

    /// Whether Connect would change the saved key, so the button must not read "Test Again". Text
    /// typed back to what is saved is no change.
    func hasUnsavedEdit(for owner: OpenAICompatibleAPIKeyOwner) -> Bool {
        guard let typed = typed[owner] else { return false }
        return typed != saved[owner.provider]?.key(for: owner.origin) ?? ""
    }

    /// The last thing that went wrong with this server's key, shown only beside its own address.
    func error(for owner: OpenAICompatibleAPIKeyOwner) -> String? {
        errors[owner]
    }

    mutating func setError(_ message: String, for owner: OpenAICompatibleAPIKeyOwner) {
        errors[owner] = message
    }

    /// A provider has one saved key, so it is read once and then answers for all of its servers.
    func needsSavedKey(for provider: OpenAICompatibleProvider) -> Bool {
        !readProviders.contains(provider)
    }

    mutating func setSavedKey(_ key: OpenAICompatibleSavedAPIKey?, for provider: OpenAICompatibleProvider) {
        readProviders.insert(provider)
        saved[provider] = key
        // Whatever failed before, the provider's key is readable now.
        errors = errors.filter { $0.key.provider != provider }
    }

    /// Forgets what was read for a provider without touching the user's edits, so the next read sees
    /// the Keychain as it is now. Connect calls this first: the key may have been saved elsewhere (in
    /// Settings, while onboarding is open) after the field first read nothing.
    mutating func forgetSavedKey(for provider: OpenAICompatibleProvider) {
        readProviders.remove(provider)
        saved[provider] = nil
    }

    /// Records an edit. SwiftUI may write a field's unchanged text back on focus; that is not one.
    mutating func type(_ text: String, for owner: OpenAICompatibleAPIKeyOwner) {
        guard text != self.text(for: owner) else { return }
        typed[owner] = text
    }

    /// Drops the edit for `owner`, so the field shows the saved key again.
    mutating func discardEdit(for owner: OpenAICompatibleAPIKeyOwner) {
        typed[owner] = nil
    }

    /// The address was edited. An address that names no server (half-typed or invalid) has no identity
    /// of its own, so what was typed or went wrong beside one must not show up beside the next.
    mutating func discardUnaddressedEdits() {
        typed = typed.filter { $0.key.origin != nil }
        errors = errors.filter { $0.key.origin != nil }
    }

    /// The edit for `owner` was saved or cleared. What was read before is out of date, so the caller
    /// reads the provider's key again.
    mutating func finishEdit(for owner: OpenAICompatibleAPIKeyOwner) {
        typed[owner] = nil
        errors[owner] = nil
        readProviders.remove(owner.provider)
        saved[owner.provider] = nil
    }
}
