import SwiftUI

/// The words the user took back from an automatic fix, each with a button that forgets it.
///
/// Words join this list by being put back while typing, so there is no field to add one: the list is
/// only here to correct a word that was kept by mistake. `SuggestionSettingsModel` stores it.
/// `WritingPaneView` shows this view only when there is something to remove. It keeps showing it with
/// automatic fixes turned off, because the words still count as spelled correctly then.
struct KeptSpellingsList: View {
    @ObservedObject var suggestionSettings: SuggestionSettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(
                "You put these words back after Cotabby fixed them, so it treats them as spelled correctly. "
                    + "Remove one to have it checked again."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            TagFlowLayout(spacing: 10) {
                // Newest first: a word kept by mistake is usually the last one.
                ForEach(suggestionSettings.keptSpellings.reversed(), id: \.self) { word in
                    RemovableTagChip(text: word) {
                        suggestionSettings.removeKeptSpelling(word)
                    }
                }
            }
        }
        .padding(.vertical, 6)
    }
}
