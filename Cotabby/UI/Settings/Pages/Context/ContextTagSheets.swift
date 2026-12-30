import SwiftUI

// File overview:
// The Languages and Writing rules screens, and the Suggestions page's list of what pauses suggestions.
// Each is a short list of words to add to and remove from, so one view draws them and small ones supply
// the words and the settings calls. Trimming, duplicates and the limit are the settings model's job.

struct LanguagesSheet: View {
    @ObservedObject var settings: SuggestionSettingsModel

    var body: some View {
        let languages = settings.responseLanguages
        ContextTagSheet(
            title: "Languages",
            prompt: "Add a language",
            items: languages,
            limit: LanguageCatalog.maxLanguages,
            // With none left, the model would not know what to write in.
            canRemove: languages.count > 1,
            ideasTitle: "Suggested",
            ideas: LanguageCatalog.commonLanguages.map { ContextTagIdea(value: $0.name, label: $0.nativeLabel) },
            note: "Not every model knows every language. Keep at least one.",
            reset: languages == LanguageCatalog.defaultLanguages ? nil : ContextTagSheet.Reset(
                name: "Back to English only", button: "Reset", question: "Go back to English only?",
                action: settings.resetLanguages
            ),
            add: settings.addLanguage,
            remove: settings.removeLanguage
        )
    }
}

/// Reached only while `CustomRulesCatalog.isUserFacingEnabled`.
struct WritingRulesSheet: View {
    @ObservedObject var settings: SuggestionSettingsModel

    var body: some View {
        ContextTagSheet(
            title: "Writing rules",
            subtitle: "Short notes about how you write.",
            prompt: "Add a rule, like \"Use British spelling\"",
            items: settings.customRules,
            limit: CustomRulesCatalog.maxRules,
            canRemove: true,
            ideasTitle: "Ideas",
            ideas: CustomRulesCatalog.suggestedPalette.map { ContextTagIdea(value: $0, label: $0) },
            reset: settings.customRules.isEmpty ? nil : ContextTagSheet.Reset(
                name: "Remove every rule", button: "Clear", question: "Remove every rule?", action: settings.resetRules
            ),
            add: settings.addRule,
            remove: settings.removeRule
        )
    }
}

/// Opened from the Suggestions page.
struct PauseTriggersSheet: View {
    @ObservedObject var settings: SuggestionSettingsModel

    var body: some View {
        let prefixes = settings.suppressedTriggerPrefixes
        ContextTagSheet(
            title: SettingsItem.suppressedTriggerPrefixes.row.title,
            subtitle: "Cotabby stays quiet until you type a space, so Tab works in the app's own menu.",
            prompt: "Add what a word starts with, like #",
            items: prefixes,
            limit: TriggerPrefixSuppressionPolicy.maxPrefixes,
            canRemove: true,
            ideasTitle: "Suggested",
            ideas: TriggerPrefixSuppressionPolicy.suggestedPrefixes.map { ContextTagIdea(value: $0, label: $0) },
            note: "No spaces. Adding : or / also turns off Cotabby's own emoji or typed commands.",
            reset: prefixes == TriggerPrefixSuppressionPolicy.defaultPrefixes ? nil : ContextTagSheet.Reset(
                name: "Back to @ only", button: "Reset", question: "Go back to @ only?",
                action: settings.resetSuppressedTriggerPrefixes
            ),
            commaEndsEntry: false,
            add: settings.addSuppressedTriggerPrefix,
            remove: settings.removeSuppressedTriggerPrefix
        )
    }
}

/// Which ideas are still worth offering, ignoring upper and lower case as the settings model does.
struct ContextTagIdea: Identifiable, Equatable {
    let value: String
    let label: String

    var id: String { value }

    static func remaining(_ ideas: [ContextTagIdea], without items: [String]) -> [ContextTagIdea] {
        let used = Set(items.map { $0.lowercased() })
        return ideas.filter { !used.contains($0.value.lowercased()) }
    }
}

private struct ContextTagSheet: View {
    struct Reset {
        let name: String
        let button: String
        let question: String
        let action: () -> Void
    }

    let title: String
    var subtitle: String?
    let prompt: String
    let items: [String]
    let limit: Int
    let canRemove: Bool
    let ideasTitle: String
    let ideas: [ContextTagIdea]
    var note: String?
    let reset: Reset?
    /// Turned off where a comma can be part of an entry.
    var commaEndsEntry = true
    let add: (String) -> Void
    let remove: (String) -> Void

    @State private var input = ""
    @State private var isConfirmingReset = false
    @FocusState private var isInputFocused: Bool

    private var isFull: Bool { items.count >= limit }

    var body: some View {
        SettingsSheet(title: title, subtitle: subtitle) {
            inputField
            if !items.isEmpty {
                TagFlowLayout(spacing: 7) {
                    ForEach(items, id: \.self) { item in itemChip(item) }
                }
                .padding(.vertical, DesignSpacing.small)
            }
            ideasGroup
            if let note { SettingsSheetNote(text: note) }
            if let reset {
                SettingsSheetRow(name: reset.name) {
                    Button(reset.button) { isConfirmingReset = true }
                        .buttonStyle(.designQuiet)
                        .accessibilityLabel("\(reset.button). \(reset.name)")
                }
                .confirmationDialog(reset.question, isPresented: $isConfirmingReset, titleVisibility: .visible) {
                    Button(reset.button, role: .destructive, action: reset.action)
                    Button("Cancel", role: .cancel) {}
                }
            }
        }
    }

    private var inputField: some View {
        HStack(spacing: DesignSpacing.medium) {
            TextField("", text: $input)
                .textFieldStyle(.plain)
                .foregroundStyle(DesignColor.text)
                .focused($isInputFocused)
                .disabled(isFull)
                .onSubmit(commit)
                // A comma ends an entry too, as in most lists like this.
                .onChange(of: input) { _, text in if commaEndsEntry, text.hasSuffix(",") { commit() } }
                .designPrompt(isFull ? "That's the most you can add" : prompt, isShown: input.isEmpty)
                .accessibilityLabel(prompt)
            Text("\(items.count) of \(limit)").foregroundStyle(DesignColor.textSecondary)
        }
        .font(DesignFont.body)
        .padding(.horizontal, DesignSpacing.medium)
        .padding(.vertical, 9)
        .overlay(
            RoundedRectangle(cornerRadius: DesignRadius.control, style: .continuous)
                .strokeBorder(isInputFocused ? DesignColor.textSecondary : DesignColor.edge)
        )
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private var ideasGroup: some View {
        let remaining = ContextTagIdea.remaining(ideas, without: items)
        if !remaining.isEmpty, !isFull {
            SettingsGroup(title: ideasTitle) {
                TagFlowLayout(spacing: 7) {
                    ForEach(remaining) { idea in
                        Button { add(idea.value) } label: {
                            Text("+ \(idea.label)")
                                .foregroundStyle(DesignColor.textSecondary)
                                .contextChip()
                                .overlay(
                                    RoundedRectangle(cornerRadius: DesignRadius.control, style: .continuous)
                                        .strokeBorder(DesignColor.edge)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Add \(idea.label)")
                    }
                }
                .padding(.vertical, DesignSpacing.small)
            }
        }
    }

    @ViewBuilder
    private func itemChip(_ item: String) -> some View {
        if canRemove {
            Button { remove(item) } label: {
                HStack(spacing: 6) {
                    Text(item)
                    Image(systemName: "xmark").font(DesignFont.footnote).foregroundStyle(DesignColor.textSecondary)
                }
                .contextValueChip()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(item)")
        } else {
            Text(item).contextValueChip()
        }
    }

    private func commit() {
        let text = TagListEditor.entry(from: input, commaEndsEntry: commaEndsEntry)
        input = ""
        guard !text.isEmpty else { return }
        add(text)
    }
}

extension View {
    /// The shape of every chip.
    fileprivate func contextChip() -> some View {
        font(DesignFont.body)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
    }

    /// A chip for something already chosen.
    func contextValueChip() -> some View {
        foregroundStyle(DesignColor.text)
            .contextChip()
            .background(
                DesignColor.selection, in: RoundedRectangle(cornerRadius: DesignRadius.control, style: .continuous)
            )
    }
}
