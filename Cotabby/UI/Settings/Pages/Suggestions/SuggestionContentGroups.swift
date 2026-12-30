import SwiftUI

// File overview:
// The groups about ordinary suggestions: how long they are and when they come, and what is added when
// one is accepted.

struct SuggestionContentGroup: View {
    @ObservedObject var settings: SuggestionSettingsModel
    @State private var isEditingTriggers = false

    var body: some View {
        SettingsGroup(title: "What you get") {
            SettingsRow(item: .length) {
                DesignChoices(
                    accessibilityName: SettingsItem.length.row.title,
                    options: SuggestionLengthChoice.pageOptions,
                    selection: settings.binding(\.lengthChoice) { $0.selectLengthChoice($1) }
                )
            }
            if settings.isUsingCustomWordCountRange { customRange }
            SettingsSwitchRow(
                item: .showFollowingWords, isOn: settings.binding(\.showFollowingWords) { $0.setShowFollowingWords($1) }
            )
            SettingsSwitchRow(
                item: .suggestWithinWords, isOn: settings.binding(\.suggestWithinWords) { $0.setSuggestWithinWords($1) }
            )
            SettingsSwitchRow(
                item: .allowMultiLine, isOn: settings.binding(\.isMultiLineEnabled) { $0.setMultiLineEnabled($1) }
            )
            SettingsSwitchRow(
                item: .predictAheadWhileTyping,
                isOn: settings.binding(\.predictAheadWhileTyping) { $0.setPredictAheadWhileTyping($1) }
            )
            SettingsRow(item: .suppressedTriggerPrefixes) { triggers }
        }
        .sheet(isPresented: $isEditingTriggers) { PauseTriggersSheet(settings: settings) }
    }

    private var triggers: some View {
        // The four suggested ones fit beside the name; any others are in the sheet.
        let shown = settings.suppressedTriggerPrefixes.prefix(4)
        let hidden = settings.suppressedTriggerPrefixes.count - shown.count
        return HStack(spacing: 6) {
            ForEach(shown, id: \.self) { prefix in Text(prefix).contextValueChip() }
            if hidden > 0 { Text("+\(hidden)").foregroundStyle(DesignColor.textSecondary) }
            Button(settings.suppressedTriggerPrefixes.isEmpty ? "Add…" : "Edit…") { isEditingTriggers = true }
                .buttonStyle(.designQuiet)
                .accessibilityLabel("Edit what pauses suggestions")
                .padding(.leading, 6)
        }
    }

    /// The model keeps the two in order: moving one past the other takes the other along or stops there.
    @ViewBuilder
    private var customRange: some View {
        PageDetailRow(title: "At least") {
            wordSlider("At least", settings.binding(\.customWordCountLowWords) {
                $0.setCustomWordCountRange(low: $1, high: $0.customWordCountHighWords)
            })
        }
        PageDetailRow(title: "At most") {
            wordSlider("At most", settings.binding(\.customWordCountHighWords) {
                $0.setCustomWordCountRange(low: $0.customWordCountLowWords, high: $1)
            })
        }
    }

    private func wordSlider(_ name: String, _ words: Binding<Int>) -> some View {
        DesignSlider(
            accessibilityName: "\(name), words",
            value: Binding(get: { Double(words.wrappedValue) }, set: { words.wrappedValue = Int($0) }),
            range: Double(SuggestionWordRange.minimumWord)...Double(SuggestionWordRange.maximumWord)
        ) { "\(Int($0))" }
    }
}

struct AfterAcceptGroup: View {
    @ObservedObject var settings: SuggestionSettingsModel

    var body: some View {
        SettingsGroup(title: "After you accept") {
            SettingsSwitchRow(
                item: .acceptPunctuation,
                isOn: settings.binding(\.autoAcceptTrailingPunctuation) { $0.setAutoAcceptTrailingPunctuation($1) }
            )
            SettingsSwitchRow(
                item: .addSpaceAfterAccept, isOn: settings.binding(\.addSpaceAfterAccept) { $0.setAddSpaceAfterAccept($1) }
            )
        }
    }
}

extension SuggestionLengthChoice {
    /// "2–4", "4–7" and so on. The row's name already says these are words.
    static var pageOptions: [DesignChoices<SuggestionLengthChoice>.Option] {
        let presets = SuggestionWordCountPreset.allCases.map { preset in
            DesignChoices<SuggestionLengthChoice>.Option(
                value: .preset(preset), title: preset.rawValue.replacingOccurrences(of: "-", with: "–")
            )
        }
        return presets + [.init(value: .custom, title: "Custom")]
    }
}

/// A row for part of a setting that search does not list by itself, such as one end of the custom range.
struct PageDetailRow<Control: View>: View {
    let title: String
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(spacing: DesignSpacing.edge) {
            Text(title).font(DesignFont.body).foregroundStyle(DesignColor.text)
            Spacer(minLength: 0)
            control().font(DesignFont.body)
        }
        .frame(minHeight: SettingsRowMetrics.height)
        .padding(.leading, SettingsRowMetrics.nestedInset)
    }
}
