import Foundation

// File overview:
// Centralizes Cotabby's permission metadata in one place: titles, subtitles, required/optional
// rules, and Settings URLs. Views and services read permission semantics from here, while the
// actual permission checks stay in `PermissionManager`.

/// Describes one macOS privacy permission Cotabby can request.
///
/// This type deliberately owns metadata only. It does not know whether a permission is granted;
/// that runtime state belongs to `PermissionManager`.
///
/// `nonisolated` because the target isolates types to the main actor by default, and the pure
/// guidance rules in `Support/` read this metadata without needing an actor.
nonisolated enum CotabbyPermissionKind: String, CaseIterable, Identifiable, Sendable {
    case accessibility = "Privacy_Accessibility"
    case screenRecording = "Privacy_ScreenCapture"

    var id: Self { self }

    /// The name System Settings shows for this permission on the Mac Cotabby is running on.
    var title: String {
        title(in: .current)
    }

    func title(in pane: AccessibilitySettingsPane) -> String {
        switch self {
        case .accessibility:
            pane.title
        case .screenRecording:
            "Screen Recording"
        }
    }

    /// Title for the compact permission rows (menu-bar panel, Settings list), with an "(Optional)"
    /// qualifier appended for enhancement permissions. Those rows reuse the required rows' styling so
    /// the permission reads as a real, grantable permission rather than a separate feature toggle, and
    /// this suffix is the only thing that marks it optional there. Card surfaces (onboarding, the
    /// reminder window) carry their own "Optional" capsule instead, so they keep using `title`.
    var compactRowTitle: String {
        isOptionalEnhancement ? "\(title) (Optional)" : title
    }

    var systemImageName: String {
        switch self {
        case .accessibility:
            "accessibility"
        case .screenRecording:
            "rectangle.dashed.badge.record"
        }
    }

    var onboardingSubtitle: String {
        switch self {
        case .accessibility:
            "Read text fields, detect typing, and accept with Tab."
        case .screenRecording:
            "Optional: capture screen context for richer suggestions."
        }
    }

    /// Whether core autocomplete cannot function without this permission. Screen Recording is
    /// excluded: it only enriches suggestions with screenshot-based visual context, and its absence
    /// simply forces the text-only Fast Mode path rather than disabling autocomplete (see
    /// `SuggestionAvailabilityEvaluator.shouldCaptureVisualContext`).
    var isRequiredForAutocomplete: Bool {
        switch self {
        case .accessibility:
            true
        case .screenRecording:
            false
        }
    }

    /// Whether first-run onboarding surfaces this permission as a skippable enhancement instead of a
    /// required step. Currently only Screen Recording, which unlocks visual context but never blocks
    /// autocomplete, so it is shown as optional rather than dropped from onboarding entirely.
    ///
    /// Intentionally independent of `isRequiredForAutocomplete`, not derived from it. The two
    /// booleans encode three onboarding states: required, optional, or hidden. A future permission
    /// that is neither required nor an onboarding enhancement (a purely background capability) should
    /// return `false` from both so it stays out of onboarding entirely; do not assume one is the
    /// negation of the other.
    var isOptionalEnhancement: Bool {
        switch self {
        case .accessibility:
            false
        case .screenRecording:
            true
        }
    }

    /// Uses the same deep-link family Cotabby already shipped with.
    ///
    /// Keeping the existing URL shape is a pragmatic compatibility choice: these links are already
    /// known to work in this app, so the refactor can focus on the new guided experience rather
    /// than changing URL behavior at the same time.
    ///
    /// `Privacy_Accessibility` also stays correct where the pane was renamed: several other projects
    /// checked on macOS 27.3 (26C62) that it opens System & App Protection Override. Apple does not
    /// document these links, and one project reported that a 27.3 beta stopped at Privacy & Security, so
    /// the helper's steps name the list instead of assuming it is open.
    var settingsURL: URL {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(rawValue)") else {
            preconditionFailure("Invalid System Settings URL for permission \(rawValue)")
        }
        return url
    }
}
