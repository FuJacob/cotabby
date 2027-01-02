import Foundation

/// File overview:
/// Pure decision for which pages in the Settings sidebar should render an attention dot.
///
/// Why this lives in `Support/`:
/// Attention is surfaced per page: a sidebar dot signals "look in here," and the page shows what is wrong
/// next to the controls that fix it. Keeping the rule outside the view layer makes it unit-testable
/// without AppKit and keeps the sidebar view free of state-mapping logic.
enum SettingsAttentionEvaluator {
    /// Snapshot of the app state the evaluator inspects. Keeping inputs as a flat value type means
    /// callers can build it from whatever observables they hold without dragging the model graph
    /// into the helper.
    struct Inputs: Equatable {
        let permissionsGranted: Bool
        let selectedEngine: SuggestionEngineKind
        let foundationModelAvailable: Bool
        let llamaRuntimeFailedReason: String?
        let endpointConfigurationError: String?
        let endpointConnectionFailedReason: String?
    }

    /// Returns the pages holding something the user has to fix.
    static func pagesNeedingAttention(_ inputs: Inputs) -> Set<SettingsPage> {
        var pages: Set<SettingsPage> = []

        if !inputs.permissionsGranted {
            pages.insert(.home)
        }

        switch inputs.selectedEngine {
        case .appleIntelligence:
            if !inputs.foundationModelAvailable {
                pages.insert(.engine)
            }
        case .llamaOpenSource:
            if inputs.llamaRuntimeFailedReason != nil {
                pages.insert(.engine)
            }
        case .openAICompatible:
            if inputs.endpointConfigurationError != nil || inputs.endpointConnectionFailedReason != nil {
                pages.insert(.engine)
            }
        }

        return pages
    }
}
