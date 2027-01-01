import Foundation

// File overview:
// What the Context page, and Home in short, say about what goes into a suggestion. Plain functions from
// values to words, because a wrong claim here ("stays on this Mac") would be a broken promise and has to
// be tested. What really goes in is decided by `SuggestionRequestFactory` and the prompt renderers.

/// What a suggestion is made from. The text being typed always goes in, so it is not a choice here.
struct ContextSources: Equatable {
    /// What is said about where the user is typing.
    enum Place: Equatable {
        case nothing
        /// Apple Intelligence gets this even with the switch off (`FoundationModelPromptRenderer.prompt`).
        case appName
        /// The names of the app, window, website and field (`SurfaceContextComposer`).
        case names
    }

    var screen = false
    var clipboard = false
    var place = Place.nothing
    var name = false
    var notes = false
    var typingHistory = false
    /// Named only for an endpoint. Everyone has at least one, and on this Mac it says nothing worth reading.
    var languages = false

    /// One sentence: everything that goes in, and where it goes.
    func sentence(_ destination: ContextDestination) -> [SettingsSentencePart] {
        switch destination {
        case .thisMac:
            var kept = self
            kept.languages = false
            return kept.subject + [.plain(kept.isOne ? " stays on this Mac." : " stay on this Mac.")]
        case .endpoint(let host):
            return subject + [.plain(isOne ? " is sent to " : " are sent to "), .strong(host), .plain(".")]
        case .endpointLater(let host):
            // An endpoint never gets these two, and "until" would say that it will.
            var sent = self
            sent.typingHistory = false
            if sent.place == .appName { sent.place = .nothing }
            let stay = sent.isOne ? " stays" : " stay"
            let kept = (place == .appName ? ["The app's name"] : [])
                + (typingHistory ? [place == .appName ? "your typing history" : "Your typing history"] : [])
            return sent.subject + [
                .plain(stay + " on this Mac until your battery settings switch to "), .strong(host), .plain(".")
            ] + (kept.isEmpty ? [] : [.plain(" ")] + Self.list(kept) + [.plain(kept.count == 1 ? " always stays." : " always stay.")])
        case .notConnected:
            return [.plain("Nothing is sent to your endpoint until you connect.")]
        }
    }

    /// The same in a few words, for Home. The screen and the clipboard are always named. Anything else is
    /// named only when it is alone, because the Context page lists everything.
    var summary: String {
        var sources = self
        sources.languages = false
        let names = sources.names
        var named = ["what you type"]
        if screen { named.append(Self.screenName) }
        if clipboard { named.append(Self.clipboardName) }
        let others = names.count - named.count
        if others > 0 { named = names.count == 2 ? names : named + ["more"] }
        return Self.list(named).map(\.text).joined()
    }

    /// The end of the example in the gray box, which changes with what Cotabby may read.
    var exampleSuggestion: String {
        (screen ? "send the Q3 budget" : "get back to you") + (clipboard ? " by Friday at noon" : " soon")
    }

    // MARK: - The list

    private static let screenName = "text on your screen"
    private static let clipboardName = "what you copied"

    private var names: [String] {
        var names = ["what you type"]
        if screen { names.append(Self.screenName) }
        if clipboard { names.append(Self.clipboardName) }
        switch place {
        case .nothing: break
        case .appName: names.append("the app's name")
        case .names: names.append("where you're typing")
        }
        if name { names.append("your name") }
        if languages { names.append("your languages") }
        if notes { names.append("your notes") }
        if typingHistory { names.append("your typing history") }
        return names
    }

    private var isOne: Bool { names.count == 1 }

    /// The list as the start of a sentence.
    private var subject: [SettingsSentencePart] {
        Self.list(["What you type"] + names.dropFirst())
    }

    private static func list(_ names: [String]) -> [SettingsSentencePart] {
        var parts: [SettingsSentencePart] = []
        for (index, name) in names.enumerated() {
            if index > 0 { parts.append(.plain(index == names.count - 1 ? " and " : ", ")) }
            parts.append(.strong(name))
        }
        return parts
    }
}

extension ContextSources {
    @MainActor
    init(settings: SuggestionSettingsModel, history: TypingHistoryStore, canReadScreen: Bool) {
        let isApple = settings.selectedEngine == .appleIntelligence
        self.init(
            screen: canReadScreen && !settings.isFastModeEnabled,
            clipboard: settings.isClipboardContextEnabled,
            place: settings.isSurfaceContextEnabled ? .names : (isApple ? .appName : .nothing),
            name: !settings.userName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            notes: !settings.extendedContext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            // Never used with an endpoint, even one on this Mac.
            typingHistory: history.isRead && settings.selectedEngine != .openAICompatible,
            languages: LanguageCatalog.promptInstruction(for: settings.responseLanguages) != nil
        )
    }
}

/// Where the text in a suggestion goes.
enum ContextDestination: Equatable {
    case thisMac
    case endpoint(String)
    /// On this Mac for now. A battery setting will switch to the endpoint.
    case endpointLater(String)
    /// Endpoint is chosen, but its server was never approved with Connect.
    case notConnected
}

extension ContextDestination {
    /// Taken from the Engine page's sentence, so the two pages cannot disagree about it.
    @MainActor
    init(services: SettingsServices) {
        let engine = EngineSentence(services: services)
        if engine.engine == .openAICompatible, !engine.isEndpointApproved {
            self = .notConnected
        } else if let host = engine.destination {
            self = .endpoint(host)
        } else if let host = engine.laterDestination {
            self = .endpointLater(host)
        } else {
            self = .thisMac
        }
    }
}

enum ReferenceNotesWording {
    /// Said before anything is typed, because every letter is saved and goes out with the next suggestion.
    static func destination(_ destination: ContextDestination) -> String? {
        switch destination {
        case .thisMac: return nil
        case .endpoint(let host): return "Sent to \(host) with every suggestion"
        case .endpointLater(let host): return "Sent to \(host) once your battery settings switch to it"
        case .notConnected: return "Sent to your endpoint once you connect"
        }
    }

    /// Said only within a tenth of the limit, so a long paste is not cut off unnoticed.
    static func limit(_ current: Int, of maximum: Int) -> String? {
        guard current >= maximum * 9 / 10 else { return nil }
        let count = "\(current.formatted()) of \(maximum.formatted()) characters"
        return current >= maximum ? count + ". Anything more is cut off" : count
    }
}

enum TypingHistoryWording {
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
