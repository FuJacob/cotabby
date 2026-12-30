import Foundation

/// File overview:
/// Scores nearby AX candidates and decides which one, if any, is the best editable target
/// for Cotabby. This keeps heuristic choice separate from raw AX crawling in `FocusSnapshotResolver`.
///
/// One nearby AX node scored by whether it exposes the capabilities Cotabby needs.
struct FocusCapabilityCandidate: Equatable {
    let editableHintScore: Int
    let hasStrongEditabilitySignal: Bool
    let isKnownReadOnlyRole: Bool
    let hasTextValue: Bool
    let hasSelectionRange: Bool
    let hasCaretBounds: Bool

    /// An element with no sign of being editable (`NearbyFieldSearch.verdict`). Its text, selection and
    /// caret are never read, so it misses every capability.
    static let notAField = FocusCapabilityCandidate(
        editableHintScore: 0,
        hasStrongEditabilitySignal: false,
        isKnownReadOnlyRole: false,
        hasTextValue: false,
        hasSelectionRange: false,
        hasCaretBounds: false
    )
}

/// The derived score and missing-capability breakdown for one candidate element.
struct FocusCapabilityCandidateEvaluation: Equatable {
    let missingCapabilities: [FocusCapabilityRequirement]
    let score: Int

    var hasFullCapabilities: Bool {
        missingCapabilities.isEmpty
    }
}

/// We rank candidates by capability first and role hints second.
/// This is more robust than assuming the focused node will always be a text field.
enum FocusCapabilityResolver {
    /// Computes the capability gaps and heuristic score for a single candidate element.
    static func evaluate(_ candidate: FocusCapabilityCandidate) -> FocusCapabilityCandidateEvaluation {
        let missingCapabilities = FocusCapabilityRequirement.allCases.filter { requirement in
            switch requirement {
            case .textValue:
                return !candidate.hasTextValue
            case .selectionRange:
                return !candidate.hasSelectionRange
            case .caretBounds:
                return !candidate.hasCaretBounds
            case .editableTarget:
                return candidate.isKnownReadOnlyRole || !candidate.hasStrongEditabilitySignal
            }
        }

        let availableCapabilityCount = FocusCapabilityRequirement.allCases.count - missingCapabilities.count
        let score = (availableCapabilityCount * 100) + candidate.editableHintScore

        return FocusCapabilityCandidateEvaluation(
            missingCapabilities: missingCapabilities,
            score: score
        )
    }

    /// The explanation shown when no nearby candidate exposes every required capability:
    /// the first gap of the closest candidate, or a generic reason when nothing was a candidate.
    static func unsupportedReason(bestPartial: FocusCapabilityCandidateEvaluation?) -> String {
        bestPartial?.missingCapabilities.first?.unsupportedReason
            ?? "No nearby text target exposed the required Accessibility capabilities."
    }
}
