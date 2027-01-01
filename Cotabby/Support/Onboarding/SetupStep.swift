import Foundation

/// File overview:
/// The order of the redesigned first-run setup, separate from the window that draws it so the order can
/// be tested on its own.
///
/// It is stored as a `WelcomeStep`, the shipped setup's numbering, so a user can go from one version to the
/// other halfway through (an update, or the new interface being turned off) and still land in the right place.
nonisolated enum SetupStep: Int, CaseIterable, Comparable, Sendable {
    case hello
    case permissions
    case engine
    /// Choosing a model or connecting an endpoint. Apple Intelligence needs neither, so it skips this.
    case engineDetails
    case tryIt
    case done

    static func < (lhs: SetupStep, rhs: SetupStep) -> Bool { lhs.rawValue < rhs.rawValue }

    static let progressCount = 3

    /// Where this step is in the row of dots. The engine and its details are one step to the user.
    var progressIndex: Int? {
        switch self {
        case .hello, .done: nil
        case .permissions: 1
        case .engine, .engineDetails: 2
        case .tryIt: 3
        }
    }

    func next(engine: SuggestionEngineKind) -> SetupStep? {
        if self == .engine, engine == .appleIntelligence { return .tryIt }
        return SetupStep(rawValue: rawValue + 1)
    }

    func previous(engine: SuggestionEngineKind) -> SetupStep? {
        if self == .tryIt, engine == .appleIntelligence { return .engine }
        return SetupStep(rawValue: rawValue - 1)
    }

    var stored: WelcomeStep {
        switch self {
        case .hello: .welcome
        case .permissions: .permissions
        case .engine, .engineDetails: .template
        case .tryIt: .keybind
        case .done: .done
        }
    }

    /// The step to open on. Nothing after Permissions works without them, so it goes back there if they are
    /// missing, however far the user got before.
    static func resuming(_ stored: WelcomeStep, hasRequiredPermissions: Bool) -> SetupStep {
        let step: SetupStep = switch stored {
        case .welcome: .hello
        case .permissions: .permissions
        // The engine picked before a relaunch is not remembered, so its details cannot be the way back in.
        case .template: .engine
        case .personalize, .keybind: .tryIt
        case .done: .done
        }
        return hasRequiredPermissions ? step : min(step, .permissions)
    }
}
