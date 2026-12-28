import Foundation

/// File overview:
/// What the user picked in the endpoint pane's Model and API format controls while the pane shows a
/// server Cotabby is not using yet, and what Connect should do with it.
///
/// Why this exists: the pane lets users look at another provider without switching to it, but the
/// saved model and format belong to the server in use. Writing a pick straight to settings would send
/// that server a model it does not have. So a pick is saved at once only when the pane shows the
/// server in use; otherwise it waits here until Connect commits it with the address and the key.

/// The model and format Connect should commit, each nil when the user left the decision to Cotabby.
/// Built per Connect and handed to `OpenAICompatibleEndpointConnector`; nothing owns it.
nonisolated struct OpenAICompatibleConnectChoice: Equatable, Sendable {
    /// The user's own pick. It is kept even when the server does not list it, because some servers
    /// list only part of what they serve; the test request then says whether it works.
    var modelName: String?
    var apiMode: OpenAICompatibleAPIMode?

    static let automatic = OpenAICompatibleConnectChoice()
}

/// Owned by the Engine & Model pane as view state, beside its address and key drafts, and discarded
/// with the pane. The mutating functions return the value to save now, or nil when it waits.
nonisolated struct OpenAICompatibleModelDrafts: Equatable {
    private var modelName: String?
    private var apiMode: OpenAICompatibleAPIMode?
    /// The model on screen is the user's own pick, not a name left over from another server.
    private var hasChosenModel = false
    /// Keeps the free-text field open once the user types in it. Deriving that from the text alone
    /// closed the field the moment it was emptied to type a replacement.
    private(set) var entersModelManually = false

    mutating func pickModel(_ name: String, isDrafting: Bool) -> String? {
        entersModelManually = false
        return choose(name, isDrafting: isDrafting)
    }

    mutating func typeModel(_ name: String, isDrafting: Bool) -> String? {
        entersModelManually = true
        return choose(name, isDrafting: isDrafting)
    }

    mutating func openManualEntry() {
        entersModelManually = true
    }

    private mutating func choose(_ name: String, isDrafting: Bool) -> String? {
        hasChosenModel = true
        modelName = isDrafting ? name : nil
        return isDrafting ? nil : name
    }

    mutating func pickAPIMode(_ mode: OpenAICompatibleAPIMode, isDrafting: Bool) -> OpenAICompatibleAPIMode? {
        apiMode = isDrafting ? mode : nil
        return isDrafting ? nil : mode
    }

    /// The model the pane shows. The saved one means nothing to another provider, so a drafted
    /// provider starts with none; the same provider at a new address keeps it.
    func shownModel(saved: String, isSavedProvider: Bool) -> String {
        modelName ?? (isSavedProvider ? saved : "")
    }

    /// The format the pane shows, which is also the one Connect will use.
    func shownAPIMode(automatic: OpenAICompatibleAPIMode) -> OpenAICompatibleAPIMode {
        apiMode ?? automatic
    }

    /// What Connect commits. On the server in use, a model that was picked here or already connected
    /// is the user's, so testing again must not swap it for a listed one. After a failed first Connect
    /// it may be left over from the previous server, and Cotabby chooses.
    func choice(savedModel: String, isDrafting: Bool, isConnected: Bool) -> OpenAICompatibleConnectChoice {
        let model = isDrafting ? modelName : (hasChosenModel || isConnected ? savedModel : nil)
        let trimmed = model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return OpenAICompatibleConnectChoice(modelName: trimmed.isEmpty ? nil : trimmed, apiMode: apiMode)
    }

    /// Connect saved the picks; the saved values now answer for them.
    mutating func finishConnect() {
        modelName = nil
        apiMode = nil
    }
}
