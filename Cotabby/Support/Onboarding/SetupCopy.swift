import Foundation

/// File overview:
/// The words setup uses for facts the rest of the app describes at more length: why Apple Intelligence is
/// unavailable, and what a model is like. Pure, so each case can be tested without drawing a page.
enum SetupCopy {
    /// `FoundationModelAvailabilityService` keeps its reason only as a sentence, so this looks for the word
    /// that tells them apart. A sentence it does not know still gets a true, if vague, note.
    static func appleIntelligenceNote(_ state: FoundationModelAvailabilityState) -> String {
        guard case .unavailable(let reason) = state else { return "Built into this Mac. Nothing to download" }
        if reason.contains("macOS 26") { return "Needs macOS 26 or later" }
        if reason.contains("not eligible") { return "Doesn't work on this Mac" }
        if reason.contains("turned off") { return "Turned off in System Settings" }
        if reason.contains("preparing") { return "Still getting ready on this Mac" }
        return "Not available right now"
    }

    static func modelNote(
        _ tier: OnboardingTemplate, model: DownloadableRuntimeModel?, availability: OnboardingTemplateAvailability
    ) -> String {
        let summary = switch tier {
        case .quick: "Fast and light"
        case .everyday, .custom: "Balanced for daily writing"
        case .powerful: "Writes best"
        }
        if availability.isDisabled { return "\(summary). Needs more memory than this Mac has" }
        let size = model.map { String(format: ", %.1f GB", $0.approximateSizeInGigabytes) } ?? ""
        return summary + size + (availability.warning == nil ? "" : ". May be slow on this Mac")
    }
}
