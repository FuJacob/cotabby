import SwiftUI

// File overview:
// The groups about the suggestion's own text: its color and style, and its size.

struct LookTextGroup: View {
    @ObservedObject var settings: SuggestionSettingsModel

    var body: some View {
        SettingsGroup(title: "Text", isFirst: true) {
            SettingsRow(item: .ghostTextColor, note: colorNote) {
                LookColorSwatches(
                    selection: settings.binding(\.lookColor) { $0.setCustomSuggestionTextColorHex($1.hex) }
                )
            }
            SettingsRow(item: .ghostTextOpacity) {
                ScaledSlider(
                    name: SettingsItem.ghostTextOpacity.row.title,
                    value: settings.binding(\.ghostTextOpacity) { $0.setGhostTextOpacity($1) },
                    range: SuggestionSettingsStore.minimumGhostTextOpacity...SuggestionSettingsStore.maximumGhostTextOpacity,
                    step: SuggestionSettingsStore.ghostTextOpacityStep, scale: 100, unit: "%"
                )
            }
            SettingsSwitchRow(
                item: .ghostTextStyle, title: "Bold", isOn: settings.binding(\.isGhostTextBold) { $0.setGhostTextBold($1) }
            )
            SettingsSwitchRow(
                item: .ghostTextStyle, title: "Italic",
                isOn: settings.binding(\.isGhostTextItalic) { $0.setGhostTextItalic($1) }
            )
        }
    }

    /// The palette's other colors are readable on light and dark; white is there for dark editors only.
    private var colorNote: String? {
        settings.lookColor.isNearlyWhite ? "Hard to see on a light background" : nil
    }
}

struct LookSizeGroup: View {
    @ObservedObject var settings: SuggestionSettingsModel

    var body: some View {
        SettingsGroup(title: "Size") {
            SettingsSwitchRow(
                item: .matchHostTextSize, isOn: settings.binding(\.matchesHostTextSize) { $0.setMatchesHostTextSize($1) }
            )
            if !settings.matchesHostTextSize { ownSize }
        }
    }

    @ViewBuilder
    private var ownSize: some View {
        SettingsRow(item: .ghostTextSize) {
            ScaledSlider(
                name: SettingsItem.ghostTextSize.row.title,
                value: settings.binding(\.ghostTextSizeMultiplier) { $0.setGhostTextSizeMultiplier($1) },
                range: SuggestionSettingsStore.minimumGhostTextSizeMultiplier
                    ... SuggestionSettingsStore.maximumGhostTextSizeMultiplier,
                step: SuggestionSettingsStore.ghostTextSizeMultiplierStep, scale: 100, unit: "%"
            )
        }
        SettingsRow(item: .ghostTextSizeFloor) {
            ScaledSlider(
                name: SettingsItem.ghostTextSizeFloor.row.title,
                value: settings.binding(\.ghostFontSizeFloor) { $0.setGhostFontSizeFloor($1) },
                range: SuggestionSettingsStore.minimumGhostFontSizeFloor...SuggestionSettingsStore.maximumGhostFontSizeFloor,
                step: SuggestionSettingsStore.ghostFontSizeStep, scale: 1, unit: " pt"
            )
        }
        SettingsRow(item: .ghostTextSizeCeiling) {
            ScaledSlider(
                name: SettingsItem.ghostTextSizeCeiling.row.title,
                value: settings.binding(\.ghostFontSizeCeiling) { $0.setGhostFontSizeCeiling($1) },
                range: SuggestionSettingsStore.minimumGhostFontSizeCeiling
                    ... SuggestionSettingsStore.maximumGhostFontSizeCeiling,
                step: SuggestionSettingsStore.ghostFontSizeStep, scale: 1, unit: " pt"
            )
        }
    }
}

/// The colors to choose from. Each has a name for VoiceOver and on hover, and the chosen one has a ring,
/// so telling them apart never depends on the color alone.
struct LookColorSwatches: View {
    @Binding var selection: GhostTextColorPreset

    @Environment(\.colorScheme) private var colorScheme

    /// A saved color that is not in the palette gets a swatch for as long as it is in use, so the ring is
    /// always around the color suggestions have.
    private var presets: [GhostTextColorPreset] {
        GhostTextColorPreset.all.contains(selection) ? GhostTextColorPreset.all : GhostTextColorPreset.all + [selection]
    }

    var body: some View {
        HStack(spacing: DesignSpacing.small) {
            ForEach(presets) { preset in
                let isSelected = preset == selection
                Button { selection = preset } label: {
                    Circle()
                        .fill(preset.color(isDark: colorScheme == .dark))
                        .overlay(Circle().strokeBorder(DesignColor.edge))
                        .frame(width: 18, height: 18)
                        .background {
                            // Outside the swatch, with a gap, so the color itself is not covered.
                            if isSelected { Circle().strokeBorder(DesignColor.controlOn, lineWidth: 2).padding(-4) }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(preset.name)
                .accessibilityLabel(preset.name)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        // The ring on the last color needs its own room at the edge of the page.
        .padding(.trailing, DesignSpacing.tight)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(SettingsItem.ghostTextColor.row.title)
    }
}

/// A slider for a stored fraction shown as a whole number, such as 0.8 as "80%". Moving in whole numbers
/// also keeps rounding errors out of the stored value.
struct ScaledSlider: View {
    let name: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let scale: Double
    let unit: String

    var body: some View {
        DesignSlider(
            accessibilityName: name,
            value: Binding(get: { (value * scale).rounded() }, set: { value = $0 / scale }),
            range: (range.lowerBound * scale).rounded()...(range.upperBound * scale).rounded(),
            step: (step * scale).rounded()
        ) { "\(Int($0))\(unit)" }
    }
}
