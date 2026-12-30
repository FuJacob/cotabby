import SwiftUI

/// File overview:
/// How a suggestion looks and where it shows. The example at the top is drawn with the settings
/// themselves, and stays in view while the rows scroll, so every change can be judged as it is made.
struct LookPage: View {
    @ObservedObject private var settings: SuggestionSettingsModel

    init(services: SettingsServices) {
        settings = services.settings
    }

    var body: some View {
        SettingsPageLayout(page: .look, sentence: LookSentence.parts(for: settings)) {
            LookExample(settings: settings)
        } groups: {
            LookTextGroup(settings: settings)
            LookSizeGroup(settings: settings)
            placeGroup
            motionGroup
        }
    }

    private var placeGroup: some View {
        SettingsGroup(title: "Where it shows") {
            SettingsRow(item: .suggestionDisplay, note: placeNote) {
                DesignChoices(
                    accessibilityName: SettingsItem.suggestionDisplay.row.title,
                    options: MirrorPreference.allCases.map { .init(value: $0, title: $0.displayLabel) },
                    selection: settings.binding(\.mirrorPreference) { $0.setMirrorPreference($1) }
                )
            }
            SettingsSwitchRow(
                item: .showKeyHint, note: keyHintNote,
                isOn: settings.binding(\.showAcceptanceHint) { $0.setShowAcceptanceHint($1) }
            )
            SettingsSwitchRow(item: .showFieldIndicator, isOn: settings.binding(\.showIndicator) { $0.setShowIndicator($1) })
        }
    }

    private var motionGroup: some View {
        SettingsGroup(title: "Motion") {
            SettingsSwitchRow(
                item: .streamWhileGenerating,
                isOn: settings.binding(\.streamSuggestionsWhileGenerating) { $0.setStreamSuggestionsWhileGenerating($1) }
            )
            SettingsSwitchRow(
                item: .fadeInSuggestions, isOn: settings.binding(\.fadeInSuggestions) { $0.setFadeInSuggestions($1) }
            )
            if settings.fadeInSuggestions {
                PageDetailRow(title: "Fade time") {
                    ScaledSlider(
                        name: "Fade time",
                        value: settings.binding(\.fadeInDurationSeconds) { $0.setFadeInDurationSeconds($1) },
                        range: SuggestionSettingsStore.minimumFadeInDuration...SuggestionSettingsStore.maximumFadeInDuration,
                        step: SuggestionSettingsStore.fadeInDurationStep, scale: 1_000, unit: " ms"
                    )
                }
            }
        }
    }

    private var placeNote: String? {
        settings.mirrorPreference == .auto ? "A popup when it won't fit inline" : nil
    }

    /// Without a key there is nothing to show, which would look like a broken switch.
    private var keyHintNote: String? {
        settings.showAcceptanceHint && settings.acceptanceHintLabel == nil ? "No accept key is set in Apps & Keys" : nil
    }
}
