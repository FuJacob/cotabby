import SwiftUI

// File overview:
// The two screens behind the Spelling group: which dictionaries are on, and the words left alone.

struct SpellingDictionariesSheet: View {
    @ObservedObject var settings: SuggestionSettingsModel

    private let columns = [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)]

    var body: some View {
        SettingsSheet(
            title: SettingsItem.spellingDictionaries.row.title,
            subtitle: "With several on, Cotabby picks one from the text around the word."
        ) {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 0) {
                ForEach(SpellingDictionaryLanguage.allCases) { language in
                    Toggle(language.settingsLabel, isOn: Binding(
                        get: { settings.isSpellingDictionaryEnabled(language) },
                        set: { settings.setSpellingDictionary(language, enabled: $0) }
                    ))
                    .toggleStyle(DesignCheckboxStyle())
                }
            }
            Text("""
                For any other language, Cotabby uses the spelling checker built into macOS. Dictionaries load \
                when they are needed, and at most two stay in memory.
                """)
                .font(DesignFont.caption)
                .foregroundStyle(DesignColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, DesignSpacing.small)
        }
    }
}

struct KeptSpellingsSheet: View {
    @ObservedObject var settings: SuggestionSettingsModel

    var body: some View {
        SettingsSheet(
            title: SettingsItem.keptSpellings.row.title,
            subtitle: "You put these back after Cotabby fixed them. Remove one to have it checked again."
        ) {
            if settings.keptSpellings.isEmpty {
                Text("No words left alone.")
                    .font(DesignFont.body)
                    .foregroundStyle(DesignColor.textSecondary)
                    .frame(minHeight: SettingsRowMetrics.height)
            } else {
                // Newest first: a word kept by mistake is usually the last one.
                ForEach(settings.keptSpellings.reversed(), id: \.self, content: wordRow)
            }
        }
    }

    private func wordRow(_ word: String) -> some View {
        HStack(spacing: DesignSpacing.edge) {
            Text(word).font(DesignFont.body).foregroundStyle(DesignColor.text).lineLimit(1)
            Spacer(minLength: 0)
            Button("Remove") { settings.removeKeptSpelling(word) }
                .buttonStyle(.designQuiet)
                .accessibilityLabel("Remove \(word)")
        }
        .frame(height: SettingsRowMetrics.height)
    }
}

/// A checkbox in the design's own colors, for a list where several can be on.
struct DesignCheckboxStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 9) {
                box(isOn: configuration.isOn)
                configuration.label.font(DesignFont.body).foregroundStyle(DesignColor.text)
            }
            .frame(minHeight: DesignSpacing.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.checkbox)
        }
    }

    private func box(isOn: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        return shape
            .fill(isOn ? DesignColor.controlOn : .clear)
            .overlay { if !isOn { shape.strokeBorder(DesignColor.controlOff) } }
            .overlay {
                if isOn {
                    Image(systemName: "checkmark").font(DesignFont.footnote.weight(.bold)).foregroundStyle(DesignColor.onControl)
                }
            }
            .frame(width: 16, height: 16)
    }
}
