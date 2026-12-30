import Foundation

/// File overview:
/// The pages of the redesigned Settings window, in sidebar order. Each one answers a question a person
/// has ("how should suggestions look?") rather than naming a part of the app.
enum SettingsPage: String, CaseIterable, Identifiable {
    case home
    case suggestions
    case look
    case context
    case engine
    case keys
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return "Home"
        case .suggestions: return "Suggestions"
        case .look: return "Look"
        case .context: return "Context"
        case .engine: return "Engine"
        case .keys: return "Apps & Keys"
        case .about: return "About"
        }
    }

    var systemImage: String {
        switch self {
        case .home: return "house"
        case .suggestions: return "character.cursor.ibeam"
        case .look: return "drop"
        case .context: return "eye"
        case .engine: return "cpu"
        case .keys: return "keyboard"
        case .about: return "info.circle"
        }
    }

    /// The page left open in an earlier session. A name this version does not know opens Home.
    static func restored(from rawValue: String) -> SettingsPage {
        SettingsPage(rawValue: rawValue) ?? .home
    }

    /// Pages holding something the user has to fix, from the rule the current window's sidebar uses.
    static func needingAttention(_ categories: Set<SettingsCategory>) -> Set<SettingsPage> {
        var pages: Set<SettingsPage> = []
        if categories.contains(.permissions) { pages.insert(.home) }
        if categories.contains(.engineAndModel) { pages.insert(.engine) }
        return pages
    }
}
