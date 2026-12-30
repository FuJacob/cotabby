import Foundation

// File overview:
// What Apps & Keys says about the current keys, as plain functions so every combination can be tested.

enum KeysWording {
    /// - Parameters:
    ///   - accept: the accept key's label, nil without one.
    ///   - acceptAll: the label of the key for the whole suggestion, nil without one.
    ///   - isDoubleTap: the whole suggestion takes two quick presses of `accept`.
    static func sentence(
        accept: String?, takes granularity: AcceptanceGranularity, acceptAll: String?, isDoubleTap: Bool
    ) -> [SettingsSentencePart] {
        let amount = granularity == .phrase ? "a phrase" : "one word"
        var parts: [SettingsSentencePart] = []
        if accept == nil, acceptAll == nil { return [.plain("No key accepts suggestions.")] }
        if let accept {
            parts += [.strong(accept), .plain(" takes \(amount). ")]
        } else {
            parts.append(.plain("No key takes \(amount). "))
        }
        if isDoubleTap, let accept {
            parts += [.strong("\(accept) twice"), .plain(" takes all of it.")]
        } else if let acceptAll {
            parts += [.strong(acceptAll), .plain(" takes all of it.")]
        } else {
            parts.append(.plain("No key takes all of it."))
        }
        return parts
    }

    /// The example in the gray box: what one press takes, and what is left.
    static func example(_ granularity: AcceptanceGranularity) -> (taken: String, rest: String) {
        if granularity == .phrase { return (taken: "have the draft ready by Friday.", rest: "Sound good?") }
        return (taken: "have", rest: "the draft ready by Friday. Sound good?")
    }

    /// Why "Tab still moves between form fields" may do nothing right now.
    static func formFieldsNote(acceptIsTab: Bool, isDoubleTap: Bool) -> String? {
        if !acceptIsTab { return "Only matters while Tab is your accept key" }
        if isDoubleTap { return "Not while Tab twice accepts all of it, except in apps with their own key for that" }
        return nil
    }

    static func ghosttyNote(isOn: Bool, canReadScreen: Bool) -> String? {
        guard isOn, let note = SettingsItem.suggestInGhostty.row.note else { return nil }
        if !canReadScreen { return note + ". Needs Screen Recording, which is off" }
        return note + ". If you use a Ghostty theme, set cursor-color in its config file"
    }

    /// What removing an app from the list leads to. Terminals have their own rules, which the list does not
    /// change: most never get suggestions, and Ghostty waits for its own switch because it takes pictures.
    static func removalNote(
        bundleIdentifier: String, suggestsInGhostty: Bool, canReadScreen: Bool
    ) -> String {
        if TerminalAppDetector.isTerminal(bundleIdentifier: bundleIdentifier) {
            return "Cotabby doesn't suggest in this terminal."
        }
        if bundleIdentifier == TerminalAppDetector.ghosttyBundleIdentifier {
            if !suggestsInGhostty { return "Cotabby won't suggest there until you turn on Suggest in Ghostty." }
            if !canReadScreen { return "Cotabby won't suggest there until you allow Screen Recording." }
        }
        return "Cotabby will suggest there and use your normal keys."
    }

    /// The settings model names a conflicting key by its old name. This is the name on the row.
    static func rowName(forConflict name: String) -> String {
        guard let action = ShortcutAction.allCases.first(where: { $0.displayName == name }) else { return name }
        return "\"\(action.settingsItem.row.title)\""
    }
}

extension ShortcutAction {
    var settingsItem: SettingsItem {
        switch self {
        case .acceptWord: return .acceptWord
        case .acceptEntireSuggestion: return .acceptEntireSuggestion
        case .toggleTabby: return .toggleTabby
        }
    }
}
