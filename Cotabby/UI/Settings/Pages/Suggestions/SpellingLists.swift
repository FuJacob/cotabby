import SwiftUI

// File overview:
// What the Spelling group's two rows open to: which dictionaries are on, and the words left alone.

struct SpellingDictionaryChecklist: View {
    @ObservedObject var settings: SuggestionSettingsModel

    private let columns = [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 0) {
            ForEach(SpellingDictionaryLanguage.allCases) { language in
                Toggle(language.settingsLabel, isOn: Binding(
                    get: { settings.isSpellingDictionaryEnabled(language) },
                    set: { settings.setSpellingDictionary(language, enabled: $0) }
                ))
                .toggleStyle(DesignCheckboxStyle())
            }
        }
        // Not "for other languages": with one dictionary on, it is used whatever language the text is in.
        SettingsSheetNote(text: "When none of these has a fix, Cotabby asks the spelling checker built into macOS.")
    }
}

struct KeptSpellingRows: View {
    @ObservedObject var settings: SuggestionSettingsModel

    var body: some View {
        // Newest first: a word kept by mistake is usually the last one.
        ForEach(settings.keptSpellings.reversed(), id: \.self) { word in
            HStack(spacing: DesignSpacing.edge) {
                Text(word).font(DesignFont.body).foregroundStyle(DesignColor.text).lineLimit(1)
                Spacer(minLength: 0)
                Button("Remove") { settings.removeKeptSpelling(word) }
                    .buttonStyle(.designQuiet)
                    .accessibilityLabel("Remove \(word)")
            }
            .frame(height: DesignSpacing.rowHeight)
        }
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
