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

    /// A new install is on Open Source without a model, which cannot write anything.
    func test_settingUpLaterLeavesSomeoneNewWithAnEngineThatWorks() throws {
        for step in [SetupStep.engine, .engineDetails] {
            let model = try SetupModelFixture.make(directory: makeTemporaryDirectory(), step: step)
            XCTAssertEqual(model.services.settings.selectedEngine, .llamaOpenSource)
            model.chooseEngine(.openAICompatible)
            model.setUpLater()
            XCTAssertEqual(model.services.settings.selectedEngine, .appleIntelligence)
            XCTAssertNil(model.downloadState)
            XCTAssertEqual(model.step, .tryIt)
            XCTAssertEqual(model.engine, .openAICompatible, "Back shows the page that was left")
        }
    }

    func test_settingUpLaterChangesNothingWhereItCannotOrNeedNotHelp() throws {
        let cases: [(FoundationModelAvailabilityState, isReturning: Bool, saved: SuggestionEngineKind)] = [
            (.unavailable("Not on this Mac"), false, .llamaOpenSource),
            (.available, true, .llamaOpenSource),
            (.available, false, .openAICompatible)
        ]
        for (appleIntelligence, isReturning, saved) in cases {
            let model = try SetupModelFixture.make(
                directory: makeTemporaryDirectory(), step: .engine, isReturningUser: isReturning,
                appleIntelligence: appleIntelligence
            )
            model.services.settings.selectEngine(saved)
            model.setUpLater()
            XCTAssertEqual(model.services.settings.selectedEngine, saved)
            XCTAssertNil(model.downloadState)
            XCTAssertEqual(model.step, .tryIt)
        }
    }

    /// Skipping picks no starting point, so what was changed in Settings before, and every default, stays.
    func test_settingUpLaterChangesNothingButTheEngine() throws {
        for isChangedBefore in [false, true] {
            let model = try SetupModelFixture.make(directory: makeTemporaryDirectory(), step: .engine)
            let settings = model.services.settings
            if isChangedBefore {
                settings.selectWordCountPreset(.twelveToTwenty)
                settings.setFastModeEnabled(true)
                settings.setMultiLineEnabled(true)
            }
            let preset = settings.selectedWordCountPreset
            model.setUpLater()
            XCTAssertEqual(settings.selectedEngine, .appleIntelligence)
            XCTAssertFalse(settings.isClipboardContextEnabled)
            XCTAssertEqual(settings.selectedWordCountPreset, preset)
            XCTAssertEqual(settings.isFastModeEnabled, isChangedBefore)
            XCTAssertEqual(settings.isMultiLineEnabled, isChangedBefore)
        }
    }

    /// Settings can download any file found on Hugging Face, not only the models Cotabby lists.
    func test_settingUpLaterWaitsForAModelFromHuggingFace() async throws {
        let model = try SetupModelFixture.make(directory: makeTemporaryDirectory(), step: .engine)
        let (settings, downloads) = (model.services.settings, model.services.downloads)
        let found = DownloadableRuntimeModel(
            filename: "found.gguf", displayName: "Found",
            downloadURL: try XCTUnwrap(URL(string: "https://example.com/found.gguf")), approximateSizeInGigabytes: 1
        )
        // Paused before the download's task first runs, so nothing is requested.
        downloads.download(found)
        model.setUpLater()
        XCTAssertEqual(settings.selectedEngine, .llamaOpenSource, "While it downloads")
        downloads.pause(found)
        for _ in 0..<400 where downloads.state(for: found).isDownloading { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(downloads.state(for: found).isPaused)
        model.setUpLater()
        XCTAssertEqual(settings.selectedEngine, .llamaOpenSource, "While it is paused")

        downloads.cancel(found)
        model.setUpLater()
        XCTAssertEqual(settings.selectedEngine, .appleIntelligence, "Nothing is coming in any more")
    }

    func test_settingUpLaterKeepsAModelThatIsInstalled() throws {
        let directory = try makeTemporaryDirectory()
        let model = try SetupModelFixture.make(directory: directory, step: .engine)
        try Data("not a real model".utf8).write(to: directory.appendingPathComponent("alpha.gguf"))
        model.services.runtime.refreshAvailableModels()
        XCTAssertFalse(model.services.runtime.availableModels.isEmpty)
        model.setUpLater()
        XCTAssertEqual(model.services.settings.selectedEngine, .llamaOpenSource)
    }

    func test_openingWhereSetupWasLeftSkipsNothing() throws {
        let services = try SetupModelFixture.make(directory: makeTemporaryDirectory()).services
        let model = TestLifetime.retain(SetupModel(
            services: services, startingAt: .tryIt, interruptedAt: .tryIt, isReturningUser: false,
            onStepChange: { _ in }, onFinish: {}
        ))
        while model.step > .permissions { model.goBack() }
        model.goForward()
        XCTAssertEqual(model.step, .engine)
    }

    func test_puttingItOffAfterAFailedDownloadKeepsTheEngineThatWorked() async throws {
        let model = try await modelWithAFailedDownload()
        XCTAssertEqual(model.services.settings.selectedEngine, .llamaOpenSource)
        model.setUpLater()
        XCTAssertEqual(model.services.settings.selectedEngine, .appleIntelligence)
        XCTAssertEqual(model.step, .tryIt)
    }

    func test_puttingItOffKeepsAnEngineChosenInSettingsMeanwhile() async throws {
        let model = try await modelWithAFailedDownload()
        model.services.settings.selectEngine(.openAICompatible)
        model.setUpLater()
        XCTAssertEqual(model.services.settings.selectedEngine, .openAICompatible)
    }

    /// Apple Intelligence was in use before a model was chosen that did not download.
    private func modelWithAFailedDownload() async throws -> SetupModel {
        // The models folder is a file, so the download fails before it would connect.
        let directory = try makeTemporaryDirectory().appendingPathComponent("models")
        let model = try SetupModelFixture.make(directory: directory, step: .engineDetails)
        try? FileManager.default.removeItem(at: directory)
        try Data().write(to: directory)
        model.services.settings.selectEngine(.appleIntelligence)
        model.chooseEngine(.llamaOpenSource)
        model.chooseModel(.quick)
        for _ in 0..<400 where model.downloadState?.isDownloading == true { try await Task.sleep(for: .milliseconds(5)) }
        return model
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

    /// Accessibility was turned off after an unfinished setup had got past the engine.
    func test_allowingAccessibilityAgainGoesBackToWhereSetupWas() throws {
        let services = try SetupModelFixture.make(directory: makeTemporaryDirectory()).services
        services.settings.selectEngine(.openAICompatible)
        let model = TestLifetime.retain(SetupModel(
            services: services, startingAt: .permissions, interruptedAt: .tryIt, isReturningUser: false,
            onStepChange: { _ in }, onFinish: {}
        ))
        XCTAssertEqual(model.engine, .openAICompatible, "The engine saved before is kept")
        model.goForward()
        XCTAssertEqual(model.step, .tryIt)

        while model.step > .permissions { model.goBack() }
        model.goForward()
        XCTAssertEqual(model.step, .engine, "Only the first time")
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
