import SwiftUI

/// File overview:
/// Chip-list editor for the token prefixes that temporarily pause autocomplete (such as `@` for
/// Slack mentions, `#` for channels, `/` for commands, or `:` for emoji). Thin wrapper over the
/// shared `TagListEditor` that binds to `SuggestionSettingsModel` and supplies the default
/// quick-add suggestions and reset condition.
///
/// Ownership and data flow:
/// Owned by `GeneralPaneView` as a pure presentation view observing `SuggestionSettingsModel`.
/// Raw user edits flow out through `addSuppressedTriggerPrefix`, `removeSuppressedTriggerPrefix`,
/// and `resetSuppressedTriggerPrefixes`; trimming, deduplication, capping, and persistence stay
/// in `TriggerPrefixSuppressionPolicy` and `SuggestionSettingsStore`.
struct SuppressedTriggerPrefixesEditor: View {
    @ObservedObject var suggestionSettings: SuggestionSettingsModel

    /// When false, the editor omits its own title so an enclosing `Section("Pause After Triggers")`
    /// can supply the heading without duplicating it.
    var showsTitleHeader: Bool = true

    var body: some View {
        let prefixes = suggestionSettings.suppressedTriggerPrefixes
        let existing = Set(prefixes)

        TagListEditor(
            title: "Pause After Triggers",
            showsTitleHeader: showsTitleHeader,
            items: prefixes,
            isAtCap: prefixes.count >= TriggerPrefixSuppressionPolicy.maxPrefixes,
            placeholder: "Add a prefix, e.g. #, /, or :",
            atCapPlaceholder: "Trigger prefix limit reached",
            suggestions: TriggerPrefixSuppressionPolicy.suggestedPrefixes
                .filter { !existing.contains($0) }
                .map { TagListEditor.Suggestion(value: $0, label: $0) },
            footnote: "Cotabby pauses while typing a word that starts with one of these prefixes so "
                + "host menus (such as Slack @mentions) can use Tab, then resumes after a space. "
                + "A prefix can't contain spaces. "
                + "Adding : or / also pauses Cotabby's inline emoji picker or macros.",
            canReset: prefixes != TriggerPrefixSuppressionPolicy.defaultPrefixes,
            commaEndsEntry: false,
            onAdd: { suggestionSettings.addSuppressedTriggerPrefix($0) },
            onRemove: { suggestionSettings.removeSuppressedTriggerPrefix($0) },
            onReset: { suggestionSettings.resetSuppressedTriggerPrefixes() }
        )
    }
}
