import SwiftUI

/// The things that can be typed to insert something else: emoji after a colon, and dates, sums and units
/// after a slash. The rows about emoji only show while emoji are on, because they do nothing otherwise.
struct TypeToInsertGroup: View {
    @ObservedObject var settings: SuggestionSettingsModel
    let clearEmojiHistory: () -> Void
    let open: (SuggestionsSheet) -> Void

    @State private var isConfirmingClear = false
    /// The history itself is not shown anywhere, so the button has to say that something happened.
    @State private var hasCleared = false

    var body: some View {
        SettingsGroup(title: "Type to insert") {
            SettingsSwitchRow(
                item: .emojiPicker, isOn: settings.binding(\.isEmojiPickerEnabled) { $0.setEmojiPickerEnabled($1) }
            )
            if settings.isEmojiPickerEnabled { emojiRows }
            SettingsSwitchRow(
                item: .inlineMacros, isOn: settings.binding(\.isMacroExpansionEnabled) { $0.setMacroExpansionEnabled($1) }
            )
            if settings.isMacroExpansionEnabled {
                PageDetailRow(title: "Everything you can type") {
                    Button("See all") { open(.typedCommands) }
                        .buttonStyle(.designQuiet)
                        .accessibilityLabel("See everything you can type")
                }
            }
        }
        .confirmationDialog("Clear recently used emoji?", isPresented: $isConfirmingClear, titleVisibility: .visible) {
            Button("Clear", role: .destructive) {
                clearEmojiHistory()
                hasCleared = true
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Cotabby forgets which emoji you use most. This can't be undone.")
        }
    }

    @ViewBuilder
    private var emojiRows: some View {
        SettingsRow(item: .emojiSkinTone, isNested: true) {
            choiceMenu(
                .emojiSkinTone, choices: EmojiSkinTone.allCases, name: \.displayName, sample: \.sampleGlyph,
                selection: settings.binding(\.preferredEmojiSkinTone) { $0.setPreferredEmojiSkinTone($1) }
            )
        }
        SettingsRow(item: .emojiPeopleStyle, isNested: true) {
            choiceMenu(
                .emojiPeopleStyle, choices: EmojiGender.allCases, name: \.displayName, sample: \.sampleGlyph,
                selection: settings.binding(\.preferredEmojiGender) { $0.setPreferredEmojiGender($1) }
            )
        }
        SettingsRow(item: .emojiHistory, isNested: true) {
            Button(hasCleared ? "Cleared" : "Clear…") { isConfirmingClear = true }
                .buttonStyle(.designQuiet)
                .disabled(hasCleared)
                .accessibilityLabel(hasCleared ? "Recently used emoji cleared" : "Clear recently used emoji")
        }
    }

    private func choiceMenu<Choice: Hashable>(
        _ item: SettingsItem, choices: [Choice], name: KeyPath<Choice, String>, sample: KeyPath<Choice, String>,
        selection: Binding<Choice>
    ) -> some View {
        DesignDropdown(accessibilityName: item.row.title, value: selection.wrappedValue[keyPath: name]) {
            // An inline picker inside a menu is what gives the selected item its checkmark.
            Picker(item.row.title, selection: selection) {
                ForEach(choices, id: \.self) { choice in
                    Text("\(choice[keyPath: sample])  \(choice[keyPath: name])").tag(choice)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        .fixedSize()
    }
}
