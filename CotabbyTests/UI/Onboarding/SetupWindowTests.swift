import SwiftUI
import XCTest
@testable import Cotabby

@MainActor
final class SetupWindowTests: XCTestCase {
    func test_everyStepIsRecordedForTheNextLaunch() throws {
        var recorded: [WelcomeStep] = []
        let model = try SetupModelFixture.make(directory: makeTemporaryDirectory(), onStepChange: { recorded.append($0) })
        model.windowAppeared()
        model.goForward()
        model.goForward()
        model.goBack()
        XCTAssertEqual(recorded, [.welcome, .permissions, .template, .permissions])
    }

    func test_appleIntelligenceIsChosenOnlyWhereItWorks() throws {
        XCTAssertEqual(try SetupModelFixture.make(directory: makeTemporaryDirectory()).engine, .appleIntelligence)
        let without = try SetupModelFixture.make(
            directory: makeTemporaryDirectory(), appleIntelligence: .unavailable("Not on this Mac")
        )
        XCTAssertEqual(without.engine, .llamaOpenSource)
    }

    func test_continuingWithAppleIntelligenceSavesItAndSkipsTheDetails() throws {
        let model = try SetupModelFixture.make(directory: makeTemporaryDirectory(), step: .engine)
        model.services.settings.selectEngine(.llamaOpenSource)
        model.confirmEngine()
        XCTAssertEqual(model.services.settings.selectedEngine, .appleIntelligence)
        XCTAssertEqual(model.step, .tryIt)
    }

    func test_anEngineThatNeedsMoreIsNotSavedYet() throws {
        let model = try SetupModelFixture.make(directory: makeTemporaryDirectory(), step: .engine)
        model.services.settings.selectEngine(.appleIntelligence)
        model.chooseEngine(.openAICompatible)
        model.confirmEngine()
        XCTAssertEqual(model.services.settings.selectedEngine, .appleIntelligence)
        XCTAssertEqual(model.step, .engineDetails)
    }

    func test_settingUpLaterChangesNothing() throws {
        let model = try SetupModelFixture.make(directory: makeTemporaryDirectory(), step: .engine)
        let before = model.services.settings.selectedEngine
        model.chooseEngine(.openAICompatible)
        model.setUpLater()
        XCTAssertEqual(model.services.settings.selectedEngine, before)
        XCTAssertNil(model.downloadState)
        XCTAssertEqual(model.step, .tryIt)
    }

    func test_backReturnsToWhereSettingUpWasPostponed() throws {
        let model = try SetupModelFixture.make(directory: makeTemporaryDirectory(), step: .engine)
        model.chooseEngine(.openAICompatible)
        model.setUpLater()
        model.goBack()
        XCTAssertEqual(model.step, .engine)

        model.confirmEngine()
        model.setUpLater()
        model.goBack()
        XCTAssertEqual(model.step, .engineDetails)

        model.confirmEndpoint()
        model.goBack()
        XCTAssertEqual(model.step, .engineDetails)
    }

    func test_someoneWhoSetUpBeforeKeepsTheirSettings() throws {
        for isReturning in [true, false] {
            let model = try SetupModelFixture.make(
                directory: makeTemporaryDirectory(), step: .engine, isReturningUser: isReturning
            )
            model.services.settings.selectWordCountPreset(.twelveToTwenty)
            model.chooseEngine(.appleIntelligence)
            model.confirmEngine()
            XCTAssertEqual(
                model.services.settings.selectedWordCountPreset, isReturning ? .twelveToTwenty : .fourToSeven
            )
        }
    }

    func test_helloPermissionsAndTheReminderDraw() throws {
        for (name, step, grant) in [
            ("hello", SetupStep.hello, AccessibilityGrant.notGranted), ("permissions", .permissions, .notGranted),
            ("permissions-some-apps", .permissions, .chosenAppsOnly), ("permissions-allowed", .permissions, .full)
        ] {
            let model = try SetupModelFixture.make(directory: makeTemporaryDirectory(), step: step, accessibility: grant)
            for dark in [true, false] {
                let image = try ViewSnapshot.capture(SetupWindowView(model: model), dark: dark, name: "setup-\(name)")
                XCTAssertEqual(image.size, SetupWindowView.size)
                XCTAssertGreaterThan(ViewSnapshot.distinctColorCount(image), 5)
            }
            let reminder = SetupPermissionReminder(
                permissions: model.services.permissions, guidance: model.services.guidance, settings: model.services.settings, onDismiss: {}
            )
            let image = try ViewSnapshot.capture(reminder, dark: true, name: "setup-reminder-\(name)")
            XCTAssertGreaterThan(ViewSnapshot.distinctColorCount(image), 5)
        }
    }
}
