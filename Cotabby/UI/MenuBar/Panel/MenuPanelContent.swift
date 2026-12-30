import Foundation

/// File overview:
/// Everything the redesigned menu shows, as plain values, and everything it can ask for, as intents.
/// `MenuPanelContainer` fills it in from the live services and `MenuPanelView` draws it, so every state
/// in the design can be drawn in a test without a service.
struct MenuPanelContent {
    struct Choice: Identifiable, Equatable {
        let id: String
        let title: String
        var isAvailable = true
    }

    /// A value picked from a list.
    struct Picker {
        var value: String
        var selectedID: String?
        var choices: [Choice]
        var isEnabled = true
    }

    enum ScreenReading: Equatable {
        case on
        case off
        /// Screen Recording is not granted, so the row offers to allow it instead of a switch.
        case needsPermission
    }

    /// The per-app switch, for the app the user was in before opening the menu.
    struct AppSwitch: Equatable {
        let name: String
        let isOn: Bool
    }

    var appName = "Cotabby"
    var version: String?
    var status: MenuBarStatus
    var engine: Picker
    /// Nil for Apple Intelligence, which has no models to choose from.
    var model: Picker?
    var length: Picker
    var screenReading: ScreenReading
    var readsClipboard: Bool
    var app: AppSwitch?
    var showsPredictionTip = false
    var showsDebugNotice = false
}

enum MenuPanelIntent: Equatable {
    case perform(MenuBarStatus.Action)
    case pause(SuggestionPauseDuration)
    case selectEngine(String)
    case selectModel(String)
    case selectLength(String)
    case setScreenReading(Bool)
    case allowScreenRecording
    case setClipboardReading(Bool)
    case setAppEnabled(Bool)
    case openKeyboardSettings
    case dismissPredictionTip
    case openSettings
    case checkForUpdates
    case reportBug
    case quit
}

/// Where the menu puts a status's button. Kept apart from the view because it is a rule: only a real
/// problem gets the filled button, and nothing is offered twice.
enum MenuActionPlacement: Equatable {
    /// In the header, in place of Pause.
    case header
    /// The filled button under the sentence.
    case primary
    /// Text under the sentence.
    case link
    case hidden

    static func placement(of action: MenuBarStatus.Action, tone: MenuBarStatus.Tone) -> Self {
        switch action {
        case .turnOn, .resume:
            .header
        case .turnOnInApp, .turnOnOnSite:
            // The "Suggest in Slack" switch already does the first. Nothing in the app can change a
            // site rule yet, so a button for the second would lead nowhere.
            .hidden
        default:
            tone == .needsAttention ? .primary : .link
        }
    }
}
