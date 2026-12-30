import Foundation

/// File overview:
/// The values behind the menu bar's status line, which answers one question: is Cotabby working,
/// and if not, why? `MenuBarStatusInput` is what the app knows, `MenuBarStatus` is what the line
/// says, and `MenuBarStatusResolver` (in `Support/`) turns the first into the second.
///
/// They live apart from the view so the wording and the priority can be tested without SwiftUI, and
/// apart from `SuggestionAvailabilityEvaluator` because that gate decides whether one keystroke may
/// generate. It knows nothing about engine health, and its reasons are diagnostic sentences.

/// One status, ready to draw. A short-lived value: the menu asks for a new one whenever its inputs
/// change and nothing stores it. The copy is part of the value so tests can pin it.
///
/// `nonisolated` opts out of the app target's default `@MainActor` isolation; this is plain data.
nonisolated struct MenuBarStatus: Equatable, Sendable {
    /// How the line should feel. The view maps these to a blue, gray, or amber cursor.
    enum Tone: Equatable, Sendable {
        case working
        /// Not suggesting, for a reason the user chose or that passes by itself.
        case resting
        /// Not suggesting until the user fixes something.
        case needsAttention
    }

    /// What a button should do, as an intent rather than a closure, so the value stays comparable
    /// and the view decides which service performs it.
    enum Action: Equatable, Sendable {
        case turnOn
        case resume
        case allowAccessibility
        case fixAccessibility
        case chooseEngine
        case getModel
        case retryModel
        case retryEndpoint
        case setUpEndpoint
        case openEndpointSettings
        case openBatterySettings
        case turnOnInApp
        case turnOnOnSite
        case turnOnInIntegratedTerminals

        var title: String {
            switch self {
            case .turnOn, .turnOnInApp, .turnOnOnSite, .turnOnInIntegratedTerminals: return "Turn On"
            case .resume: return "Resume"
            case .allowAccessibility: return "Allow Access"
            case .fixAccessibility: return "Fix Access"
            case .chooseEngine: return "Choose Engine"
            case .getModel: return "Get a Model"
            case .retryModel, .retryEndpoint: return "Try Again"
            case .setUpEndpoint: return "Set Up Endpoint"
            case .openEndpointSettings: return "Endpoint Settings"
            case .openBatterySettings: return "Battery Settings"
            }
        }
    }

    let tone: Tone
    /// The words before the cursor.
    let lead: String
    /// The words after the cursor, drawn like ghost text. Lead and completion read as one sentence.
    var completion: String?
    /// A further sentence, usually the failing engine's own message.
    var detail: String?
    var primaryAction: Action?
    var secondaryAction: Action?
}

/// Everything the status depends on, as plain values the wiring reads from the app's services.
///
/// The fields describing the app and field in use must come from the last one the user typed in, not
/// from the live focus snapshot: opening the menu moves focus to Cotabby itself.
nonisolated struct MenuBarStatusInput: Sendable {
    enum AccessibilityAccess: Equatable, Sendable {
        case granted
        case missing
        /// macOS 27.3 can grant access to some apps only, which is not enough for Cotabby.
        case limitedToSomeApps
    }

    /// The endpoint engine's condition. Failures carry the message to show. The cases follow what the
    /// user can do about them, so a server that answered is never described as unreachable.
    enum Endpoint: Equatable, Sendable {
        /// Working, or not known to be failing.
        case available
        /// No approved server with a chosen model. Trying again cannot help, unlike the failures below.
        case notSetUp(String)
        case connecting
        case unreachable(String)
        /// The server answered, but with a problem of its own, such as a rate limit or a crash.
        case returnedError(String)
        /// The server answered and refused the request, such as for a revoked key.
        case refused(String)
        /// The server accepted the request but the model wrote nothing visible.
        case returnedNoText(String)
        /// The saved API key could not be read, so the server was never asked.
        case keyUnreadable(String)
        /// Cotabby stopped sending requests after the same refusal repeated.
        case pausedAfterRefusals(String)
    }

    /// What the field in use means for the user. `FocusCapability` only says "blocked" or
    /// "unsupported" with a sentence, so the wiring derives this:
    /// - `password`: `FocusSnapshot.context?.isSecure == true`. No string matching needed.
    /// - `unsupported`: a field Cotabby leaves alone (the `blockedReason` constants of
    ///   `CredentialFieldDetector`, `MailHeaderFieldDetector` and `SearchFieldDetector`) or cannot
    ///   read (`.unsupported` while a text field has focus).
    /// - `available`: everything else, including two states the evaluator does block. Selected text
    ///   clears on the next keystroke, and with no field focused there is no field to complain about.
    enum Field: Equatable, Sendable {
        case available
        case password
        case unsupported
    }

    var isGloballyEnabled: Bool
    var pauseState: SuggestionPauseState?

    var accessibility: AccessibilityAccess
    /// What System Settings calls the Accessibility pane. An input because newer macOS renames it
    /// (`AccessibilitySettingsPane`).
    var accessibilityPaneName: String

    /// Only this engine's state below is considered; the others may be broken without mattering.
    var selectedEngine: SuggestionEngineKind
    var appleIntelligence: FoundationModelAvailabilityState
    var hasInstalledModel: Bool
    /// The selected Open Source model's display name, if one is selected.
    var modelName: String?
    var modelState: RuntimeBootstrapState
    var endpoint: Endpoint

    /// Low Power Mode is on and the user lets it pause Cotabby. Both, as in the evaluator.
    var isPausedForLowPowerMode: Bool

    /// The app's name when Cotabby is turned off there, otherwise nil.
    var disabledAppName: String?
    /// The site's host when Cotabby is turned off there, otherwise nil.
    var disabledSiteHost: String?
    var isTerminalApp: Bool
    /// The field is an editor's built-in terminal and the user has not allowed suggestions in those.
    var isDisabledIntegratedTerminal: Bool
    var field: Field
}
