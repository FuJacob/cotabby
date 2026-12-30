import Foundation

// File overview:
// What the Context page says about the current settings. Plain functions from values to words, because
// a wrong claim here ("stays on this Mac") would be a broken promise and has to be tested.

/// What suggestions are based on besides the text being typed.
struct ContextSources: Equatable {
    var screen = false
    var clipboard = false
    var appName = false
    var typingHistory = false

    /// One sentence on what is read, then where it goes. `destination` is `textDestination`: nil while
    /// everything stays on this Mac.
    func sentence(destination: String?) -> [SettingsSentencePart] {
        guard let destination else { return reads + [.plain(" Stays on this Mac.")] }
        return reads + [.plain(" Sent to "), .strong(destination), .plain(".")]
    }

    private var reads: [SettingsSentencePart] {
        let names = [
            screen ? "your screen" : nil,
            clipboard ? "what you copied" : nil,
            appName ? "the app and window name" : nil,
            typingHistory ? "your typing history" : nil
        ].compactMap { $0 }
        guard !names.isEmpty else { return [.plain("Only reads the text you're typing.")] }
        var parts: [SettingsSentencePart] = [.plain("Reads ")]
        for (index, name) in names.enumerated() {
            if index > 0 { parts.append(.plain(index == names.count - 1 ? " and " : ", ")) }
            parts.append(.strong(name))
        }
        return parts + [.plain(".")]
    }

    /// The end of the example in the gray box, which changes with what Cotabby may read.
    var exampleSuggestion: String {
        (screen ? "send the Q3 budget" : "get back to you") + (clipboard ? " by Friday at noon" : " soon")
    }
}

extension ContextSources {
    init(settings: SuggestionSettingsModel, canReadScreen: Bool, history: TypingHistoryPreferences) {
        self.init(
            screen: canReadScreen && !settings.isFastModeEnabled,
            clipboard: settings.isClipboardContextEnabled,
            appName: settings.isSurfaceContextEnabled,
            // Never used with an endpoint, even one on this Mac.
            typingHistory: history.isUsingHistory && settings.selectedEngine != .openAICompatible
        )
    }
}

enum ReferenceNotesWording {
    static func count(_ current: Int, of maximum: Int) -> String {
        let count = "\(current.formatted()) of \(maximum.formatted()) characters"
        if current >= maximum { return count + ". Anything more is cut off" }
        return isNearLimit(current, of: maximum) ? count + ". Almost full" : count
    }

    /// Within a tenth of the limit, so a long paste is not cut off unnoticed.
    static func isNearLimit(_ current: Int, of maximum: Int) -> Bool {
        current >= Int(Double(maximum) * 0.9)
    }

    static func cost(destination: String?) -> String {
        "Sent to the model with every suggestion, so shorter is faster. "
            + (destination.map { "Your notes go to \($0) too." } ?? "Your notes stay on this Mac.")
    }
}

enum TypingHistoryWording {
    struct Summary: Equatable {
        let text: String
        var needsAttention = false
    }

    /// The state shown on the Context page, beside the button that opens the details.
    static func summary(status: TypingHistoryStore.Status, preferences: TypingHistoryPreferences) -> Summary {
        switch status {
        case .loading: return Summary(text: "Opening…")
        case .unavailable: return Summary(text: "Can't be opened", needsAttention: true)
        case .ready: break
        }
        switch (preferences.isUsingHistory, preferences.isRecording) {
        case (true, true): return Summary(text: "On")
        case (true, false): return Summary(text: "On, not recording")
        case (false, true): return Summary(text: "Only recording")
        case (false, false): return Summary(text: "Off")
        }
    }

    static func entries(status: TypingHistoryStore.Status, count: Int) -> String {
        switch status {
        case .loading: return "Opening typing history…"
        case .unavailable: return "Saved history can't be read"
        case .ready:
            if count == 0 { return "No saved entries" }
            return count == 1 ? "1 saved entry" : "\(count.formatted()) saved entries"
        }
    }

    /// A deletion that failed matters more than an archive that cannot be read.
    static func problem(status: TypingHistoryStore.Status, deletionError: String?) -> String? {
        if let deletionError { return deletionError }
        if case .unavailable(let message) = status { return message }
        return nil
    }

    static func importNote(_ state: TypingHistoryStore.ImportState) -> String {
        switch state {
        case .idle: return "Choose user_inputs.json from your Cotypist export"
        case .importing: return "Importing…"
        case .finished(let message): return message
        }
    }

    static func deleteButton(count: Int) -> String {
        switch count {
        case 0: return "Delete typing history"
        case 1: return "Delete 1 entry"
        default: return "Delete all \(count.formatted()) entries"
        }
    }
}
