import SwiftUI

/// File overview:
/// Renders the tiny always-visible menu-bar label. This view stays intentionally separate from
/// the larger menu content so the menu-bar extra can stay minimal even as the panel layout evolves.
///
/// This label lives in its own view because `MenuBarExtra` does not automatically observe
/// plain properties hanging off `AppDelegate`. By observing the coordinator directly here,
/// SwiftUI knows when to redraw the menu bar item as the accepted word count changes.
struct MenuBarStatusLabelView: View {
    @ObservedObject var suggestionCoordinator: SuggestionCoordinator
    @ObservedObject var suggestionSettings: SuggestionSettingsModel

    var body: some View {
        HStack(spacing: 2) {
            Image(suggestionSettings.menuBarGlyph.assetName)
                .renderingMode(.template)
                // Match the asset's 18-point canvas so macOS uses its native 1x/2x strokes.
                .frame(width: 18, height: 18)
                .accessibilityLabel("Cotabby")

            if suggestionSettings.isTemporarilyPaused || !suggestionSettings.isGloballyEnabled {
                Image(systemName: "pause.fill")
                    .font(.system(size: 8, weight: .bold))
                    .accessibilityLabel(inactiveAccessibilityLabel)
            }

            if suggestionSettings.isMenuBarWordCountVisible,
               let label = WordCountFormatter.compactLabel(
                   for: suggestionCoordinator.acceptedWordCount(
                       for: suggestionSettings.menuBarWordCountPeriod,
                       at: countDate
                   )
               ) {
                Text(label)
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
            }
        }
        // Today and This Week roll over at midnight with no word accepted to trigger a redraw.
        // The system posts this notification when the calendar day changes (including after
        // sleep and time-zone changes), so the label re-reads the tally then.
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            currentDate = Date()
        }
    }

    /// Bumped by the day-change notification above. Kept as state only to invalidate the view;
    /// acceptances redraw through the coordinator.
    @State private var currentDate = Date()

    /// The date the period counts are read against: always the real clock. Reading `currentDate`
    /// first registers the day-change dependency, but its value is not used, because it can be
    /// *later* than now after the clock is set back, and the coordinator records new words under
    /// the clock's actual day.
    private var countDate: Date {
        _ = currentDate
        return Date()
    }

    /// VoiceOver needs the persistent global disable state distinguished from a temporary pause.
    /// Global disable takes precedence when both states are present because it remains in effect
    /// after the temporary pause is cleared.
    private var inactiveAccessibilityLabel: String {
        suggestionSettings.isGloballyEnabled ? "Cotabby paused" : "Cotabby disabled"
    }
}
