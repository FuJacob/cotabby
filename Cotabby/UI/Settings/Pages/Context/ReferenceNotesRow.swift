import SwiftUI

/// File overview:
/// The box for the notes sent along with every suggestion. Every keystroke is saved, so there is nothing
/// to lose on closing. The settings model cuts off anything past the limit, which is said beside the name.
struct ReferenceNotesRow: View {
    @ObservedObject var settings: SuggestionSettingsModel
    let destination: ContextDestination

    /// Off while search results cover the page.
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsRow(item: .extendedContext, note: ReferenceNotesWording.destination(destination)) {
                if let limit = ReferenceNotesWording.limit(
                    settings.extendedContext.count, of: SuggestionSettingsStore.maximumExtendedContextCharacters
                ) {
                    Text(limit).monospacedDigit().foregroundStyle(DesignColor.attentionText)
                }
            }
            editor.padding(.bottom, DesignSpacing.small)
        }
    }

    private var editor: some View {
        box
            .font(DesignFont.body)
            .foregroundStyle(DesignColor.text)
            .padding(DesignSpacing.small)
            .frame(height: 96)
            .overlay(alignment: .topLeading) {
                if settings.extendedContext.isEmpty {
                    Text("A glossary, style guide or facts to keep in mind")
                        .font(DesignFont.body)
                        .foregroundStyle(DesignColor.textSecondary)
                        // Where the editor starts its own text: its padding, plus AppKit's 5 points.
                        .padding(.leading, 13)
                        .padding(.top, DesignSpacing.small)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: DesignRadius.control, style: .continuous)
                    .strokeBorder(DesignColor.edge)
                    .allowsHitTesting(false)
            )
            .accessibilityLabel(SettingsItem.extendedContext.row.title)
    }

    /// Plain text while the page is off. SwiftUI leaves a disabled editor on macOS open to typing, so Tab
    /// from the search field would lead into notes nobody can see, which save every letter.
    @ViewBuilder
    private var box: some View {
        if isEnabled {
            TextEditor(text: settings.binding(\.extendedContext) { $0.setExtendedContext($1) })
                // Without this the editor paints its own background over the page's.
                .scrollContentBackground(.hidden)
        } else {
            Text(settings.extendedContext)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}
