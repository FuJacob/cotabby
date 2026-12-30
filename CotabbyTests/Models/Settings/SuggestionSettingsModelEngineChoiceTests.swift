import XCTest
@testable import Cotabby

/// The rule the menu and the Engine page share: with a different engine on battery, a choice is saved for
/// the power source in use, or the app would undo it the next time it applies that profile.
@MainActor
final class SuggestionSettingsModelEngineChoiceTests: XCTestCase {
    private func makeSettings(switchesOnBattery: Bool) -> SuggestionSettingsModel {
        let settings = SuggestionSettingsModel(configuration: .standard, userDefaults: IsolatedUserDefaults.make())
        settings.setPowerBasedModelSwitchingEnabled(switchesOnBattery)
        settings.setPowerProfile(.appleIntelligence, for: .battery)
        settings.setPowerProfile(.llama(filename: "big.gguf"), for: .pluggedIn)
        settings.selectEngine(.llamaOpenSource)
        return TestLifetime.retain(settings)
    }

    func test_anEngineIsChosenForThePowerSourceInUse() {
        let settings = makeSettings(switchesOnBattery: true)
        settings.chooseEngine(.llamaOpenSource, localModel: "small.gguf", on: .battery)
        XCTAssertEqual(settings.powerProfile(for: .battery), .llama(filename: "small.gguf"))
        XCTAssertEqual(settings.powerProfile(for: .pluggedIn), .llama(filename: "big.gguf"))

        settings.chooseEngine(.appleIntelligence, localModel: "small.gguf", on: .pluggedIn)
        XCTAssertEqual(settings.selectedEngine, .appleIntelligence)
        XCTAssertEqual(settings.powerProfile(for: .pluggedIn), .appleIntelligence)
    }

    func test_anEndpointWithoutAModelIsStillSelected() {
        let settings = makeSettings(switchesOnBattery: true)
        settings.chooseEngine(.openAICompatible, localModel: nil, on: .pluggedIn)
        XCTAssertEqual(settings.selectedEngine, .openAICompatible)
        XCTAssertEqual(settings.powerProfile(for: .pluggedIn), .openAICompatible(modelName: ""))
    }

    func test_withoutBatterySwitchingTheProfilesAreLeftAlone() {
        let settings = makeSettings(switchesOnBattery: false)
        settings.chooseEngine(.openAICompatible, localModel: nil, on: .pluggedIn)
        settings.chooseEndpointModel("m", on: .pluggedIn)
        XCTAssertEqual(settings.selectedEngine, .openAICompatible)
        XCTAssertEqual(settings.openAICompatibleModelName, "m")
        XCTAssertEqual(settings.powerProfile(for: .pluggedIn), .llama(filename: "big.gguf"))
    }
}
