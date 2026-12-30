import SwiftUI

/// File overview:
/// How the engine follows the battery: pausing in Low Power Mode, and a different engine or model on
/// battery than while plugged in. Applying the choice belongs to the app, not to this page.
struct BatteryGroup: View {
    @ObservedObject var settings: SuggestionSettingsModel
    @ObservedObject var runtime: RuntimeBootstrapModel
    @ObservedObject var connection: OpenAICompatibleConnectionModel
    @ObservedObject var availability: FoundationModelAvailabilityService

    var body: some View {
        SettingsGroup(title: "Battery") {
            SettingsSwitchRow(
                item: .lowPowerModeAutoDisable,
                isOn: settings.binding(\.isLowPowerModeAutoDisableEnabled) { $0.setLowPowerModeAutoDisableEnabled($1) }
            )
            SettingsSwitchRow(
                item: .powerBasedModelSwitching,
                isOn: settings.binding(\.isPowerBasedModelSwitchingEnabled) { $0.setPowerBasedModelSwitchingEnabled($1) }
            )
            if settings.isPowerBasedModelSwitchingEnabled {
                profileRow(.batteryModel, source: .battery)
                profileRow(.pluggedInModel, source: .pluggedIn)
            }
        }
    }

    private func profileRow(_ item: SettingsItem, source: PowerSource) -> some View {
        let profile = shownProfile(source)
        return SettingsRow(item: item, note: privacyNote(profile), isNested: true) {
            DesignDropdown(accessibilityName: item.row.title, value: PowerProfileOption.title(profile)) {
                Picker(item.row.title, selection: Binding(
                    get: { profile }, set: { settings.setPowerProfile($0, for: source) }
                )) {
                    ForEach(options) { option in Text(option.title).tag(option.profile) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        }
    }

    private func shownProfile(_ source: PowerSource) -> PowerProfile {
        PowerProfileOption.shown(
            settings.powerProfile(for: source),
            selectedModel: runtime.selectedModelFilename, endpointModel: settings.openAICompatibleModelName
        )
    }

    private var options: [PowerProfileOption] {
        PowerProfileOption.all(
            appleIsAvailable: availability.isAvailable, models: runtime.availableModels,
            endpointModels: connection.models.map(\.id), configuredEndpointModel: settings.openAICompatibleModelName
        )
    }

    /// Unplugging must not start sending text anywhere without this row having said so.
    private func privacyNote(_ profile: PowerProfile) -> String? {
        guard profile.engine == .openAICompatible,
              let host = EngineSentence.hostOffThisMac(settings.openAICompatibleBaseURL) else { return nil }
        return "What you type is sent to \(host)"
    }
}
