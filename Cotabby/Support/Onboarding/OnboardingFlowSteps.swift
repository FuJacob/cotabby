import Foundation

/// File overview:
/// How far someone got in setup, as it is stored between launches (see `OnboardingProgress`). `SetupStep`
/// maps its own steps to these and back.
///
/// The names and raw values come from the setup before this one, and an unfinished one has to open in the
/// right place after an update. So reordering or inserting cases is a breaking change for stored progress:
/// if the numbering changes, `OnboardingProgress.furthestStepKey` must move to a fresh UserDefaults key
/// rather than reinterpret old indices.
enum WelcomeStep: Int, CaseIterable, Comparable, Sendable {
    case welcome
    case permissions
    case template
    case personalize
    case keybind
    case done

    static func < (lhs: WelcomeStep, rhs: WelcomeStep) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}
