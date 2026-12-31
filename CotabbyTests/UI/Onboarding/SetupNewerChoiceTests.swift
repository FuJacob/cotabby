import AppKit
import XCTest
@testable import Cotabby

/// What setup may not do behind the user's back: switch engines before Continue, undo a newer choice, or
/// hold on to the keyboard once the sample is over.
@MainActor
final class SetupNewerChoiceTests: XCTestCase {
    // MARK: - A separate engine on battery

    func test_anEndpointModelWaitsForContinue() async throws {
        let model = try SetupModelFixture.make(
            directory: makeTemporaryDirectory(), step: .engineDetails, endpointAnswers: true
        )
        let (settings, connection, power) = (model.services.settings, model.services.connection, model.services.powerSource)
        settings.setPowerBasedModelSwitchingEnabled(true)
        settings.chooseEngine(.appleIntelligence, localModel: nil, on: power.source)
        model.chooseEngine(.openAICompatible)
        let editor = TestLifetime.retain(EndpointEditor(
            settings: settings, connection: connection, powerSource: power, choosesEngine: false
        ))
        editor.connect()
        for _ in 0..<400 where settings.openAICompatibleModelName != "gemma3:4b" {
            try await Task.sleep(for: .milliseconds(5))
        }
        editor.pickModel("another")
        XCTAssertEqual(settings.openAICompatibleModelName, "another")
        XCTAssertEqual(settings.powerProfile(for: power.source), .appleIntelligence)

        model.confirmEndpoint()
        XCTAssertEqual(settings.powerProfile(for: power.source), .openAICompatible(modelName: "another"))
        XCTAssertEqual(settings.selectedEngine, .openAICompatible)
    }

    func test_aFinishedDownloadKeepsANewerEngine() async throws {
        let (model, runtime, directory, quick) = try makeModelWithoutQuick()
        let (settings, power) = (model.services.settings, model.services.powerSource)
        settings.setPowerBasedModelSwitchingEnabled(true)
        model.adoptDownload(.quick)
        settings.chooseEngine(.appleIntelligence, localModel: nil, on: power.source)
        try install(quick, in: directory, runtime)
        model.useChosenModelIfAvailable()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(settings.powerProfile(for: power.source), .appleIntelligence)
        XCTAssertEqual(settings.selectedEngine, .appleIntelligence)
        XCTAssertNotEqual(runtime.selectedModelFilename, quick)
    }

    func test_aFinishedDownloadIsSavedForThePowerSource() async throws {
        let (model, runtime, directory, quick) = try makeModelWithoutQuick()
        let (settings, power) = (model.services.settings, model.services.powerSource)
        settings.setPowerBasedModelSwitchingEnabled(true)
        model.adoptDownload(.quick)
        try install(quick, in: directory, runtime)
        model.useChosenModelIfAvailable()
        XCTAssertEqual(settings.powerProfile(for: power.source), .llama(filename: quick))
        await waitUntil { runtime.selectedModelFilename == quick }
        XCTAssertEqual(runtime.selectedModelFilename, quick)
    }

    // MARK: - A newer model

    func test_anotherDownloadDoesNotBringSetupsModelBack() async throws {
        let (model, runtime, directory, quick) = try makeModelWithoutQuick()
        model.adoptDownload(.quick)
        try install(quick, in: directory, runtime)
        model.useChosenModelIfAvailable()
        await waitUntil { runtime.selectedModelFilename == quick }
        XCTAssertEqual(runtime.selectedModelFilename, quick)
        // The task that chose it ends on the next pass.
        try await Task.sleep(for: .milliseconds(100))

        runtime.selectModelWithoutLoading("alpha.gguf")
        try install("beta.gguf", in: directory, runtime)
        model.useChosenModelIfAvailable()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(runtime.selectedModelFilename, "alpha.gguf")
    }

    func test_aModelChosenDuringTheDownloadIsKept() async throws {
        for isSwitching in [false, true] {
            let (model, runtime, directory, quick) = try makeModelWithoutQuick()
            let (settings, power) = (model.services.settings, model.services.powerSource)
            try install("beta.gguf", in: directory, runtime)
            settings.setPowerBasedModelSwitchingEnabled(isSwitching)
            model.adoptDownload(.quick)
            if isSwitching { settings.setPowerProfile(.llama(filename: "beta.gguf"), for: power.source) }
            runtime.selectModelWithoutLoading("beta.gguf")
            try install(quick, in: directory, runtime)
            model.useChosenModelIfAvailable()
            try await Task.sleep(for: .milliseconds(400))
            XCTAssertEqual(runtime.selectedModelFilename, "beta.gguf")
            if isSwitching {
                XCTAssertEqual(settings.powerProfile(for: power.source), .llama(filename: "beta.gguf"))
            }
        }
    }

    // MARK: - The practice field

    func test_tabLeavesTheFieldOnceTheSampleIsOver() throws {
        let (field, window) = makeFieldInWindow()
        field.insertText("x", replacementRange: field.selectedRange())
        XCTAssertTrue(field.handleKey(try key(48, at: 1)))
        XCTAssertFalse(window.firstResponder === field)
    }

    func test_oneTabTooManyStaysInTheField() throws {
        let (field, window) = makeFieldInWindow()
        XCTAssertTrue(field.handleKey(try key(50, at: 10)))
        XCTAssertFalse(field.script.isRunning)
        XCTAssertTrue(field.handleKey(try key(48, at: 10.3)))
        XCTAssertTrue(window.firstResponder === field)
        XCTAssertTrue(field.handleKey(try key(48, at: 12)))
        XCTAssertFalse(window.firstResponder === field)
    }

    func test_textKeptByAnInputMethodEndsTheSample() {
        let (field, _) = makeFieldInWindow()
        field.setMarkedText("n", selectedRange: NSRange(location: 1, length: 0), replacementRange: field.selectedRange())
        XCTAssertTrue(field.script.isRunning)
        field.unmarkText()
        XCTAssertFalse(field.script.isRunning)
    }

    // MARK: - Helpers

    private func makeModelWithoutQuick() throws -> (SetupModel, RuntimeBootstrapModel, URL, String) {
        let directory = try makeTemporaryDirectory()
        let manager = try GatedModelLoader().makeManager(in: directory, filenames: ["alpha.gguf"])
        let runtime = TestLifetime.retain(
            RuntimeBootstrapModel(runtimeManager: manager, userDefaults: IsolatedUserDefaults.make())
        )
        runtime.refreshAvailableModels()
        let base = try SetupModelFixture.make(directory: directory).services
        let model = TestLifetime.retain(SetupModel(
            services: .init(
                permissions: base.permissions, guidance: base.guidance, runtime: runtime, downloads: base.downloads,
                settings: base.settings, appleIntelligence: base.appleIntelligence, connection: base.connection,
                powerSource: base.powerSource
            ),
            startingAt: .engineDetails, isReturningUser: true, onStepChange: { _ in }, onFinish: {}
        ))
        model.chooseEngine(.llamaOpenSource)
        return (model, runtime, directory, try XCTUnwrap(model.model(for: .quick)).filename)
    }

    private func install(_ filename: String, in directory: URL, _ runtime: RuntimeBootstrapModel) throws {
        try Data("not a real model".utf8).write(to: directory.appendingPathComponent(filename))
        runtime.refreshAvailableModels()
    }

    private func waitUntil(_ isDone: () -> Bool) async {
        for _ in 0..<400 where !isDone() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    private func makeFieldInWindow() -> (SetupTryItTextView, NSWindow) {
        let field = TestLifetime.retain(SetupTryItTextView(frame: NSRect(x: 0, y: 0, width: 560, height: 50)))
        field.configure()
        field.begin(SetupTryItScript())
        let window = NSWindow(contentRect: field.bounds, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        TestLifetime.retain(window)
        window.contentView = field
        window.makeFirstResponder(field)
        return (field, window)
    }

    /// 48 is Tab. 50 is the key above it, which accepts everything.
    private func key(_ code: UInt16, at time: TimeInterval) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: time, windowNumber: 0, context: nil,
            characters: code == 48 ? "\t" : "`", charactersIgnoringModifiers: code == 48 ? "\t" : "`",
            isARepeat: false, keyCode: code
        ))
    }
}
