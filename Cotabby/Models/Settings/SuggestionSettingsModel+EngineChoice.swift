import Foundation

/// File overview:
/// Choosing what writes suggestions, one way for the menu and for the Engine page.
///
/// With "Use a different engine on battery" on, the engine and its model belong to the profile of the
/// power source in use. The app applies that profile again whenever the power source, a profile or the
/// list of models changes, and opening the menu is enough for the last. A choice that is not in the
/// profile is undone then, so it is always written there too.
extension SuggestionSettingsModel {
    /// - Parameter localModel: the chosen model on this Mac, which Open Source goes on using.
    func chooseEngine(_ engine: SuggestionEngineKind, localModel: String?, on source: PowerSource) {
        if isPowerBasedModelSwitchingEnabled {
            let profile = PowerProfile(
                engine: engine, modelFilename: localModel ?? "", endpointModelName: openAICompatibleModelName
            )
            setPowerProfile(profile, for: source)
        }
        // Also with a profile: the app skips one for an endpoint without a model, but the user asked for
        // this engine and has to see it chosen to be able to set it up.
        selectEngine(engine)
    }

    func chooseEndpointModel(_ name: String, on source: PowerSource) {
        if isPowerBasedModelSwitchingEnabled { setPowerProfile(.openAICompatible(modelName: name), for: source) }
        setOpenAICompatibleModelName(name)
    }
}
