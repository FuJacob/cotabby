import SwiftUI

/// File overview:
/// The editor for the notes sent along with every suggestion. What they cost and where they go is said
/// right under the text. The settings model cuts off anything past the limit.
struct ReferenceNotesSheet: View {
    @ObservedObject var settings: SuggestionSettingsModel

    @State private var isConfirmingClear = false

    private let maximum = SuggestionSettingsStore.maximumExtendedContextCharacters

    var body: some View {
        SettingsSheet(
            title: "Reference notes", subtitle: "A glossary, style guide or facts Cotabby should keep in mind."
        ) {
            editor
            HStack {
                Text(ReferenceNotesWording.count(settings.extendedContext.count, of: maximum))
                    .font(DesignFont.caption)
                    .monospacedDigit()
                    .foregroundStyle(isNearLimit ? DesignColor.attentionText : DesignColor.textSecondary)
                Spacer(minLength: DesignSpacing.medium)
                Button("Clear") { isConfirmingClear = true }
                    .buttonStyle(.designQuiet)
                    .disabled(settings.extendedContext.isEmpty)
                    .opacity(settings.extendedContext.isEmpty ? 0.5 : 1)
                    .accessibilityLabel("Clear reference notes")
            }
            .padding(.top, DesignSpacing.tight)
            SettingsSheetNote(text: ReferenceNotesWording.cost(destination: settings.textDestination))
            SettingsSheetNote(
                text: "Used as background, not as instructions. Headings, lists and examples are kept as you write them."
            )
        }
        .confirmationDialog("Clear your reference notes?", isPresented: $isConfirmingClear, titleVisibility: .visible) {
            Button("Clear", role: .destructive) { settings.setExtendedContext("") }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This can't be undone.")
        }
    }

    private var isNearLimit: Bool {
        ReferenceNotesWording.isNearLimit(settings.extendedContext.count, of: maximum)
    }

    private var editor: some View {
        TextEditor(text: settings.binding(\.extendedContext) { $0.setExtendedContext($1) })
            .font(DesignFont.caption.monospaced())
            .foregroundStyle(DesignColor.text)
            .lineSpacing(4)
            // Without this the editor paints its own background over the page's.
            .scrollContentBackground(.hidden)
            .padding(DesignSpacing.small)
            .frame(height: 210)
            .overlay(
                RoundedRectangle(cornerRadius: DesignRadius.control, style: .continuous).strokeBorder(DesignColor.edge)
            )
            .accessibilityLabel("Reference notes")
    }
}
